// Phase 2 milestone 2: read-only retrieval from Google Docs, Sheets and Slides the user explicitly picked.
// Same drive.file grant as milestone 1 (Google's API reference lists drive.file for documents.get,
// spreadsheets.get, spreadsheets.values.get and presentations.get), so no new scope. Every call goes through
// GoogleApiGate (GET only, allowlisted endpoints, field masks). Content is fetched only when the user asks for one
// file, kept in memory for display, never written to disk, never indexed, never logged and never sent to Gemini.
using System;
using System.Collections.Generic;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace Watchdog
{
    public class WorkspaceContent
    {
        public string Kind;        // "doc", "sheet-meta", "sheet-range", "slides"
        public string Title;
        public string Text;        // plain text for display only
        public bool Truncated;
        public List<string> SheetNames = new List<string>();
        public List<List<string>> Rows = new List<List<string>>();   // sheet-range only
    }

    public class WorkspaceException : Exception { public WorkspaceException(string m) : base(m) { } }

    public class WorkspaceReader
    {
        public const string DocMime = "application/vnd.google-apps.document";
        public const string SheetMime = "application/vnd.google-apps.spreadsheet";
        public const string SlidesMime = "application/vnd.google-apps.presentation";
        public int MaxChars = 20000;      // what one read shows at most
        public int MaxCells = 2000;       // largest range one request may ask for
        readonly GoogleConfig cfg;
        readonly GoogleAuth auth;
        readonly DriveIndex drive;
        readonly HttpClient http;
        public Action<string> Log = s => { };

        public WorkspaceReader(GoogleConfig cfg, GoogleAuth auth, DriveIndex drive, HttpClient http = null)
        {
            this.cfg = cfg; this.auth = auth; this.drive = drive; this.http = http ?? GoogleApiGate.CreateClient();
        }

        // Only files the user picked, of the expected Google type. Checked before any request.
        PickedFile Require(string id, string mime)
        {
            var p = drive.Find(id);
            if (p == null) throw new WorkspaceException("not a file you picked for Meeting Supporter");
            if (p.MimeType != mime) throw new WorkspaceException("this file is not a Google " + (mime == DocMime ? "Doc" : mime == SheetMime ? "Sheet" : "Slides presentation"));
            return p;
        }

        async Task<JsonElement> Get(string url)
        {
            var req = new HttpRequestMessage(HttpMethod.Get, url);
            req.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", await auth.AccessTokenAsync());
            HttpResponseMessage r;
            try { r = await http.SendAsync(req); }
            catch (InvalidOperationException ex) { throw new WorkspaceException(ex.Message); }
            catch (Exception ex) { throw new WorkspaceException("Google unreachable: " + ex.GetType().Name); }
            if (r.StatusCode == HttpStatusCode.Unauthorized) { auth.ForgetAccessToken(); throw new WorkspaceException("Google sign-in expired; try again"); }
            if (r.StatusCode == HttpStatusCode.NotFound || r.StatusCode == HttpStatusCode.Forbidden) throw new WorkspaceException("Google says this file is no longer available to Meeting Supporter (" + (int)r.StatusCode + ")");
            if (!r.IsSuccessStatusCode) throw new WorkspaceException("Google answered " + (int)r.StatusCode);
            using (var d = JsonDocument.Parse(await r.Content.ReadAsStringAsync())) return d.RootElement.Clone();
        }

        static string B(string b) { return b.EndsWith("/") ? b : b + "/"; }
        static string S(JsonElement e, string k) { return e.ValueKind == JsonValueKind.Object && e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null; }

        WorkspaceContent Finish(WorkspaceContent c, StringBuilder sb)
        {
            string text = Regex.Replace(sb.ToString(), @"[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]", "");
            text = Regex.Replace(text, @"\n{3,}", "\n\n").Trim();
            if (text.Length > MaxChars) { text = text.Substring(0, MaxChars); c.Truncated = true; }
            c.Text = text;
            return c;
        }

        // ---- Docs: documents.get with a field mask for text only (all tabs).
        public async Task<WorkspaceContent> ReadDocAsync(string id)
        {
            Require(id, DocMime);
            var j = await Get(B(cfg.DocsBase) + "v1/documents/" + Uri.EscapeDataString(id) + "?includeTabsContent=true&fields=" + Uri.EscapeDataString("title,tabs,body"));
            var c = new WorkspaceContent { Kind = "doc", Title = S(j, "title") };
            var sb = new StringBuilder();
            if (j.TryGetProperty("tabs", out var tabs) && tabs.ValueKind == JsonValueKind.Array && tabs.GetArrayLength() > 0) foreach (var t in tabs.EnumerateArray()) DocTab(t, sb);
            else if (j.TryGetProperty("body", out var body)) DocContent(body, sb);
            Log("workspace: read a picked Google Doc (" + sb.Length + " characters, not stored)");
            return Finish(c, sb);
        }

        static void DocTab(JsonElement tab, StringBuilder sb)
        {
            string title = tab.TryGetProperty("tabProperties", out var tp) ? S(tp, "title") : null;
            if (!string.IsNullOrEmpty(title)) sb.Append("\n[").Append(title).Append("]\n");
            if (tab.TryGetProperty("documentTab", out var dt) && dt.TryGetProperty("body", out var body)) DocContent(body, sb);
            if (tab.TryGetProperty("childTabs", out var kids) && kids.ValueKind == JsonValueKind.Array) foreach (var k in kids.EnumerateArray()) DocTab(k, sb);
        }

        static void DocContent(JsonElement container, StringBuilder sb)
        {
            if (!container.TryGetProperty("content", out var content) || content.ValueKind != JsonValueKind.Array) return;
            foreach (var el in content.EnumerateArray())
            {
                if (el.TryGetProperty("paragraph", out var p) && p.TryGetProperty("elements", out var els) && els.ValueKind == JsonValueKind.Array)
                    foreach (var pe in els.EnumerateArray()) { if (pe.TryGetProperty("textRun", out var tr)) sb.Append(S(tr, "content")); }
                else if (el.TryGetProperty("table", out var table) && table.TryGetProperty("tableRows", out var rows) && rows.ValueKind == JsonValueKind.Array)
                {
                    foreach (var row in rows.EnumerateArray())
                    {
                        var cells = new List<string>();
                        if (row.TryGetProperty("tableCells", out var tc) && tc.ValueKind == JsonValueKind.Array)
                            foreach (var cell in tc.EnumerateArray()) { var csb = new StringBuilder(); DocContent(cell, csb); cells.Add(csb.ToString().Replace("\n", " ").Trim()); }
                        sb.Append(string.Join(" | ", cells)).Append('\n');
                    }
                }
            }
        }

        // ---- Slides: presentations.get with a field mask for text (shapes and tables) only.
        public async Task<WorkspaceContent> ReadSlidesAsync(string id)
        {
            Require(id, SlidesMime);
            string fields = "title,slides(pageElements(shape(text(textElements(textRun(content)))),table(tableRows(tableCells(text(textElements(textRun(content))))))))";
            var j = await Get(B(cfg.SlidesBase) + "v1/presentations/" + Uri.EscapeDataString(id) + "?fields=" + Uri.EscapeDataString(fields));
            var c = new WorkspaceContent { Kind = "slides", Title = S(j, "title") };
            var sb = new StringBuilder();
            int n = 0;
            if (j.TryGetProperty("slides", out var slides) && slides.ValueKind == JsonValueKind.Array)
                foreach (var slide in slides.EnumerateArray())
                {
                    sb.Append("\n[Slide ").Append(++n).Append("]\n");
                    if (!slide.TryGetProperty("pageElements", out var pes) || pes.ValueKind != JsonValueKind.Array) continue;
                    foreach (var pe in pes.EnumerateArray())
                    {
                        if (pe.TryGetProperty("shape", out var sh) && sh.TryGetProperty("text", out var tx)) SlideText(tx, sb);
                        if (pe.TryGetProperty("table", out var tb) && tb.TryGetProperty("tableRows", out var rows) && rows.ValueKind == JsonValueKind.Array)
                            foreach (var row in rows.EnumerateArray())
                            {
                                var cells = new List<string>();
                                if (row.TryGetProperty("tableCells", out var tc) && tc.ValueKind == JsonValueKind.Array)
                                    foreach (var cell in tc.EnumerateArray()) { var csb = new StringBuilder(); if (cell.TryGetProperty("text", out var ct)) SlideText(ct, csb); cells.Add(csb.ToString().Replace("\n", " ").Trim()); }
                                sb.Append(string.Join(" | ", cells)).Append('\n');
                            }
                    }
                }
            Log("workspace: read a picked Google Slides presentation (" + n + " slides, not stored)");
            return Finish(c, sb);
        }

        static void SlideText(JsonElement text, StringBuilder sb)
        {
            if (!text.TryGetProperty("textElements", out var tes) || tes.ValueKind != JsonValueKind.Array) return;
            foreach (var te in tes.EnumerateArray()) if (te.TryGetProperty("textRun", out var tr)) sb.Append(S(tr, "content"));
        }

        // ---- Sheets: metadata (title, sheet names, sizes) without cell data, then a range the user typed.
        public async Task<WorkspaceContent> SheetInfoAsync(string id)
        {
            Require(id, SheetMime);
            var j = await Get(B(cfg.SheetsBase) + "v4/spreadsheets/" + Uri.EscapeDataString(id) + "?fields=" + Uri.EscapeDataString("properties.title,sheets.properties(title,gridProperties(rowCount,columnCount))"));
            var c = new WorkspaceContent { Kind = "sheet-meta", Title = j.TryGetProperty("properties", out var pr) ? S(pr, "title") : null };
            var sb = new StringBuilder();
            if (j.TryGetProperty("sheets", out var sheets) && sheets.ValueKind == JsonValueKind.Array)
                foreach (var s in sheets.EnumerateArray())
                {
                    if (!s.TryGetProperty("properties", out var sp)) continue;
                    string name = S(sp, "title"); if (name == null) continue;
                    c.SheetNames.Add(name);
                    string size = sp.TryGetProperty("gridProperties", out var gp) && gp.TryGetProperty("rowCount", out var rc) && gp.TryGetProperty("columnCount", out var cc) ? " (" + rc.GetInt32() + " rows x " + cc.GetInt32() + " columns)" : "";
                    sb.Append(name).Append(size).Append('\n');
                }
            Log("workspace: read the sheet list of a picked Google Sheet (" + c.SheetNames.Count + " sheets, no cells)");
            return Finish(c, sb);
        }

        // A1 notation only: optional sheet name ('quoted' or plain), then a cell or a bounded cell range.
        static readonly Regex A1 = new Regex(@"^(?:(?<sheet>'(?:[^']|'')+'|[A-Za-z0-9_ ]{1,100})!)?(?<c1>[A-Za-z]{1,3})(?<r1>[1-9][0-9]{0,6})(?::(?<c2>[A-Za-z]{1,3})(?<r2>[1-9][0-9]{0,6}))?$");
        static int Col(string s) { int n = 0; foreach (var ch in s.ToUpperInvariant()) n = n * 26 + (ch - 'A' + 1); return n; }

        public int CellsIn(string range, out string error)
        {
            error = null;
            var m = A1.Match((range ?? "").Trim());
            if (!m.Success) { error = "use a range like Sheet1!A1:D20 (whole columns or rows are not allowed)"; return -1; }
            int c1 = Col(m.Groups["c1"].Value), r1 = int.Parse(m.Groups["r1"].Value);
            int c2 = m.Groups["c2"].Success ? Col(m.Groups["c2"].Value) : c1, r2 = m.Groups["r2"].Success ? int.Parse(m.Groups["r2"].Value) : r1;
            if (c2 < c1 || r2 < r1) { error = "the range must go from top-left to bottom-right"; return -1; }
            long cells = (long)(c2 - c1 + 1) * (r2 - r1 + 1);
            if (cells > MaxCells) { error = "at most " + MaxCells + " cells per request (asked for " + cells + ")"; return -1; }
            return (int)cells;
        }

        public async Task<WorkspaceContent> ReadRangeAsync(string id, string range)
        {
            Require(id, SheetMime);
            string err;
            if (CellsIn(range, out err) < 0) throw new WorkspaceException(err);
            var j = await Get(B(cfg.SheetsBase) + "v4/spreadsheets/" + Uri.EscapeDataString(id) + "/values/" + Uri.EscapeDataString(range.Trim()) + "?majorDimension=ROWS&valueRenderOption=FORMATTED_VALUE");
            var c = new WorkspaceContent { Kind = "sheet-range", Title = S(j, "range") ?? range };
            var sb = new StringBuilder();
            if (j.TryGetProperty("values", out var vals) && vals.ValueKind == JsonValueKind.Array)
                foreach (var row in vals.EnumerateArray())
                {
                    var cells = row.ValueKind == JsonValueKind.Array ? row.EnumerateArray().Select(v => v.ValueKind == JsonValueKind.String ? v.GetString() : v.ToString()).ToList() : new List<string>();
                    c.Rows.Add(cells);
                    sb.Append(string.Join(" | ", cells)).Append('\n');
                }
            Log("workspace: read " + c.Rows.Count + " row(s) of a picked Google Sheet (not stored)");
            return Finish(c, sb);
        }
    }
}
