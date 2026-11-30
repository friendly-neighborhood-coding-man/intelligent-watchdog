// A local stand-in for Google's OAuth token/revoke endpoints and the Drive v3 files.get endpoint, for the
// Phase 2 Drive tests. Loopback only; it never talks to Google. Also plays the user's browser: it follows the
// consent URL's redirect with a code (and the right or a tampered state).
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

public class FakeGoogle : IDisposable
{
    readonly TcpListener listener;
    readonly CancellationTokenSource cts = new CancellationTokenSource();
    public readonly int Port;
    public string Base { get { return "http://127.0.0.1:" + Port; } }
    public readonly ConcurrentQueue<string> Requests = new ConcurrentQueue<string>();   // "METHOD path | body"
    public readonly ConcurrentDictionary<string, Tuple<int, string>> Files = new ConcurrentDictionary<string, Tuple<int, string>>();
    public string GrantedScope = "https://www.googleapis.com/auth/drive.file";
    public string ExpectedChallenge;     // set from the consent URL; the token exchange must prove it
    public bool Revoked;
    public int FailNextDriveWith401;
    public string LastAuthUrl;
    public string BrowserState = null;   // null: echo the real state; otherwise send this (tampered)
    public string BrowserError = null;   // e.g. "access_denied"
    public string PickedIds = null;
    public string AccountId = "perm-default";   // what about.get returns as user.permissionId      // what the Picker returns in picked_file_ids (comma separated)
    public int TokenCalls, Grants;
    public int FailAbout;                // the next N about.get calls fail (account cannot be identified)
    public bool FailRevoke;              // the revoke endpoint answers 503
    public readonly ConcurrentQueue<string> RevokedTokens = new ConcurrentQueue<string>();
    public readonly ConcurrentDictionary<string, bool> Issued = new ConcurrentDictionary<string, bool>();

    public FakeGoogle() : this(0) { }
    public FakeGoogle(int port)
    {
        listener = new TcpListener(IPAddress.Loopback, port);
        listener.Start();
        Port = ((IPEndPoint)listener.LocalEndpoint).Port;
        Task.Run(Loop);
    }

    // What the helper calls instead of opening a real browser.
    // An ordinary HTTP client that follows the consent URL like a browser would (used against the demo server).
    public static Action<string> HttpBrowser { get { return url => Task.Run(async () => { try { using (var h = new HttpClient()) await h.GetAsync(url); } catch { } }); } }
    public Action<string> Browser { get { return url => { LastAuthUrl = url; Task.Run(() => FollowConsent(url)); }; } }

    static Dictionary<string, string> Query(string s)
    {
        var q = new Dictionary<string, string>();
        foreach (var part in s.TrimStart('?').Split('&'))
        {
            int eq = part.IndexOf('='); if (eq <= 0) continue;
            q[Uri.UnescapeDataString(part.Substring(0, eq))] = Uri.UnescapeDataString(part.Substring(eq + 1).Replace('+', ' '));
        }
        return q;
    }

    async Task FollowConsent(string url)
    {
        var q = Query(new Uri(url).Query);
        ExpectedChallenge = q.ContainsKey("code_challenge") ? q["code_challenge"] : null;
        string redirect = q["redirect_uri"];
        string target = !string.IsNullOrEmpty(BrowserError) ? redirect + "/?error=" + BrowserError + "&state=" + Uri.EscapeDataString(q["state"])
                                             : redirect + "/?" + (string.IsNullOrEmpty(PickedIds) ? "" : "picked_file_ids=" + Uri.EscapeDataString(PickedIds) + "&") + "code=good-code&scope=" + Uri.EscapeDataString(GrantedScope) + "&state=" + Uri.EscapeDataString(string.IsNullOrEmpty(BrowserState) ? q["state"] : BrowserState);
        await Task.Delay(100);
        try { using (var h = new HttpClient()) await h.GetAsync(target); } catch { }
    }

    async Task Loop()
    {
        while (!cts.IsCancellationRequested)
        {
            TcpClient c;
            try { c = await listener.AcceptTcpClientAsync(cts.Token); } catch { return; }
            _ = Task.Run(() => Handle(c));
        }
    }

    async Task Handle(TcpClient c)
    {
        using (c)
        {
            var s = c.GetStream();
            var buf = new byte[65536]; int n = 0;
            string text = "";
            while (n < buf.Length)
            {
                int k = await s.ReadAsync(buf, n, buf.Length - n);
                if (k <= 0) break;
                n += k;
                text = Encoding.UTF8.GetString(buf, 0, n);
                int he = text.IndexOf("\r\n\r\n");
                if (he < 0) continue;
                var m = Regex.Match(text, @"Content-Length: (\d+)", RegexOptions.IgnoreCase);
                int len = m.Success ? int.Parse(m.Groups[1].Value) : 0;
                if (n - (he + 4) >= len) break;
            }
            int hEnd = text.IndexOf("\r\n\r\n");
            string head = hEnd >= 0 ? text.Substring(0, hEnd) : text, body = hEnd >= 0 ? text.Substring(hEnd + 4) : "";
            var line = head.Split("\r\n")[0].Split(' ');
            string method = line[0], target = line.Length > 1 ? line[1] : "/";
            var auth = Regex.Match(head, @"Authorization: Bearer (\S+)", RegexOptions.IgnoreCase);
            Requests.Enqueue(method + " " + target + " | " + body + (auth.Success ? " | bearer " + auth.Groups[1].Value : ""));
            var r = Route(method, target, body, auth.Success ? auth.Groups[1].Value : null);
            string extra = "";
            if (r.Item1 == 302) { extra = "Location: " + r.Item2.Substring(9) + "\r\n"; r = Tuple.Create(302, ""); }
            var bytes = Encoding.UTF8.GetBytes(r.Item2);
            var h = Encoding.ASCII.GetBytes("HTTP/1.1 " + r.Item1 + " X\r\nContent-Type: application/json\r\n" + extra + "Content-Length: " + bytes.Length + "\r\nConnection: close\r\n\r\n");
            await s.WriteAsync(h, 0, h.Length); await s.WriteAsync(bytes, 0, bytes.Length);
        }
    }

