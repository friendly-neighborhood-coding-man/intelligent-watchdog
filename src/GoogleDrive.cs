// Phase 2, milestone 1: read-only discovery of Google Drive files the user explicitly picked.
// Off unless trial.json has "googleDrive": true. Scope drive.file only: the app sees only files picked in the
// Google Picker (or created by the app; this app creates none). The Picker is Google's desktop flow: the
// helper's one Desktop OAuth client opens consent + file selection in the default browser (trigger_onepick)
// and gets the picked file ids back on its loopback redirect. No Web client, API key or browser-side token. No file content is read, nothing is written,
// and nothing from Drive is sent to Gemini. See docs/PHASE2_WORKSPACE_DESIGN.md.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace Watchdog
{
    // Values from google-oauth.local.json (gitignored here; in a distributed build the app's own Desktop client is
    // bundled, so users never create a project or client). A Desktop client is a public client: its "secret" is
    // not confidential (Google), but it is still kept out of Git and logs.
    public class GoogleConfig
    {
        public string ClientId { get; set; }          // Desktop app OAuth client: the only client the app needs
        public string ClientSecret { get; set; }      // optional for the token exchange; not confidential
        public string AuthEndpoint { get; set; } = "https://accounts.google.com/o/oauth2/v2/auth";
        public string TokenEndpoint { get; set; } = "https://oauth2.googleapis.com/token";
        public string RevokeEndpoint { get; set; } = "https://oauth2.googleapis.com/revoke";
        public string DriveBase { get; set; } = "https://www.googleapis.com/drive/v3/";
        public string DocsBase { get; set; } = "https://docs.googleapis.com/";       // documents.get (drive.file is enough)
        public string SheetsBase { get; set; } = "https://sheets.googleapis.com/";   // spreadsheets.get, values.get
        public string SlidesBase { get; set; } = "https://slides.googleapis.com/";   // presentations.get

        public static GoogleConfig Load(string path, out string error)
        {
            error = null;
            if (string.IsNullOrEmpty(path) || !File.Exists(path)) { error = "google-oauth.local.json not found"; return null; }
            try
            {
                var c = JsonSerializer.Deserialize<GoogleConfig>(File.ReadAllText(path), new JsonSerializerOptions { PropertyNameCaseInsensitive = true });
                if (c == null || string.IsNullOrWhiteSpace(c.ClientId) || !c.ClientId.EndsWith(".apps.googleusercontent.com")) { error = "google-oauth.local.json is missing clientId (a Desktop app OAuth client id)"; return null; }
                return c;
            }
            catch (Exception ex) { error = "google-oauth.local.json unreadable: " + ex.Message; return null; }
        }
    }
    public static class Pkce
    {
        public static string Base64Url(byte[] b) { return Convert.ToBase64String(b).TrimEnd('=').Replace('+', '-').Replace('/', '_'); }
        public static string NewVerifier() { var b = new byte[48]; RandomNumberGenerator.Fill(b); return Base64Url(b); }   // 64 chars
        public static string Challenge(string verifier) { return Base64Url(SHA256.HashData(Encoding.ASCII.GetBytes(verifier))); }
        public static string NewState() { var b = new byte[24]; RandomNumberGenerator.Fill(b); return Base64Url(b); }
    }

    // Windows DPAPI (current user) through crypt32, so no extra assembly is needed.
    public static class Dpapi
    {
        [StructLayout(LayoutKind.Sequential)] struct Blob { public int Size; public IntPtr Data; }
        [DllImport("crypt32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern bool CryptProtectData(ref Blob input, string desc, IntPtr entropy, IntPtr reserved, IntPtr prompt, int flags, ref Blob output);
        [DllImport("crypt32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern bool CryptUnprotectData(ref Blob input, IntPtr desc, IntPtr entropy, IntPtr reserved, IntPtr prompt, int flags, ref Blob output);
        [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr h);
        const int UiForbidden = 0x1;

        static byte[] Run(byte[] data, bool protect)
        {
            var input = new Blob { Size = data.Length, Data = Marshal.AllocHGlobal(Math.Max(1, data.Length)) };
            var output = new Blob();
            try
            {
                Marshal.Copy(data, 0, input.Data, data.Length);
                bool ok = protect ? CryptProtectData(ref input, "clcx google", IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, UiForbidden, ref output)
                                  : CryptUnprotectData(ref input, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, UiForbidden, ref output);
                if (!ok) throw new CryptographicException("DPAPI " + (protect ? "protect" : "unprotect") + " failed (" + Marshal.GetLastWin32Error() + ")");
                var r = new byte[output.Size];
                Marshal.Copy(output.Data, r, 0, output.Size);
                return r;
            }
            finally { Marshal.FreeHGlobal(input.Data); if (output.Data != IntPtr.Zero) LocalFree(output.Data); }
        }
        public static byte[] Protect(byte[] d) { return Run(d, true); }
        public static byte[] Unprotect(byte[] d) { return Run(d, false); }
    }

    // The refresh token, encrypted for the current Windows user. Never logged, never sent to the companion.
    public class TokenStore
    {
        public readonly string Path;
        public TokenStore(string path) { Path = path; }
        public bool Exists { get { return File.Exists(Path); } }
        public void Save(string refreshToken)
        {
            Directory.CreateDirectory(System.IO.Path.GetDirectoryName(Path));
            string tmp = Path + ".tmp";
            File.WriteAllBytes(tmp, Dpapi.Protect(Encoding.UTF8.GetBytes(refreshToken)));
            File.Move(tmp, Path, true);
        }
        public string Load() { return Exists ? Encoding.UTF8.GetString(Dpapi.Unprotect(File.ReadAllBytes(Path))) : null; }
        public void Delete() { try { if (Exists) File.Delete(Path); } catch { } }
    }

    // Every Google API call (not the OAuth token endpoints) goes through this handler. drive.file would let the app
    // write to picked files at the API level; Watchdog is read-only, so only these GETs may leave the machine:
    // Drive metadata (files.get with a field mask, about.get), Docs documents.get, Sheets spreadsheets.get /
    // values.get, Slides presentations.get. No content download (alt=media, export), no listing, no writes.
    public class GoogleApiGate : DelegatingHandler
    {
        static readonly Regex Id = new Regex(@"^[A-Za-z0-9_-]{10,200}$");
        static readonly Tuple<Regex, string[]>[] Allowed =
        {
            Tuple.Create(new Regex(@"/drive/v3/files/(?<id>[^/]+)$"), new[] { "fields", "supportsAllDrives" }),
            Tuple.Create(new Regex(@"/drive/v3/about$"), new[] { "fields" }),
            Tuple.Create(new Regex(@"/v1/documents/(?<id>[^/:]+)$"), new[] { "fields", "includeTabsContent" }),
            Tuple.Create(new Regex(@"/v4/spreadsheets/(?<id>[^/:]+)$"), new[] { "fields", "includeGridData" }),
            Tuple.Create(new Regex(@"/v4/spreadsheets/(?<id>[^/:]+)/values/[^/]+$"), new[] { "majorDimension", "valueRenderOption", "fields" }),
            Tuple.Create(new Regex(@"/v1/presentations/(?<id>[^/:]+)$"), new[] { "fields" }),
        };

        public GoogleApiGate(HttpMessageHandler inner) : base(inner) { }
        public static HttpClient CreateClient() { return new HttpClient(new GoogleApiGate(new HttpClientHandler())) { Timeout = TimeSpan.FromSeconds(20) }; }

        public static string Check(HttpRequestMessage req)
        {
            if (req.Method != HttpMethod.Get) return "method " + req.Method;
            var u = req.RequestUri;
            if (u == null || !u.IsAbsoluteUri) return "relative URL";
            bool local = u.IsLoopback;   // the test fake
            if (!local && (u.Scheme != Uri.UriSchemeHttps || !u.Host.EndsWith(".googleapis.com", StringComparison.OrdinalIgnoreCase))) return "host " + u.Host;
            string path = Uri.UnescapeDataString(u.AbsolutePath);
            var keys = (u.Query ?? "").TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries).Select(kv => Uri.UnescapeDataString(kv.Split('=')[0])).ToList();
            if (keys.Contains("alt") || keys.Contains("q")) return "content download or search";
            foreach (var a in Allowed)
            {
                var m = a.Item1.Match(path);
                if (!m.Success) continue;
                if (m.Groups["id"].Success && !Id.IsMatch(m.Groups["id"].Value)) return "bad id";
                var extra = keys.Where(k => !a.Item2.Contains(k)).ToList();
                return extra.Count == 0 ? null : "query " + string.Join(",", extra);
            }
            return "path not allowed";
        }

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            string why = Check(request);
            if (why != null) throw new InvalidOperationException("Google API call blocked by the read-only allowlist (" + why + ")");
            return Track(request, ct);
        }

        async Task<HttpResponseMessage> Track(HttpRequestMessage request, CancellationToken ct)
        {
            ExternalActivity.Begin("google-api");
            try { return await base.SendAsync(request, ct); }
            finally { ExternalActivity.End("google-api"); }
        }
    }

    public class GoogleAuthException : Exception { public readonly bool NeedsReconnect; public GoogleAuthException(string m, bool reconnect = false) : base(m) { NeedsReconnect = reconnect; } }

    // Desktop OAuth: authorization code + PKCE (S256) with a loopback redirect to 127.0.0.1 (Google's recommended
    // method for Windows desktop apps). Only the drive.file scope is ever requested.
    public class GoogleAuth
    {
        public const string DriveFileScope = "https://www.googleapis.com/auth/drive.file";
        readonly GoogleConfig cfg;
        readonly TokenStore store;
        readonly HttpClient http;
        readonly object gate = new object();
        string accessToken;
        DateTime accessExpires = DateTime.MinValue;
        public Action<string> Log = s => { };

        public GoogleAuth(GoogleConfig cfg, TokenStore store, HttpClient http = null)
        {
            this.cfg = cfg; this.store = store; this.http = http ?? new HttpClient { Timeout = TimeSpan.FromSeconds(20) };
        }

        public bool Connected { get { return store.Exists; } }

        // Google's desktop Picker: consent and file selection in one browser page. prompt=consent and
        // trigger_onepick=true are required; allow_multiple lets the user pick several files. Folder selection
        // (allow_folder_selection) is deliberately not offered: what a picked folder grants is not documented.
        // PKCE and state are kept from Google's native-app guidance (the Picker adds no redirect restrictions).
        public string BuildAuthUrl(string redirectUri, string state, string challenge)
        {
            var q = new List<KeyValuePair<string, string>>
            {
                new KeyValuePair<string, string>("client_id", cfg.ClientId), new KeyValuePair<string, string>("redirect_uri", redirectUri),
                new KeyValuePair<string, string>("response_type", "code"), new KeyValuePair<string, string>("scope", DriveFileScope),
                new KeyValuePair<string, string>("access_type", "offline"), new KeyValuePair<string, string>("prompt", "consent"),
                new KeyValuePair<string, string>("trigger_onepick", "true"), new KeyValuePair<string, string>("allow_multiple", "true"),
                new KeyValuePair<string, string>("state", state), new KeyValuePair<string, string>("code_challenge", challenge),
                new KeyValuePair<string, string>("code_challenge_method", "S256")
            };
            return cfg.AuthEndpoint + "?" + string.Join("&", q.Select(kv => kv.Key + "=" + Uri.EscapeDataString(kv.Value)));
        }

        public class PickResult { public List<string> FileIds = new List<string>(); public int Malformed; public bool AccountChanged; }
        int inFlight;
        // F5: Disconnect cancels a sign-in that is still open, and a code that arrives after Disconnect is discarded.
        int generation;
        CancellationTokenSource pending;
        string replacedRefresh;   // the refresh token a new sign-in replaced; revoked only if the account changed (F4)
        readonly HttpClient api = GoogleApiGate.CreateClient();
        public string AccountMarkerPath;   // google-account.json next to the token: a salted hash of the Drive user's permissionId

        // Opens Google's consent + Picker page in the user's browser (openBrowser), waits for the one redirect on a
        // random loopback port, checks state, takes picked_file_ids, exchanges the code with the PKCE verifier and
        // stores the refresh token. Every run picks more files ("Choose Google Drive files..."); each run returns
        // a new refresh token for the same drive.file grant, which replaces the stored one.
        public async Task<PickResult> ConnectAsync(Action<string> openBrowser, TimeSpan timeout, CancellationToken ct = default(CancellationToken))
        {
            // One sign-in at a time: two open flows could store tokens of two different accounts in either order.
            if (Interlocked.CompareExchange(ref inFlight, 1, 0) != 0) throw new GoogleAuthException("a Google sign-in is already in progress; finish or close it first");
            try { return await ConnectOnce(openBrowser, timeout, ct); }
            finally { Interlocked.Exchange(ref inFlight, 0); }
        }

        async Task<PickResult> ConnectOnce(Action<string> openBrowser, TimeSpan timeout, CancellationToken outer)
        {
            int gen; CancellationTokenSource mine = CancellationTokenSource.CreateLinkedTokenSource(outer);
            lock (gate) { gen = generation; pending = mine; }
            var ct = mine.Token;
            var listener = new TcpListener(IPAddress.Loopback, 0);
            listener.Start();
            try
            {
                int port = ((IPEndPoint)listener.LocalEndpoint).Port;
                string redirect = "http://127.0.0.1:" + port;
                string verifier = Pkce.NewVerifier(), state = Pkce.NewState();
                openBrowser(BuildAuthUrl(redirect, state, Pkce.Challenge(verifier)));
                using (var cts = CancellationTokenSource.CreateLinkedTokenSource(ct))
                {
                    cts.CancelAfter(timeout);
                    while (true)
                    {
                        TcpClient c;
                        try { c = await listener.AcceptTcpClientAsync(cts.Token); }
                        catch (OperationCanceledException) { if (Disconnected(gen)) throw new GoogleAuthException("sign-in cancelled by Disconnect; nothing was stored"); throw new GoogleAuthException("Google sign-in timed out"); }
                        using (c)
                        {
                            var q = await ReadRedirect(c, cts.Token);
                            if (q == null) continue;   // favicon or a stray request: keep waiting
                            if (Get(q, "state") != state) { await Reply(c, "Sign-in check failed. You can close this tab."); throw new GoogleAuthException("Google sign-in state mismatch (ignored)"); }
                            string err = Get(q, "error");
                            if (err != null)
                            {
                                await Reply(c, err == "access_denied" ? "Cancelled. Nothing was shared with Meeting Supporter. You can close this tab." : "Google sign-in was not completed. You can close this tab.");
                                throw new GoogleAuthException(err == "access_denied" ? "cancelled; nothing was shared" : "Google sign-in refused: " + err);
                            }
                            string code = Get(q, "code");
                            if (string.IsNullOrEmpty(code)) { await Reply(c, "No authorization code. You can close this tab."); throw new GoogleAuthException("no authorization code"); }
                            var res = new PickResult();
                            foreach (var id in (Get(q, "picked_file_ids") ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries).Select(x => x.Trim()).Distinct())
                                if (DriveIndex.IdPattern.IsMatch(id)) res.FileIds.Add(id); else res.Malformed++;
                            if (Disconnected(gen)) { await Reply(c, "Google Drive was disconnected in Meeting Supporter, so this sign-in was discarded. You can close this tab."); throw new GoogleAuthException("sign-in cancelled by Disconnect; nothing was stored"); }
                            await Reply(c, res.FileIds.Count > 0 ? "Done: " + res.FileIds.Count + " file(s) shared with Meeting Supporter (names, dates and links; the text of a Google Doc, Sheet or Slides file is read only when you click read on its card). You can close this tab." : "Connected, but no files were picked. You can close this tab.");
                            await ExchangeCode(code, verifier, redirect, gen);
                            res.AccountChanged = await BindAccount();
                            if (res.Malformed > 0) Log("google: ignored " + res.Malformed + " malformed picked file id(s)");
                            return res;
                        }
                    }
                }
            }
            finally { listener.Stop(); lock (gate) { if (pending == mine) pending = null; } mine.Dispose(); }
        }
        bool Disconnected(int gen) { lock (gate) return gen != generation; }
        static string Get(Dictionary<string, string> q, string k) { string v; return q.TryGetValue(k, out v) ? v : null; }

        static async Task<Dictionary<string, string>> ReadRedirect(TcpClient c, CancellationToken ct)
        {
            var s = c.GetStream();
            var buf = new byte[8192]; int n = 0;
            while (n < buf.Length)
            {
                int k = await s.ReadAsync(buf, n, buf.Length - n, ct);
                if (k <= 0) break;
                n += k;
                if (Encoding.ASCII.GetString(buf, 0, n).Contains("\r\n\r\n")) break;
            }
            string head = Encoding.ASCII.GetString(buf, 0, n);
            var m = Regex.Match(head, @"^GET (/[^ ?]*)(\?[^ ]*)? HTTP/1\.[01]");
            if (!m.Success || m.Groups[1].Value != "/" || !m.Groups[2].Success) { await Reply(c, "", 404); return null; }
            var q = new Dictionary<string, string>();
            foreach (var part in m.Groups[2].Value.TrimStart('?').Split('&'))
            {
                int eq = part.IndexOf('='); if (eq <= 0) continue;
                q[Uri.UnescapeDataString(part.Substring(0, eq))] = Uri.UnescapeDataString(part.Substring(eq + 1).Replace('+', ' '));
            }
            return q;
        }

        static async Task Reply(TcpClient c, string text, int code = 200)
        {
            var body = Encoding.UTF8.GetBytes("<!doctype html><meta charset=utf-8><title>Meeting Supporter</title><p>" + WebUtility.HtmlEncode(text) + "</p>");
            var head = Encoding.ASCII.GetBytes("HTTP/1.1 " + code + (code == 200 ? " OK" : " Not Found") + "\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: " + body.Length + "\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n");
            try { var s = c.GetStream(); await s.WriteAsync(head, 0, head.Length); await s.WriteAsync(body, 0, body.Length); } catch { }
        }

        async Task<JsonElement> PostForm(string url, Dictionary<string, string> form)
        {
            HttpResponseMessage r;
            ExternalActivity.Begin("google-signin");
            try { r = await http.PostAsync(url, new FormUrlEncodedContent(form)); }
            catch (Exception ex) { throw new GoogleAuthException("Google unreachable: " + ex.Message); }
            finally { ExternalActivity.End("google-signin"); }
            string body = await r.Content.ReadAsStringAsync();
            JsonElement j;
            try { using (var d = JsonDocument.Parse(string.IsNullOrEmpty(body) ? "{}" : body)) j = d.RootElement.Clone(); } catch { j = default(JsonElement); }
            if (!r.IsSuccessStatusCode)
            {
                string e = j.ValueKind == JsonValueKind.Object && j.TryGetProperty("error", out var ev) && ev.ValueKind == JsonValueKind.String ? ev.GetString() : ((int)r.StatusCode).ToString();
                throw new GoogleAuthException("Google token endpoint: " + e, e == "invalid_grant");
            }
            return j;
        }

        async Task ExchangeCode(string code, string verifier, string redirect, int gen)
        {
            var form = new Dictionary<string, string> { { "code", code }, { "client_id", cfg.ClientId }, { "redirect_uri", redirect }, { "grant_type", "authorization_code" }, { "code_verifier", verifier } };
            if (!string.IsNullOrEmpty(cfg.ClientSecret)) form["client_secret"] = cfg.ClientSecret;
            var j = await PostForm(cfg.TokenEndpoint, form);
            string refresh = Str(j, "refresh_token"), access = Str(j, "access_token"), scope = Str(j, "scope") ?? "";
            if (string.IsNullOrEmpty(refresh) || string.IsNullOrEmpty(access)) throw new GoogleAuthException("Google did not return tokens");
            // Refuse a grant broader than drive.file (for example include_granted_scopes merged older grants).
            var scopes = scope.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            if (scopes.Length == 0 || scopes.Any(s => s != DriveFileScope))   // F14: the grant must be exactly drive.file
            {
                await RevokeQuiet(refresh);
                throw new GoogleAuthException(scopes.Length == 0 ? "Google did not confirm the drive.file scope; refused and revoked" : "Google granted more than drive.file (" + scopes.Length + " scopes); refused and revoked");
            }
            if (Disconnected(gen)) { await RevokeQuiet(refresh); throw new GoogleAuthException("sign-in cancelled by Disconnect; nothing was stored"); }
            string old = null;
            try { old = store.Load(); } catch { }
            replacedRefresh = old != null && old != refresh ? old : null;
            store.Save(refresh);
            lock (gate) { accessToken = access; accessExpires = DateTime.UtcNow.AddSeconds(Math.Max(60, Num(j, "expires_in", 3600)) - 60); }
            Log("google: Drive authorised (scope drive.file)");
        }

        static string Str(JsonElement j, string k) { return j.ValueKind == JsonValueKind.Object && j.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null; }
        static int Num(JsonElement j, string k, int dflt) { return j.ValueKind == JsonValueKind.Object && j.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetInt32() : dflt; }

        // A valid access token, refreshed when needed. invalid_grant (revoked, or the 7-day Testing-mode expiry)
        // deletes the stored token and asks for a reconnect.
        public async Task<string> AccessTokenAsync()
        {
            lock (gate) if (accessToken != null && DateTime.UtcNow < accessExpires) return accessToken;
            string refresh = store.Load();
            if (refresh == null) throw new GoogleAuthException("Google Drive is not connected", true);
            var form = new Dictionary<string, string> { { "client_id", cfg.ClientId }, { "refresh_token", refresh }, { "grant_type", "refresh_token" } };
            if (!string.IsNullOrEmpty(cfg.ClientSecret)) form["client_secret"] = cfg.ClientSecret;
            JsonElement j;
            try { j = await PostForm(cfg.TokenEndpoint, form); }
            catch (GoogleAuthException ex) when (ex.NeedsReconnect) { store.Delete(); Log("google: sign-in expired or revoked; reconnect Google Drive"); throw new GoogleAuthException("Google Drive sign-in expired or was revoked; reconnect it", true); }
            string access = Str(j, "access_token");
            if (string.IsNullOrEmpty(access)) throw new GoogleAuthException("Google did not return an access token");
            lock (gate) { accessToken = access; accessExpires = DateTime.UtcNow.AddSeconds(Math.Max(60, Num(j, "expires_in", 3600)) - 60); }
            return access;
        }

        // Which Google account this token belongs to (Drive about.get user.permissionId, allowed with drive.file).
        // Stored only as a salted SHA-256 so the marker file names no account. Returns true when it differs from the
        // account of the previous sign-in, or cannot be established while a previous one is known: the caller then
        // drops that account's picked files.
        async Task<bool> BindAccount()
        {
            string path = AccountMarkerPath ?? System.IO.Path.Combine(System.IO.Path.GetDirectoryName(store.Path) ?? ".", "google-account.json");
            string previous = null, salt = null;
            try { if (File.Exists(path)) { using (var d = JsonDocument.Parse(File.ReadAllText(path))) { previous = d.RootElement.GetProperty("account").GetString(); salt = d.RootElement.GetProperty("salt").GetString(); } } } catch { }
            string pid = null;
            try
            {
                var req = new HttpRequestMessage(HttpMethod.Get, cfg.DriveBase.TrimEnd('/') + "/about?fields=" + Uri.EscapeDataString("user(permissionId)"));
                req.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", await AccessTokenAsync());
                var r = await api.SendAsync(req);
                if (r.IsSuccessStatusCode) using (var d = JsonDocument.Parse(await r.Content.ReadAsStringAsync())) pid = d.RootElement.GetProperty("user").GetProperty("permissionId").GetString();
            }
            catch (Exception ex) { Log("google: could not identify the account (" + ex.GetType().Name + ")"); }
            if (string.IsNullOrEmpty(pid))
            {
                // F4: fail closed. An account that cannot be identified is a failed sign-in: the new token is revoked
                // and deleted, and the marker of the last known account stays as it was.
                string fresh = null; try { fresh = store.Load(); } catch { }
                if (fresh != null) await RevokeQuiet(fresh);
                store.Delete(); ForgetAccessToken(); replacedRefresh = null;
                throw new GoogleAuthException("could not confirm which Google account signed in; the sign-in was discarded, try again");
            }
            if (salt == null) { var b = new byte[16]; RandomNumberGenerator.Fill(b); salt = Convert.ToHexString(b); }
            string now = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(salt + "|" + pid)));
            // F4: the picks are kept only when this is PROVEN to be the same account as last time. An unreadable or
            // missing marker counts as a change, so the old picked list is cleared.
            bool changed = previous == null || now != previous;
            bool provenOther = previous != null && now != previous;
            try { Directory.CreateDirectory(System.IO.Path.GetDirectoryName(path)); File.WriteAllText(path, JsonSerializer.Serialize(new { account = now, salt })); } catch { }
            if (provenOther && replacedRefresh != null)
            {
                // The replaced token belongs to the other account: revoke it. A token of the SAME account is not revoked
                // here, because revoking any token of a grant revokes the whole grant, the new token included.
                bool ok = await RevokeAsync(replacedRefresh);
                Log("google: the previous account's token " + (ok ? "was revoked" : "could not be revoked; remove access in that Google account"));
            }
            replacedRefresh = null;
            if (changed) Log("google: " + (provenOther ? "a different Google account signed in" : "the previous account could not be confirmed") + "; earlier picked files are removed");
            return changed;
        }

        public void ForgetAccessToken() { lock (gate) { accessToken = null; accessExpires = DateTime.MinValue; } }

        async Task RevokeQuiet(string token) { await RevokeAsync(token); }

        async Task<bool> RevokeAsync(string token)
        {
            try { var r = await http.PostAsync(cfg.RevokeEndpoint, new FormUrlEncodedContent(new Dictionary<string, string> { { "token", token } })); return r.IsSuccessStatusCode; }
            catch { return false; }
        }

        // Cancels an open sign-in, revokes the grant at Google and always deletes the local token. Returns whether
        // Google CONFIRMED the revocation (F5): when it did not, the caller must tell the user to remove access in
        // their Google account, and must not claim it was revoked.
        public async Task<bool> DisconnectAsync()
        {
            lock (gate) { generation++; try { if (pending != null) pending.Cancel(); } catch { } }
            string refresh = null;
            try { refresh = store.Load(); } catch { }
            bool revoked = refresh == null || await RevokeAsync(refresh);
            store.Delete();
            try { File.Delete(AccountMarkerPath ?? System.IO.Path.Combine(System.IO.Path.GetDirectoryName(store.Path) ?? ".", "google-account.json")); } catch { }
            ForgetAccessToken();
            Log("google: Drive disconnected (local token deleted; " + (refresh == null ? "no token was stored" : revoked ? "access revoked at Google" : "revocation at Google FAILED") + ")");
            return revoked;
        }
    }

    public class PickedFile
    {
        public string Id { get; set; }
        public string Name { get; set; }
        public string MimeType { get; set; }
        public string WebViewLink { get; set; }
        public DateTime Modified { get; set; }
        public DateTime PickedAt { get; set; }
    }

    // The files the user picked, and their current metadata from Drive. Only ids the user picked are ever asked
    // for; nothing is listed or searched in Drive. Stored in %LOCALAPPDATA% (names and ids only, no content).
    public class DriveIndex
    {
        public static readonly Regex IdPattern = new Regex(@"^[A-Za-z0-9_-]{10,200}$", RegexOptions.Compiled);
        public const int MaxPicked = 500;
        readonly string storePath;
        readonly GoogleAuth auth;
        readonly HttpClient http;
        readonly string driveBase;
        readonly object gate = new object();
        readonly Dictionary<string, PickedFile> picked = new Dictionary<string, PickedFile>(StringComparer.Ordinal);
        public Action<string> Log = s => { };
        public event Action Changed;
        public string LastError;

        public DriveIndex(string storePath, GoogleAuth auth, string driveBase, HttpClient http = null)
        {
            this.storePath = storePath; this.auth = auth; this.driveBase = driveBase.EndsWith("/") ? driveBase : driveBase + "/";
            this.http = http ?? GoogleApiGate.CreateClient();
            Load();
        }

        public int Count { get { lock (gate) return picked.Count; } }
        public PickedFile Find(string id) { lock (gate) { PickedFile p; return id != null && picked.TryGetValue(id, out p) ? p : null; } }
        public PickedFile FindByLink(string link) { lock (gate) return picked.Values.FirstOrDefault(p => p.WebViewLink == link); }
        public List<PickedFile> Picked() { lock (gate) return picked.Values.Select(p => p).ToList(); }

        // Ids from Google's Picker redirect (picked_file_ids). Names and types come with the next refresh.
        public int AddPickedIds(IEnumerable<string> ids) { return AddPicked((ids ?? new string[0]).Select(i => new PickedFile { Id = i })); }

        // Unknown shapes are ignored. Returns how many were added.
        public int AddPicked(IEnumerable<PickedFile> files)
        {
            int added = 0;
            lock (gate)
                foreach (var f in files ?? new PickedFile[0])
                {
                    if (f == null || f.Id == null || !IdPattern.IsMatch(f.Id)) continue;
                    if (f.MimeType == "application/vnd.google-apps.folder") continue;   // file selection only (see design section 6)
                    if (!picked.ContainsKey(f.Id) && picked.Count >= MaxPicked) break;
                    if (!picked.ContainsKey(f.Id)) added++;
                    picked[f.Id] = new PickedFile { Id = f.Id, Name = TextNorm.Clean(f.Name, 200), MimeType = TextNorm.Clean(f.MimeType, 100), PickedAt = DateTime.UtcNow };
                }
            if (added > 0) { Save(); Log("google: " + added + " Drive file(s) added by the user"); }
            return added;
        }

        public bool Remove(string id) { bool r; lock (gate) r = picked.Remove(id); if (r) { Save(); Changed?.Invoke(); } return r; }
        public void Clear() { lock (gate) picked.Clear(); Save(); Changed?.Invoke(); }

        // files.get for each picked id. 404 (deleted, or access withdrawn) and trashed files drop out; a 401 refreshes
        // the token once; other errors keep the last known entry and report the error.
        public async Task<int> RefreshAsync(CancellationToken ct = default(CancellationToken))
        {
            LastError = null;
            List<string> ids; lock (gate) ids = picked.Keys.ToList();
            int ok = 0, dropped = 0;
            foreach (var id in ids)
            {
                ct.ThrowIfCancellationRequested();
                HttpResponseMessage r = null;
                for (int attempt = 0; attempt < 2; attempt++)
                {
                    string token;
                    try { token = await auth.AccessTokenAsync(); }
                    catch (GoogleAuthException ex) when (ex.NeedsReconnect) { Clear(); throw; }   // no access any more: drop this account's picks and cards
                    var req = new HttpRequestMessage(HttpMethod.Get, driveBase + "files/" + Uri.EscapeDataString(id) + "?fields=id,name,mimeType,modifiedTime,webViewLink,trashed&supportsAllDrives=true");
                    req.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", token);
                    try { r = await http.SendAsync(req, ct); }
                    catch (Exception ex) when (!(ex is OperationCanceledException)) { LastError = "Drive unreachable: " + ex.Message; Log("google: " + LastError); return ok; }
                    if (r.StatusCode == HttpStatusCode.Unauthorized && attempt == 0) { auth.ForgetAccessToken(); continue; }
                    break;
                }
                if (r.StatusCode == HttpStatusCode.NotFound) { lock (gate) picked.Remove(id); dropped++; continue; }
                if (!r.IsSuccessStatusCode) { LastError = "Drive answered " + (int)r.StatusCode + " for a picked file"; continue; }
                JsonElement j;
                using (var d = JsonDocument.Parse(await r.Content.ReadAsStringAsync())) j = d.RootElement.Clone();
                bool trashed = j.TryGetProperty("trashed", out var tv) && tv.ValueKind == JsonValueKind.True;
                bool folder = j.TryGetProperty("mimeType", out var fm) && fm.ValueKind == JsonValueKind.String && fm.GetString() == "application/vnd.google-apps.folder";
                if (trashed || folder) { lock (gate) picked.Remove(id); dropped++; continue; }   // files only
                string link = j.TryGetProperty("webViewLink", out var lv) && lv.ValueKind == JsonValueKind.String ? lv.GetString() : null;
                if (link == null || !FileOpenPolicy.IsSafeLink(link)) { LastError = "Drive returned no Google link for a picked file"; lock (gate) { if (picked.TryGetValue(id, out var bad)) bad.WebViewLink = null; } continue; }
                lock (gate)
                {
                    PickedFile p;
                    if (!picked.TryGetValue(id, out p)) continue;
                    if (j.TryGetProperty("name", out var nv) && nv.ValueKind == JsonValueKind.String) p.Name = TextNorm.Clean(nv.GetString(), 200);
                    if (j.TryGetProperty("mimeType", out var mv) && mv.ValueKind == JsonValueKind.String) p.MimeType = mv.GetString();
                    if (j.TryGetProperty("modifiedTime", out var dv) && dv.ValueKind == JsonValueKind.String && DateTime.TryParse(dv.GetString(), null, System.Globalization.DateTimeStyles.AdjustToUniversal | System.Globalization.DateTimeStyles.AssumeUniversal, out var when)) p.Modified = when.ToLocalTime();
                    p.WebViewLink = link;
                }
                ok++;
            }
            Save();
            Log("google: Drive metadata refreshed for " + ok + " picked file(s)" + (dropped > 0 ? ", " + dropped + " removed (deleted, trashed or no longer shared)" : "") + (LastError != null ? "; " + LastError : ""));
            Changed?.Invoke();
            return ok;
        }

        static string ExtFor(string mime, string name)
        {
            switch (mime ?? "")
            {
                case "application/vnd.google-apps.document": return ".gdoc";
                case "application/vnd.google-apps.spreadsheet": return ".gsheet";
                case "application/vnd.google-apps.presentation": return ".gslides";
            }
            return System.IO.Path.GetExtension(name ?? "");
        }

        // Entries for FileIndex: Path is the https web link (opened in the browser), Source "drive".
        public List<IndexedFile> ToIndexed()
        {
            lock (gate)
                return picked.Values.Where(p => !string.IsNullOrEmpty(p.WebViewLink)).Select(p =>
                {
                    string ext = ExtFor(p.MimeType, p.Name);
                    string name = p.Name ?? p.Id;
                    if (ext.StartsWith(".g") && !name.EndsWith(ext)) name += ext;   // "Q3 plan" (Google Doc) -> "Q3 plan.gdoc"
                    return new IndexedFile { Id = "gd-" + p.Id.Substring(0, Math.Min(10, p.Id.Length)), Name = name, Path = p.WebViewLink, Ext = ext, Modified = p.Modified, Size = 0, LastSeen = DateTime.Now, Source = "drive" };
                }).ToList();
        }

        void Load()
        {
            try
            {
                if (string.IsNullOrEmpty(storePath) || !File.Exists(storePath)) return;
                var list = JsonSerializer.Deserialize<List<PickedFile>>(File.ReadAllText(storePath));
                lock (gate) foreach (var p in list ?? new List<PickedFile>()) if (p != null && p.Id != null && IdPattern.IsMatch(p.Id)) picked[p.Id] = p;
            }
            catch (Exception ex) { Log("google: picked-file list unreadable, starting empty: " + ex.Message); }
        }

        void Save()
        {
            if (string.IsNullOrEmpty(storePath)) return;
            try
            {
                List<PickedFile> list; lock (gate) list = picked.Values.ToList();
                Directory.CreateDirectory(System.IO.Path.GetDirectoryName(storePath));
                string tmp = storePath + ".tmp";
                File.WriteAllText(tmp, JsonSerializer.Serialize(list));
                File.Move(tmp, storePath, true);
            }
            catch (Exception ex) { Log("google: could not save the picked-file list: " + ex.Message); }
        }
    }
}
