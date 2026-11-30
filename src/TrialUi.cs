// Meeting Supporter Trial V0.1: the quiet meeting popup. Never takes focus, hidden from screen sharing.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace Watchdog
{
    // Graphite & Teal: the one palette for every Watchdog surface.
    public static class Theme
    {
        public static readonly Color Graphite = ColorTranslator.FromHtml("#17212B"), Slate = ColorTranslator.FromHtml("#263746"),
            Teal = ColorTranslator.FromHtml("#168A80"), Paper = ColorTranslator.FromHtml("#F4F6F8"), Rec = ColorTranslator.FromHtml("#D64545"),
            Muted = ColorTranslator.FromHtml("#5B6875"), Line = ColorTranslator.FromHtml("#D9DEE3"), OnDark = ColorTranslator.FromHtml("#C9D2DA"),
            Amber = ColorTranslator.FromHtml("#8A5A00");
        public static Button Flat(Button b, bool primary = false, bool danger = false)
        {
            b.FlatStyle = FlatStyle.Flat; b.FlatAppearance.BorderColor = primary ? Teal : danger ? Rec : Line; b.FlatAppearance.BorderSize = 1;
            b.BackColor = primary ? Teal : Color.White; b.ForeColor = primary ? Color.White : danger ? Rec : Graphite;
            b.Padding = new Padding(4, 1, 4, 1); b.Cursor = Cursors.Hand;
            return b;
        }
        // A short document-type badge for file cards (text, not an image: crisp at any DPI).
        public static string TypeTag(string ext)
        {
            switch ((ext ?? "").ToLowerInvariant())
            {
                case ".pdf": return "PDF"; case ".docx": case ".doc": return "DOC"; case ".xlsx": case ".xls": return "XLS";
                case ".pptx": case ".ppt": return "PPT"; case ".csv": return "CSV"; case ".tsv": return "TSV"; case ".md": return "MD";
                case ".txt": return "TXT"; case ".gdoc": return "DOC"; case ".gsheet": return "SHEET"; case ".gslides": return "SLIDES";
                case ".png": case ".jpg": case ".jpeg": case ".gif": case ".bmp": case ".webp": return "IMG";
                default: return "FILE";
            }
        }
    }

    public class TrialPanel : Form
    {
        [DllImport("user32.dll")] static extern bool SetWindowDisplayAffinity(IntPtr h, uint affinity);
        [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);

        public event Action StopRequested, CompanionRequested, TeleprompterRequested, PrivacyRequested;
        public event Action<IndexedFile> ReadRequested;
        public string DriveLabel = "Google Drive";   // a picked Google Doc, Sheet or Slides: read-only view
        public event Action<bool> CloudToggled;
        public event Action<string> FindRequested;
        public event Action StartDemoRequested;   // synthetic demo: playback starts only when the user presses Start Demo
        public Func<string, bool> CanOpen = p => false;   // only files the index knows and that still exist

        Label status, live, rec, pairLabel, aiChip, cloudChip;
        FlowLayoutPanel pairRow, top, buttons;
        Button copyCode, startDemo;
        string pairCode = "";
        FlowLayoutPanel cards;
        TextBox find;
        CheckBox cloud;
        bool closingForReal;
        string asr = "", classifier = "companion offline", note = "";
        public int MaxCards = 4;

        public TrialPanel(string asrName)
        {
            asr = asrName;
            // Lay out at 96 DPI and let WinForms scale to the monitor, so nothing is cut off at 125-200 % scaling.
            AutoScaleDimensions = new SizeF(96F, 96F);
            AutoScaleMode = AutoScaleMode.Dpi;
            SuspendLayout();
            Text = "Intelligent Watchdog";
            FormBorderStyle = FormBorderStyle.SizableToolWindow;
            TopMost = true; ShowInTaskbar = false; StartPosition = FormStartPosition.Manual;
            Font = new Font("Segoe UI", 9f);
            BackColor = Theme.Paper; ForeColor = Theme.Graphite;
            Size = new Size(420, 420);
            MinimumSize = new Size(320, 240);
            var wa = Screen.PrimaryScreen.WorkingArea;
            Location = new Point(wa.Right - Width - 10, wa.Bottom - Height - 10);

            var grid = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 6, Padding = new Padding(6, 0, 6, 6), BackColor = Theme.Paper };
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            grid.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            grid.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            grid.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            grid.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            grid.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            grid.RowStyles.Add(new RowStyle(SizeType.AutoSize));

            // Header strip: recording timer, on-device AI state and cloud state, readable at a glance.
            top = new FlowLayoutPanel { AutoSize = true, Dock = DockStyle.Fill, WrapContents = true, Margin = new Padding(-6, 0, -6, 4), Padding = new Padding(8, 6, 8, 6), BackColor = Theme.Graphite };
            rec = new Label { AutoSize = true, ForeColor = Theme.Rec, Text = "● REC 0:00", Font = new Font("Segoe UI", 10f, FontStyle.Bold), Margin = new Padding(0, 1, 10, 1) };
            aiChip = new Label { AutoSize = true, Font = new Font("Segoe UI", 8.5f, FontStyle.Bold), Margin = new Padding(0, 2, 8, 1), Padding = new Padding(5, 1, 5, 1) };
            cloudChip = new Label { AutoSize = true, Font = new Font("Segoe UI", 8.5f, FontStyle.Bold), Margin = new Padding(0, 2, 8, 1), Padding = new Padding(5, 1, 5, 1) };
            status = new Label { AutoSize = true, ForeColor = Theme.OnDark, Font = new Font("Segoe UI", 8f), Margin = new Padding(0, 3, 0, 1) };
            top.Controls.AddRange(new Control[] { rec, aiChip, cloudChip, status });

            // Pairing code on its own line (never squeezed into the status text), with a Copy button, and the synthetic
            // demo's Start Demo button. The row is hidden once the companion is paired and no demo is waiting.
            pairRow = new FlowLayoutPanel { AutoSize = true, Dock = DockStyle.Fill, WrapContents = true, Margin = new Padding(0, 2, 0, 2), Visible = false };
            pairLabel = new Label { AutoSize = true, Font = new Font("Segoe UI", 11f, FontStyle.Bold), ForeColor = Theme.Graphite, Margin = new Padding(2, 6, 6, 2) };
            copyCode = Theme.Flat(new Button { Text = "Copy code", AutoSize = true });
            copyCode.Click += (s, e) => { if (pairCode.Length > 0) { try { Clipboard.SetText(pairCode); copyCode.Text = "Copied"; } catch { } } };
            startDemo = Theme.Flat(new Button { Text = "Start Demo", AutoSize = true, Visible = false, Enabled = false, Font = new Font("Segoe UI", 9f, FontStyle.Bold) }, primary: true);
            startDemo.Click += (s, e) => { startDemo.Visible = false; demoWaiting = false; UpdatePairRow(); if (StartDemoRequested != null) StartDemoRequested(); };
            pairRow.Controls.AddRange(new Control[] { pairLabel, copyCode, startDemo });

            live = new Label { AutoSize = false, Dock = DockStyle.Fill, Height = 34, ForeColor = Theme.Muted, Font = new Font("Segoe UI", 8f), AutoEllipsis = true, Text = "Listening. Results show up here only when you ask for something." };
            cards = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoScroll = true, Margin = new Padding(0) };
            cards.Resize += (s, e) => { foreach (Control c in cards.Controls) c.Width = cards.ClientSize.Width - 6; };

            find = new TextBox { Dock = DockStyle.Fill, PlaceholderText = "Find a file, then Enter" };
            find.MouseDown += (s, e) => { SetForegroundWindow(Handle); find.Focus(); };
            find.KeyDown += (s, e) =>
            {
                if (e.KeyCode == Keys.Enter && find.Text.Trim().Length > 0) { e.SuppressKeyPress = true; var q = find.Text.Trim(); find.Text = ""; if (FindRequested != null) FindRequested(q); }
                if (e.KeyCode == Keys.Escape) { e.SuppressKeyPress = true; find.Text = ""; }
            };

            buttons = new FlowLayoutPanel { AutoSize = true, Dock = DockStyle.Fill, WrapContents = true, Margin = new Padding(0) };
            var comp = Theme.Flat(new Button { Text = "Companion", AutoSize = true });
            var tele = Theme.Flat(new Button { Text = "Teleprompter", AutoSize = true });
            cloud = new CheckBox { Text = "Cloud search", AutoSize = true, Checked = false, Margin = new Padding(6, 7, 3, 3), ForeColor = Theme.Slate };
            var stop = Theme.Flat(new Button { Text = "■ Stop", AutoSize = true }, danger: true);
            var priv = Theme.Flat(new Button { Text = "Privacy", AutoSize = true });
            priv.Click += (s, e) => { if (PrivacyRequested != null) PrivacyRequested(); };
            comp.Click += (s, e) => { if (CompanionRequested != null) CompanionRequested(); };
            tele.Click += (s, e) => { if (TeleprompterRequested != null) TeleprompterRequested(); };
            cloud.CheckedChanged += (s, e) => { if (CloudToggled != null) CloudToggled(cloud.Checked); Render(); };
            stop.Click += (s, e) => { if (StopRequested != null) StopRequested(); };
            buttons.Controls.AddRange(new Control[] { comp, tele, priv, cloud, stop });

            grid.Controls.Add(top, 0, 0);
            grid.Controls.Add(pairRow, 0, 1);
            grid.Controls.Add(live, 0, 2);
            grid.Controls.Add(cards, 0, 3);
            grid.Controls.Add(find, 0, 4);
            grid.Controls.Add(buttons, 0, 5);
            Controls.Add(grid);
            // Wrapping rows: cap each auto-sized row at the window's width so its controls wrap instead of being clipped.
            EventHandler fit = (s, e) =>
            {
                int w = Math.Max(100, grid.ClientSize.Width - grid.Padding.Horizontal - 4);
                foreach (var row in new Control[] { top, pairRow, buttons }) row.MaximumSize = new Size(w, 0);
                status.MaximumSize = new Size(Math.Max(60, w - rec.Width - 12), 0);
            };
            grid.Resize += fit;
            ResumeLayout(true);
            fit(this, EventArgs.Empty);
            FormClosing += (s, e) => { if (!closingForReal && e.CloseReason == CloseReason.UserClosing) { e.Cancel = true; if (StopRequested != null) StopRequested(); } };
            Render();
        }

        protected override bool ShowWithoutActivation { get { return true; } }
        protected override CreateParams CreateParams { get { var cp = base.CreateParams; cp.ExStyle |= 0x08000000; return cp; } } // WS_EX_NOACTIVATE
        // Hidden from screen sharing and capture by default. Recording a demo video needs it visible: trial.ps1 -ScreenCapture on.
        public static bool AllowScreenCapture;
        protected override void OnHandleCreated(EventArgs e) { base.OnHandleCreated(e); if (!AllowScreenCapture) try { SetWindowDisplayAffinity(Handle, 0x11); } catch { } }
        public new void Close() { closingForReal = true; base.Close(); }

        public bool CloudOn { get { return cloud.Checked; } }
        public void CloudOff() { cloud.Checked = false; }

        void Render()
        {
            bool ready = classifier == "on-device ready";
            aiChip.Text = ready ? "On-device AI" : classifier == "companion offline" ? "On-device AI: offline" : "On-device AI: " + classifier.Replace("on-device ", "").Replace("companion: ", "");
            aiChip.BackColor = ready ? Theme.Teal : Theme.Slate; aiChip.ForeColor = ready ? Color.White : Theme.OnDark;
            cloudChip.Text = cloud.Checked ? "Cloud search ON" : "Cloud off";
            cloudChip.BackColor = cloud.Checked ? Theme.Paper : Theme.Graphite; cloudChip.ForeColor = cloud.Checked ? Theme.Slate : Theme.OnDark;
            status.Text = (asr == "local" ? "Transcribing locally" : asr == "synthetic" ? "Synthetic script" : "ASR " + asr) + (note.Length > 0 ? "  ·  " + note : "");
        }
        public void SetElapsed(string elapsed, bool stopping) { rec.Text = stopping ? "■ saving..." : "● REC " + elapsed; rec.ForeColor = stopping ? Color.DimGray : Color.Firebrick; }
        public void SetClassifier(string s) { classifier = s; Render(); }
        public void SetNote(string s) { note = s ?? ""; Render(); }
        public void SetLive(string s) { live.Text = s; }

        // Pairing code line: shown while the companion is not paired (empty code hides it).
        bool demoWaiting;
        public void SetPairCode(string code)
        {
            pairCode = code ?? "";
            pairLabel.Text = pairCode.Length > 0 ? "Pairing code  " + pairCode : (demoWaiting ? "Synthetic demo ready to start" : "");
            pairLabel.Visible = pairLabel.Text.Length > 0;
            copyCode.Visible = pairCode.Length > 0;
            if (pairCode.Length > 0) copyCode.Text = "Copy code";
            UpdatePairRow();
        }
        // Synthetic demo: show Start Demo, enabled only when the on-device model is ready.
        public void SetDemo(bool waiting, bool ready)
        {
            demoWaiting = waiting;
            startDemo.Visible = waiting;
            startDemo.Enabled = waiting && ready;
            startDemo.Text = ready ? "Start Demo" : "Start Demo (waiting for on-device model)";
            if (pairCode.Length == 0) SetPairCode("");
            UpdatePairRow();
        }
        void UpdatePairRow() { pairRow.Visible = pairCode.Length > 0 || demoWaiting; }

        Panel Card(string tag, Color tagColor)
        {
            var p = new Panel { Width = cards.ClientSize.Width - 6, Height = 58, BorderStyle = BorderStyle.FixedSingle, Margin = new Padding(1, 1, 1, 4), BackColor = Color.White };
            var t = new Label { Text = tag, AutoSize = true, ForeColor = tagColor, Font = new Font("Segoe UI", 7f, FontStyle.Bold), Location = new Point(4, 3) };
            var x = new Label { Text = "×", AutoSize = true, ForeColor = Color.Gray, Cursor = Cursors.Hand, Anchor = AnchorStyles.Top | AnchorStyles.Right };
            x.Location = new Point(p.Width - 18, 1);
            x.Click += (s, e) => { cards.Controls.Remove(p); p.Dispose(); };
            p.Controls.Add(t); p.Controls.Add(x);
            cards.Controls.Add(p);
            cards.Controls.SetChildIndex(p, 0);
            while (cards.Controls.Count > MaxCards) { var old = cards.Controls[cards.Controls.Count - 1]; cards.Controls.Remove(old); old.Dispose(); }
            return p;
        }

        // A local file result. Opens only when clicked.
        public void AddFiles(string query, List<FileHit> hits, string source)
        {
            string src = source == "on_device" ? "on-device AI" : source == "rules_fallback" ? "rules fallback (on-device AI unavailable)" : source == "mentioned" ? "named in the meeting" : "you searched";
            if (hits.Count == 0)
            {
                var e = Card("NO MATCH  ·  " + src, Theme.Muted);
                e.Height = 36;
                e.Controls.Add(new Label { Text = "No indexed file matches \"" + query + "\".", AutoSize = true, ForeColor = Color.DimGray, Location = new Point(4, 17) });
                return;
            }
            var best = hits[0].File;
            bool isDrive = best.Source == "drive";
            var p = Card((isDrive ? "GOOGLE DRIVE" : "LOCAL DOCUMENT") + "  ·  " + src + "  ·  \"" + Trunc(query, 34) + "\"", isDrive ? Theme.Slate : Theme.Teal);
            var badge = new Label { Text = Theme.TypeTag(best.Ext), AutoSize = false, Size = new Size(40, 16), TextAlign = ContentAlignment.MiddleCenter, Location = new Point(4, 19),
                                    Font = new Font("Segoe UI", 6.75f, FontStyle.Bold), ForeColor = Color.White, BackColor = isDrive ? Theme.Slate : Theme.Teal };
            p.Controls.Add(badge);
            var link = new LinkLabel { Text = Trunc(best.Name, 40), AutoSize = true, Location = new Point(48, 17), Font = new Font("Segoe UI", 9f, FontStyle.Bold), LinkColor = Theme.Graphite, ActiveLinkColor = Theme.Teal };
            link.LinkClicked += (s, e) => Open(best.Path, false);
            bool drive = best.Source == "drive";   // a picked Google Drive file: opens its Google link in the browser, no folder
            var path = new Label { Text = (drive ? DriveLabel : Trunc(Path.GetDirectoryName(best.Path), 54)) + "   " + best.Modified.ToString("ddd MMM d", System.Globalization.CultureInfo.InvariantCulture), AutoSize = true, ForeColor = Theme.Muted, Font = new Font("Segoe UI", 7.5f), Location = new Point(48, 37) };
            var folder = new LinkLabel { Text = "folder", AutoSize = true, Font = new Font("Segoe UI", 7.5f), Anchor = AnchorStyles.Top | AnchorStyles.Right };
            folder.Location = new Point(p.Width - 46, 19);
            folder.LinkClicked += (s, e) => Open(best.Path, true);
            if (drive) p.Controls.AddRange(new Control[] { link, path }); else p.Controls.AddRange(new Control[] { link, path, folder });
            if (drive && (best.Ext == ".gdoc" || best.Ext == ".gsheet" || best.Ext == ".gslides"))
            {
                var read = new LinkLabel { Text = "read", AutoSize = true, Font = new Font("Segoe UI", 7.5f), Anchor = AnchorStyles.Top | AnchorStyles.Right };
                read.Location = new Point(p.Width - 40, 19);
                read.LinkClicked += (s, e) => { if (ReadRequested != null) ReadRequested(best); };
                p.Controls.Add(read);
            }
            if (hits.Count > 1)
            {
                var more = new LinkLabel { Text = "+" + (hits.Count - 1) + " more", AutoSize = true, Font = new Font("Segoe UI", 7.5f), Anchor = AnchorStyles.Top | AnchorStyles.Right };
                more.Location = new Point(p.Width - 62, 37);
                var tip = new ToolTip();
                var names = new List<string>(); for (int i = 1; i < hits.Count; i++) names.Add(hits[i].File.Name);
                tip.SetToolTip(more, string.Join("\n", names));
                more.LinkClicked += (s, e) => { var m = new ContextMenuStrip(); for (int i = 1; i < hits.Count; i++) { var f = hits[i].File; m.Items.Add(f.Name, null, (a, b) => Open(f.Path, false)); } m.Show(more, new Point(0, more.Height)); };
                p.Controls.Add(more);
            }
        }

        // Several indexed files have the title that was mentioned: list them and let the user pick. Nothing is chosen for them.
        public void AddAmbiguous(string title, List<IndexedFile> files)
        {
            var p = Card("LOCAL DOCUMENT  ·  named in the meeting  ·  " + files.Count + " files named \"" + Trunc(title, 30) + "\"", Theme.Slate);
            var pick = new LinkLabel { Text = "choose which one…", AutoSize = true, Location = new Point(4, 17), Font = new Font("Segoe UI", 9f) };
            var tip = new ToolTip();
            tip.SetToolTip(pick, string.Join("\n", files.ConvertAll(f => f.Path)));
            pick.LinkClicked += (s, e) => { var m = new ContextMenuStrip(); foreach (var f in files) { var ff = f; m.Items.Add(Trunc(ff.Name, 40) + "   (" + Trunc(Path.GetDirectoryName(ff.Path), 40) + ")", null, (a, b) => Open(ff.Path, false)); } m.Show(pick, new Point(0, pick.Height)); };
            p.Controls.Add(pick);
            p.Controls.Add(new Label { Text = "not opened; pick one if you need it", AutoSize = true, ForeColor = Color.Gray, Font = new Font("Segoe UI", 7.5f), Location = new Point(4, 37) });
        }
        // A cited web result. Full answer and Google Search suggestions are shown in the companion page.
        public void AddWeb(string query, string answer, string title, string url, bool grounded, int sourceCount)
        {
            var p = Card("CLOUD SEARCH  ·  Gemini + Google Search  ·  " + (grounded ? sourceCount + " source" + (sourceCount == 1 ? "" : "s") : "NOT verified by sources"), grounded ? Theme.Slate : Theme.Amber);
            p.Height = 74;
            p.Controls.Add(new Label { Text = Trunc(answer, 150), AutoSize = false, Width = p.Width - 10, Height = 30, Location = new Point(4, 16), Font = new Font("Segoe UI", 8f) });
            if (!string.IsNullOrEmpty(url) && (url.StartsWith("https://") || url.StartsWith("http://")))
            {
                var link = new LinkLabel { Text = Trunc(string.IsNullOrEmpty(title) ? url : title, 52), AutoSize = true, Location = new Point(4, 50), Font = new Font("Segoe UI", 8f) };
                link.LinkClicked += (s, e) => { try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); } catch { } };
                p.Controls.Add(link);
            }
        }

        public void AddHint(string text)
        {
            var p = Card("NOTE", Theme.Muted);
            p.Height = 36;
            p.Controls.Add(new Label { Text = Trunc(text, 70), AutoSize = true, ForeColor = Color.DimGray, Location = new Point(4, 17) });
        }

        void Open(string path, bool folder)
        {
            if (!CanOpen(path)) { AddHint("That file moved or is gone. Try Find again."); return; }
            try
            {
                bool link = path.StartsWith("https://");
                if (link && (folder || !FileOpenPolicy.IsSafeLink(path))) { AddHint("Only Google Drive links open from cards."); return; }
                // Programs, scripts, installers and shortcuts are never run from a card: show them in their folder instead.
                if (!link && !folder && !FileOpenPolicy.IsSafeToShellOpen(path)) { AddHint("Not opened: " + Path.GetFileName(path) + " is a program or shortcut. Showing it in its folder."); folder = true; }
                if (folder) Process.Start(new ProcessStartInfo("explorer.exe", "/select,\"" + path + "\"") { UseShellExecute = true });
                else Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
            }
            catch (Exception ex) { AddHint("Could not open: " + ex.Message); }
        }

        static string Trunc(string s, int n) { s = s ?? ""; return s.Length <= n ? s : s.Substring(0, n - 1) + "…"; }
    }

    // Read-only view of one picked Google Doc, Sheet or Slides presentation. The text lives only in this window:
    // nothing is saved, indexed or sent anywhere. A Sheet shows its sheet list and reads only the range typed here.
    public class WorkspaceViewer : Form
    {
        readonly TextBox body;
        readonly Label head;
        public WorkspaceViewer(string title, string source, Func<string, System.Threading.Tasks.Task<WorkspaceContent>> readRange)
        {
            Text = "Read-only: " + title;
            Size = new Size(560, 460); StartPosition = FormStartPosition.CenterScreen; Font = new Font("Segoe UI", 9f);
            head = new Label { Dock = DockStyle.Top, Height = 34, ForeColor = Color.DimGray, Padding = new Padding(6, 4, 6, 0), Text = source + " · read-only · not saved · never sent to AI" };
            body = new TextBox { Dock = DockStyle.Fill, Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Vertical, Font = new Font("Consolas", 9f), Text = "Loading..." };
            Controls.Add(body);
            if (readRange != null)
            {
                var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 32, Padding = new Padding(4, 2, 4, 0) };
                var range = new TextBox { Width = 220, PlaceholderText = "Range, e.g. Summary!A1:D20" };
                var get = new Button { Text = "Read range", AutoSize = true };
                get.Click += async (s, e) =>
                {
                    get.Enabled = false;
                    try { var c = await readRange(range.Text); body.Text = c.Text.Replace("\n", Environment.NewLine) + (c.Truncated ? Environment.NewLine + "[cut for display]" : ""); }
                    catch (Exception ex) { body.Text = "Not read: " + (ex.InnerException ?? ex).Message; }
                    finally { get.Enabled = true; }
                };
                bar.Controls.AddRange(new Control[] { range, get });
                Controls.Add(bar);
            }
            Controls.Add(head);
        }
        public void Show(WorkspaceContent c) { body.Text = (c.Text ?? "").Replace("\n", Environment.NewLine) + (c.Truncated ? Environment.NewLine + "[cut for display; open it in Google for the rest]" : ""); }
        public void Fail(string why) { body.Text = "Not read: " + why; }
    }

    // Privacy and status: what is configured versus what is actually happening right now.
    public class PrivacyLine { public string Item, Configured, Observed; public bool Active; }

    public class PrivacyPanel : Form
    {
        readonly ListView list;
        readonly Func<List<PrivacyLine>> source;
        readonly System.Windows.Forms.Timer timer;
        public PrivacyPanel(Func<List<PrivacyLine>> source, Action stopRecording, Action disconnectGoogle, Action cloudOff)
        {
            this.source = source;
            Text = "Meeting Supporter: privacy and status";
            Size = new Size(620, 360); StartPosition = FormStartPosition.CenterScreen; Font = new Font("Segoe UI", 9f); TopMost = true;
            list = new ListView { Dock = DockStyle.Fill, View = View.Details, FullRowSelect = true, HeaderStyle = ColumnHeaderStyle.Nonclickable };
            list.Columns.Add("", 22); list.Columns.Add("What", 170); list.Columns.Add("Configured", 170); list.Columns.Add("Observed now", 230);
            var bar = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 36, Padding = new Padding(4) };
            var stop = new Button { Text = "Stop recording", AutoSize = true, ForeColor = Color.Firebrick };
            var off = new Button { Text = "Cloud search off", AutoSize = true };
            var disc = new Button { Text = "Disconnect Google", AutoSize = true };
            stop.Click += (s, e) => { if (stopRecording != null) stopRecording(); Refresh2(); };
            off.Click += (s, e) => { if (cloudOff != null) cloudOff(); Refresh2(); };
            disc.Click += (s, e) => { if (disconnectGoogle != null) disconnectGoogle(); Refresh2(); };
            bar.Controls.AddRange(new Control[] { stop, off, disc });
            var note = new Label { Dock = DockStyle.Top, Height = 30, ForeColor = Color.DimGray, Padding = new Padding(6, 6, 6, 0), Text = "● = happening now (observed). \"Configured\" is what is allowed; only \"Observed now\" says what is actually running." };
            Controls.Add(list); Controls.Add(bar); Controls.Add(note);
            timer = new System.Windows.Forms.Timer { Interval = 1000 };
            timer.Tick += (s, e) => Refresh2();
            timer.Start();
            FormClosed += (s, e) => timer.Dispose();
            Refresh2();
        }
        void Refresh2()
        {
            List<PrivacyLine> lines;
            try { lines = source(); } catch { return; }
            list.BeginUpdate();
            list.Items.Clear();
            foreach (var l in lines)
            {
                var it = new ListViewItem(new[] { l.Active ? "●" : "", l.Item, l.Configured, l.Observed });
                if (l.Active) it.ForeColor = Color.Firebrick;
                list.Items.Add(it);
            }
            list.EndUpdate();
        }
    }
}