    Tuple<int, string> Route(string method, string target, string body, string bearer)
    {
        // A real browser (demo): the consent + Picker page is replaced by an immediate redirect back to the app.
        if (method == "GET" && target.StartsWith("/auth?"))
        {
            var q = Query(target.Substring(5));
            LastAuthUrl = Base + target;
            ExpectedChallenge = q.ContainsKey("code_challenge") ? q["code_challenge"] : null;
            string loc = q["redirect_uri"] + "/?" + (string.IsNullOrEmpty(PickedIds) ? "" : "picked_file_ids=" + Uri.EscapeDataString(PickedIds) + "&") + "code=good-code&scope=" + Uri.EscapeDataString(GrantedScope) + "&state=" + Uri.EscapeDataString(q["state"]);
            return Tuple.Create(302, "REDIRECT " + loc);
        }
        if (method == "POST" && target == "/token")
        {
            Interlocked.Increment(ref TokenCalls);
            var f = Query(body);
            if (f.GetValueOrDefault("grant_type") == "authorization_code")
            {
                if (f.GetValueOrDefault("code") != "good-code") return Tuple.Create(400, "{\"error\":\"invalid_grant\"}");
                string v = f.GetValueOrDefault("code_verifier") ?? "";
                if (Watchdog.Pkce.Challenge(v) != ExpectedChallenge) return Tuple.Create(400, "{\"error\":\"invalid_grant\",\"error_description\":\"pkce\"}");
                int k = Interlocked.Increment(ref Grants);
                Issued[(k == 1 ? "rt-1" : "rt-" + k)] = true;
                return Tuple.Create(200, "{\"access_token\":\"at-" + k + "\",\"refresh_token\":\"" + (k == 1 ? "rt-1" : "rt-" + k) + "\",\"expires_in\":3600,\"scope\":\"" + GrantedScope + "\",\"token_type\":\"Bearer\"}");
            }
            if (f.GetValueOrDefault("grant_type") == "refresh_token")
            {
                if (Revoked || !Issued.ContainsKey(f.GetValueOrDefault("refresh_token") ?? "")) return Tuple.Create(400, "{\"error\":\"invalid_grant\"}");
                return Tuple.Create(200, "{\"access_token\":\"at-" + (TokenCalls + 1) + "\",\"expires_in\":3600}");
            }
            return Tuple.Create(400, "{\"error\":\"unsupported_grant_type\"}");
        }
        if (method == "POST" && target == "/revoke") { RevokedTokens.Enqueue(Query(body).GetValueOrDefault("token") ?? ""); if (FailRevoke) return Tuple.Create(503, "{}"); Revoked = true; return Tuple.Create(200, "{}"); }
        if (method == "GET" && target.StartsWith("/drive/v3/about?"))
        {
            if (bearer == null || !bearer.StartsWith("at-")) return Tuple.Create(401, "{\"error\":{\"code\":401}}");
            if (FailAbout > 0) { FailAbout--; return Tuple.Create(500, "{}"); }
            return Tuple.Create(200, "{\"user\":{\"permissionId\":\"" + AccountId + "\"}}");
        }
        var m = Regex.Match(target, @"^/drive/v3/files/([^?]+)\?(.*)$");
        if (method == "GET" && m.Success)
        {
            if (bearer == null || !bearer.StartsWith("at-")) return Tuple.Create(401, "{\"error\":{\"code\":401}}");
            if (FailNextDriveWith401 > 0) { FailNextDriveWith401--; return Tuple.Create(401, "{\"error\":{\"code\":401}}"); }
            Tuple<int, string> f;
            return Files.TryGetValue(Uri.UnescapeDataString(m.Groups[1].Value), out f) ? f : Tuple.Create(404, "{\"error\":{\"code\":404}}");
        }
        if (method == "GET")
        {
            string path = Uri.UnescapeDataString(target.Split('?')[0]);
            Tuple<int, string> api;
            if (Api.TryGetValue(path, out api))
            {
                if (bearer == null || !bearer.StartsWith("at-")) return Tuple.Create(401, "{\"error\":{\"code\":401}}");
                return api;
            }
        }
        return Tuple.Create(404, "{}");
    }
    // Docs, Sheets and Slides responses by (unescaped) path, e.g. "/docs/v1/documents/<id>".
    public readonly ConcurrentDictionary<string, Tuple<int, string>> Api = new ConcurrentDictionary<string, Tuple<int, string>>();

    public void Dispose() { cts.Cancel(); try { listener.Stop(); } catch { } }
}
