# clcx: select text starting with "cl" or "cx" in any app, press Ctrl+Alt+C,
# and the selection is replaced with Claude's ("cl") or Codex's ("cx") answer.
# Runs as a tray icon. Log: %LOCALAPPDATA%\clcx\clcx.log

# ---- Settings ----
$CodexModel  = 'gpt-6-luna'   # your config.toml model (gpt-6.1-sol) is rejected for ChatGPT logins
$ClaudeModel = 'claude-sonnet-5-5'   # empty = Claude Code's default
$ClaudeEffort = 'high'               # low, medium, high, xhigh, max; empty = default
$TimeoutSec  = 180
$HotkeyKey   = 'C'       # hotkey is Ctrl+Alt+<this letter>; Ctrl+Alt+Space is used by the Claude app
# Meeting assist: Ctrl+Alt+<MeetingKey> starts/stops a session that records system audio (the other side)
# and your mic, transcribes it, screenshots now and then, and keeps a small always-on-top popup
# with a summary, a suggested reply and an ask/search box. Claude (your subscription) does the thinking.
$MeetingKey       = 'M'
$Transcriber      = 'groq'     # 'groq' (uses GROQ_API_KEY) or 'local' (whisper.cpp inside ffmpeg, needs $WhisperModel)
$GroqModel        = 'whisper-large-v3-turbo'
$WhisperModel     = 'D:\AI\models\whisper\ggml-base.en.bin'   # verified sha256 a03779c8..., benchmarked in tests\whisper-bench.ps1
$MeetingEffort    = 'medium'   # live suggestions; lower is faster
$MeetingChunkSec  = 30         # audio is transcribed in pieces this long
$MeetingShotSec   = 60         # screenshot interval
$MeetingAssistSec = 90         # summary/suggestion refresh interval
$MeetingNotesDir  = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'Meeting notes'
$MeetingInstruction = 'You are a live meeting assistant shown in a small popup next to the user''s meeting. The transcript is automatic speech recognition and may have errors; "Me" is the user (their microphone) and "Them" is everyone else (system audio). A screenshot of the user''s screen may be given; read it with the Read tool when it helps. Write plain text only: no markdown, no #, *, backticks, bullet symbols, em dashes or emoji. Be brief, the user reads this while talking. Answer in the language the meeting is held in. You can search the web; do it when a fact, number or term would help, and do not mention sources or tools. Today is {DATE}.'
$Instruction = 'You are invoked from a text box in another app. Reply with only the text that should replace the user''s selection: no preamble, no sign-off, Write plain text only: no markdown, no headings, no # or * characters, no bold or italics, no bullet symbols, no backticks or code fences, no em dashes, no emoji or decorative symbols. If you list things, use plain sentences or numbered lines like 1. 2. 3. Please write an essay about the specified topic in a completely natural and human-written style. Mix short, punchy sentences with longer, compound ones to create a realistic rhythm. Avoid robotic or overly formal transitions, so skip words like moreover, furthermore, additionally, or in conclusion. Write in the active voice using everyday, practical vocabulary. Focus on a clear narrative voice that mimics a real person sharing their insights, and make sure to avoid stiff phrasing, filler words, or textbook-style summaries. Please write about: [Insert your topic here]. When asked to rewrite text, keep its core meaning and facts unchanged. When the user writes in another language, answer in that language with the same natural style. You can search the web; do so when the question needs current information. Do not add a sources list or any remark about sources or tool output; your whole reply is pasted verbatim. Today is {DATE} in the user''s timezone.'
# ------------------

$ErrorActionPreference = 'Stop'
$dataDir = Join-Path $env:LOCALAPPDATA 'clcx'

# ---- Meeting Supporter Trial V0.1 ----
# Off unless %LOCALAPPDATA%\clcx\trial.json says "enabled": true (manage it with trial.ps1).
# Without that file everything above behaves exactly as before; trial.ps1 -Disable is the rollback.
$TrialConfigPath = Join-Path $dataDir 'trial.json'
$Trial = $null
if (Test-Path $TrialConfigPath) {
    try { $Trial = Get-Content $TrialConfigPath -Raw | ConvertFrom-Json } catch { $Trial = $null }
    if ($Trial -and -not $Trial.enabled) { $Trial = $null }
}
$workDir = Join-Path $dataDir 'work'
New-Item -ItemType Directory -Force $workDir | Out-Null

$created = $false
$mutex = [System.Threading.Mutex]::new($true, 'Global\clcx-helper', [ref]$created)
if (-not $created) { exit }   # already running

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$refs = 'System.Windows.Forms', 'System.Windows.Forms.Primitives', 'System.Drawing', 'System.Drawing.Common', 'System.Drawing.Primitives',
        'System.ComponentModel.Primitives', 'System.Diagnostics.Process', 'System.Text.RegularExpressions', 'System.Collections',
        'System.Threading', 'System.Threading.Thread', 'System.Runtime.InteropServices', 'System.Private.Windows.Core', 'System.Text.Encoding.Extensions', 'System.Runtime', 'System.Threading.Tasks', 'System.Memory',
        'System.Collections.Concurrent', 'System.Net.Http', 'System.Net.Primitives', 'System.Text.Json', 'System.Private.Windows.GdiPlus', 'System.Linq', 'System.ComponentModel'
$refs = $refs | Where-Object { try { [void][System.Reflection.Assembly]::Load($_); $true } catch { $false } }
$source = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using System.Drawing;

public class ClcxHelper : NativeWindow, IDisposable
{
    [DllImport("user32.dll")] static extern bool RegisterHotKey(IntPtr h, int id, uint mods, uint vk);
    [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr h, int id);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);

    const int WM_HOTKEY = 0x0312, HOTKEY_ID = 0xC1C, MEETING_ID = 0xC1D;
    const uint MOD_ALT = 1, MOD_CONTROL = 2, MOD_NOREPEAT = 0x4000, VK_UNUSED = 0;

    public string ClaudeEffort, ClaudeExe, CodexExe, CodexModel, ClaudeModel, Instruction, WorkDir, LogPath;
    public int TimeoutSec = 180;
    public string Transcriber = "groq", GroqKey, GroqModel = "whisper-large-v3-turbo";
    public string FfmpegExe, WhisperModel, MeetingEffort, MeetingInstruction, MeetingNotesDir, MeetingKey = "M";
    public int MeetingChunkSec = 30, MeetingShotSec = 60, MeetingAssistSec = 90;
    public uint MeetingVk = 0x4D;
    MeetingAssist meeting;
    NotifyIcon tray;
    volatile bool busy;

    // ---- Meeting Supporter Trial V0.1 (all null/false in classic mode) ----
    public bool Trial;
    public Watchdog.FileIndex Files;
    public Watchdog.CompanionBridge Bridge;
    public Watchdog.IntentPolicy Policy = new Watchdog.IntentPolicy();
    public bool ImplicitFileRefs;              // offer a card when a meeting line names an indexed file exactly (default off)
    public Watchdog.ImplicitFileRefs Implicit = new Watchdog.ImplicitFileRefs();
    public string SyntheticFixture;
    public double SyntheticSpeed = 1.0;
    public bool SyntheticAutoStart;   // trial.json "syntheticAutoStart": true skips the Start Demo button (test harnesses)
    public bool LogPrivateText;
    public string ChromeExe, ChromeProfile;   // optional: a dedicated Chrome profile for the companion (Gemini Nano needs 20 GB free on its drive)
    public string TrialTranscriptDir;         // trial transcripts; default D:\AI\WatchdogPrivate\Transcripts (not a synced Documents folder)
    public bool OpenTranscriptOnStop = true;
    public string StatePath;                  // %LOCALAPPDATA%\clcx\trial\state.json, read by the test harness (no codes, tokens or text)
    System.Windows.Forms.Timer stateTimer;
    readonly object stateGate = new object();
    SynchronizationContext uiCtx;
    ContextMenuStrip menu;

    public ClcxHelper()
    {
        CreateHandle(new CreateParams());
        tray = new NotifyIcon { Icon = SystemIcons.Application, Text = "clcx: ready", Visible = true };
        menu = new ContextMenuStrip();
        menu.Items.Add("Start/stop meeting assist", null, (s, e) => ToggleMeeting());
        menu.Items.Add("Open meeting notes folder", null, (s, e) => { try { Directory.CreateDirectory(MeetingNotesDir); Process.Start(new ProcessStartInfo(MeetingNotesDir) { UseShellExecute = true }); } catch {} });
        menu.Items.Add("Open log", null, (s, e) => { try { Process.Start(new ProcessStartInfo(LogPath) { UseShellExecute = true }); } catch {} });
        menu.Items.Add("Exit", null, (s, e) => { if (meeting != null) meeting.Abort(); Application.Exit(); });
        tray.ContextMenuStrip = menu;
    }

    public uint HotkeyVk = 0x43;
    public bool Register() { return RegisterHotKey(Handle, HOTKEY_ID, MOD_CONTROL | MOD_ALT | MOD_NOREPEAT, HotkeyVk); }
    public bool RegisterMeeting() { return RegisterHotKey(Handle, MEETING_ID, MOD_CONTROL | MOD_ALT | MOD_NOREPEAT, MeetingVk); }

    // Called once from clcx.ps1 when trial.json enables the trial. Classic mode never calls it.
    public void StartTrial(string[] roots, string indexPath, int port, string companionDir)
    {
        Trial = true;
        PurgeStaleMeetingAudio();
        uiCtx = SynchronizationContext.Current;
        menu.Items[0].Text = "Start/stop Meeting Supporter (trial)";
        menu.Items.Insert(1, new ToolStripMenuItem("Open Meeting Supporter companion", null, (s, e) => OpenCompanion()));
        menu.Items.Insert(2, new ToolStripMenuItem("Open teleprompter", null, (s, e) => OpenTeleprompter()));
        menu.Items.Insert(3, new ToolStripMenuItem("Rebuild file index", null, (s, e) => Task.Run(() => { if (Files != null) Files.Reconcile(); })));
        menu.Items.Insert(4, new ToolStripMenuItem("Privacy and status", null, (s, e) => ShowPrivacy()));
        Files = new Watchdog.FileIndex(indexPath, roots) { Log = Log };
        if (Files.Roots.Count == 0) Log("trial: no valid folders to index; set indexFolders with trial.ps1 -Folder");
        Task.Run(() => { try { Files.Start(true); } catch (Exception ex) { Log("trial: file index failed: " + ex.Message); } });
        Bridge = new Watchdog.CompanionBridge(port, companionDir) { Log = Log, LogPrivateText = LogPrivateText };
        Bridge.CloudEnabled = () => meeting != null && meeting.CloudOn;
        Bridge.MeetingActive = () => meeting != null;
        Bridge.OnClassification = OnClassification;
        Bridge.OnStatus = (st, det, ms) => { var m = meeting; if (m != null) uiCtx.Post(_ => m.ClassifierChanged(), null); };
        Bridge.OnWebResult = OnWebResult;
        try { Bridge.Start(); } catch (Exception ex) { Log("trial: companion bridge failed to start on port " + port + ": " + ex.Message); Bridge = null; }
        StatePath = Path.Combine(Path.GetDirectoryName(indexPath), "state.json");
        stateTimer = new System.Windows.Forms.Timer { Interval = 2000 };
        var beat = Stopwatch.StartNew();
        stateTimer.Tick += (s, e) =>
        {
            // UI-thread health: the timer is due every 2 s; a much longer gap means the UI thread (hotkeys, popup) was blocked.
            long gap = beat.ElapsedMilliseconds; beat.Restart();
            if (gap > 6000) Log("trial: UI thread was unresponsive for about " + (gap - 2000) + " ms");
            WriteState();
        };
        stateTimer.Start();
        WriteState();
    }

    // Temporary audio chunks of a meeting that ended in a crash or power loss are deleted at the next start (trial
    // mode only; no meeting is running yet). Transcripts live elsewhere and are never touched.
    void PurgeStaleMeetingAudio()
    {
        try
        {
            string root = Path.Combine(Path.GetDirectoryName(WorkDir), "meetings");
            if (!Directory.Exists(root)) return;
            int n = 0;
            foreach (var d in Directory.GetDirectories(root)) { try { Directory.Delete(d, true); n++; } catch {} }
            if (n > 0) Log("trial: removed " + n + " leftover temporary audio folder(s) from an earlier crash");
        }
        catch {}
    }

    // Small machine-readable state for tests and diagnostics. Written every 2 s and on every change.
    public void WriteState()
    {
        if (!Trial || string.IsNullOrEmpty(StatePath)) return;
        try
        {
            var m = meeting;
            var o = new System.Collections.Generic.Dictionary<string, object>
            {
                { "pid", Environment.ProcessId }, { "trial", true }, { "updated", DateTime.Now.ToString("o") },
                { "meeting", m == null ? "idle" : m.IsStopping ? "stopping" : "running" },
                { "meetingStarted", m == null ? null : m.StartedAt.ToString("o") },
                { "panelVisible", m != null && m.PanelVisible },
                { "transcriber", Transcriber }, { "transcriptDir", TrialTranscriptDir },
                { "bridge", Bridge != null }, { "paired", Bridge != null && Bridge.Paired }, { "companionConnected", Bridge != null && Bridge.Connected },
                { "classifier", Bridge == null ? "off" : Bridge.ClassifierState }, { "onDeviceReady", OnDeviceReady },
                { "indexedFiles", Files == null ? 0 : Files.Count }
            };
            string json = System.Text.Json.JsonSerializer.Serialize(o), path = StatePath;
            // Disk work off the UI thread: under memory pressure or antivirus scanning a small write can take seconds.
            Task.Run(() =>
            {
                lock (stateGate)
                {
                    try
                    {
                        Directory.CreateDirectory(Path.GetDirectoryName(path));
                        string tmp = path + ".tmp";
                        File.WriteAllText(tmp, json);
                        File.Move(tmp, path, true);
                    }
                    catch {}
                }
            });
        }
        catch {}
    }

    public void OpenCompanion()
    {
        if (Bridge == null) { Notify("The companion bridge is not running; see the log.", ToolTipIcon.Error); return; }
        // A paired companion that is still polling must not get a second tab: a second pairing takes the bridge over
        // from the working tab and starts a competing Gemini Nano session (the popup then flips to offline).
        if (Bridge.Paired && Bridge.Connected) { Notify("The companion is already connected. Switch to its Chrome window (Intelligent Watchdog companion)."); if (meeting != null) meeting.ClassifierChanged(); return; }
        OpenInBrowser(Bridge.Url);
        if (!Bridge.Connected) Notify("Companion pairing code: " + Bridge.PairCode + "  (type it in the page, then click Start)");
        if (meeting != null) meeting.ShowPairCode();
    }

    public void OpenTeleprompter()
    {
        if (Bridge == null) { Notify("The companion bridge is not running; see the log.", ToolTipIcon.Error); return; }
        OpenInBrowser(Bridge.Url + "teleprompter.html");
    }

    void OpenInBrowser(string url)
    {
        try
        {
            if (!string.IsNullOrEmpty(ChromeExe) && File.Exists(ChromeExe) && !string.IsNullOrEmpty(ChromeProfile))
            {
                Directory.CreateDirectory(ChromeProfile);
                Process.Start(new ProcessStartInfo(ChromeExe, "--user-data-dir=\"" + ChromeProfile + "\" --no-first-run --no-default-browser-check \"" + url + "\"") { UseShellExecute = false });
            }
            else Process.Start(new ProcessStartInfo(url) { UseShellExecute = true });
        }
        catch (Exception ex) { Log("trial: could not open " + url + ": " + ex.Message); }
    }

    public string ClassifierLabel()
    {
        if (Bridge == null) return "classifier off";
        if (!Bridge.Paired || !Bridge.Connected) return "companion offline";
        switch (Bridge.ClassifierState)
        {
            case "on_device_ready": return "on-device ready";
            case "ON_DEVICE_UNAVAILABLE": return "on-device UNAVAILABLE";
            case "downloading": return "model downloading";
            default: return "companion: " + Bridge.ClassifierState;
        }
    }

    // ---- Google Drive, milestone 1 (off unless trial.json "googleDrive": true): read-only metadata of picked files ----
    public Watchdog.GoogleConfig GConfig;
    public Watchdog.GoogleAuth GAuth;
    public Watchdog.DriveIndex Drive;
    public Watchdog.WorkspaceReader Workspace;
    public bool GoogleIsMock;

    public void StartDrive(string configPath, string dataDir)
    {
        string err;
        GConfig = Watchdog.GoogleConfig.Load(configPath, out err);
        if (GConfig == null) { Log("google: Drive is on in trial.json but " + err + "; Drive stays off"); return; }
        // A config whose endpoints are on this PC is the synthetic demo server (demo\mock-google.ps1): label everything
        // MOCK and keep its token and picked files apart from a real account's.
        try { GoogleIsMock = new Uri(GConfig.TokenEndpoint).IsLoopback; } catch { GoogleIsMock = false; }
        if (GoogleIsMock) { dataDir = Path.Combine(dataDir, "mock-google"); Log("google: MOCK Google test server configured (synthetic demo data, nothing real)"); }
        GAuth = new Watchdog.GoogleAuth(GConfig, new Watchdog.TokenStore(Path.Combine(dataDir, "google-token.bin"))) { Log = Log };
        Drive = new Watchdog.DriveIndex(Path.Combine(dataDir, "trial", "drive-picked.json"), GAuth, GConfig.DriveBase) { Log = Log };
        Workspace = new Watchdog.WorkspaceReader(GConfig, GAuth, Drive) { Log = Log };
        Drive.Changed += () => { if (Files != null) Files.SetExternal("drive", Drive.ToIndexed()); };
        // One Desktop OAuth client, Google's desktop Picker: consent and file selection in the browser, picked ids back
        // on the loopback redirect. Running it again picks more files.
        menu.Items.Insert(5, new ToolStripMenuItem("Choose Google Drive files...", null, (s, e) => ConnectDrive()));
        menu.Items.Insert(6, new ToolStripMenuItem("Disconnect Google Drive", null, (s, e) => DisconnectDrive()));
        Log("google: Drive integration on (" + (GAuth.Connected ? "connected" : "not connected") + ", " + Drive.Count + " picked file(s))");
        if (GAuth.Connected) RefreshDrive();
    }

    public void RefreshDrive()
    {
        if (Drive == null || GAuth == null || !GAuth.Connected) return;
        Task.Run(async () =>
        {
            try { await Drive.RefreshAsync(); }
            catch (Watchdog.GoogleAuthException ex) { Log("google: " + ex.Message); if (ex.NeedsReconnect) uiCtx.Post(_ => Notify("Google Drive: " + ex.Message, ToolTipIcon.Warning), null); }
            catch (Exception ex) { Log("google: Drive refresh failed: " + ex.Message); }
        });
    }

    void ConnectDrive()
    {
        if (GAuth == null) return;
        Notify("Opening Google in your browser: sign in and pick the files Meeting Supporter may see (names, dates and links; a Doc, Sheet or Slides file's text is read only when you click read on its card).");
        Task.Run(async () =>
        {
            try
            {
                var picked = await GAuth.ConnectAsync(url => { try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); } catch (Exception ex) { Log("google: could not open the browser: " + ex.Message); } }, TimeSpan.FromMinutes(10));
                if (picked.AccountChanged) Drive.Clear();   // another Google account: the old account's picks must not linger
                int added = Drive.AddPickedIds(picked.FileIds);
                Log("google: " + picked.FileIds.Count + " file(s) picked, " + added + " new");
                uiCtx.Post(_ => Notify(picked.FileIds.Count > 0 ? "Google Drive: " + added + " new file(s) added. Choose Google Drive files... again to add more." : "Google Drive connected, but no files were picked."), null);
                RefreshDrive();
            }
            catch (Exception ex) { Log("google: connect failed: " + ex.Message); uiCtx.Post(_ => Notify("Google Drive: " + ex.Message, ToolTipIcon.Warning), null); }
        });
    }

    // A picked Google Doc, Sheet or Slides opened read-only from its card. Content stays in the viewer window.
    public void ReadWorkspace(Watchdog.IndexedFile f)
    {
        if (Workspace == null || Drive == null || f == null) return;
        var p = Drive.FindByLink(f.Path);
        if (p == null) { Notify("That Drive file is no longer in your picked files."); return; }
        bool sheet = p.MimeType == Watchdog.WorkspaceReader.SheetMime;
        string kind = p.MimeType == Watchdog.WorkspaceReader.DocMime ? "Google Docs" : sheet ? "Google Sheets" : "Google Slides";
        var viewer = new Watchdog.WorkspaceViewer(p.Name ?? f.Name, GoogleIsMock ? "MOCK " + kind + " (synthetic data from the local test server, not Google)" : kind + " (live from your Google account)", sheet ? (Func<string, Task<Watchdog.WorkspaceContent>>)(r => Workspace.ReadRangeAsync(p.Id, r)) : null);
        viewer.Show();
        Task.Run(async () =>
        {
            try
            {
                var c = p.MimeType == Watchdog.WorkspaceReader.DocMime ? await Workspace.ReadDocAsync(p.Id) : sheet ? await Workspace.SheetInfoAsync(p.Id) : await Workspace.ReadSlidesAsync(p.Id);
                uiCtx.Post(_ => { try { viewer.Show(c); } catch {} }, null);
            }
            catch (Exception ex) { string why = ex is Watchdog.WorkspaceException || ex is Watchdog.GoogleAuthException ? ex.Message : ex.GetType().Name; uiCtx.Post(_ => { try { viewer.Fail(why); } catch {} }, null); }
        });
    }

    // Privacy and status panel: configured capability next to what is actually observed right now.
    public System.Collections.Generic.List<Watchdog.PrivacyLine> PrivacyLines()
    {
        var m = meeting;
        bool rec = m != null && !m.IsStopping;
        var l = new System.Collections.Generic.List<Watchdog.PrivacyLine>();
        string el = rec ? ((int)(DateTime.Now - m.StartedAt).TotalMinutes) + ":" + (DateTime.Now - m.StartedAt).Seconds.ToString("00") : "";
        l.Add(new Watchdog.PrivacyLine { Item = "Microphone", Configured = Trial ? "captured during a meeting" : "classic mode", Observed = rec ? "CAPTURING (" + el + ")" : "not capturing", Active = rec });
        l.Add(new Watchdog.PrivacyLine { Item = "System audio", Configured = "captured during a meeting", Observed = rec ? "CAPTURING (" + el + ")" : "not capturing", Active = rec });
        bool cloudAsr = Transcriber == "groq";
        l.Add(new Watchdog.PrivacyLine { Item = "Transcription", Configured = cloudAsr ? "CLOUD (Groq): audio leaves this PC" : Transcriber == "local" ? "local whisper.cpp (" + Path.GetFileName(WhisperModel) + ")" : Transcriber, Observed = rec ? (m.Chunks + " chunk(s) so far" + (cloudAsr ? ", sent to Groq" : ", on this PC")) : "idle", Active = rec && cloudAsr });
        l.Add(new Watchdog.PrivacyLine { Item = "On-device AI (Gemini Nano)", Configured = "only on device; cloud fallback blocked", Observed = ClassifierLabel() });
        bool a1;
        string cs = Watchdog.ExternalActivity.Describe("cloud-search", out a1, TimeSpan.FromSeconds(90));
        l.Add(new Watchdog.PrivacyLine { Item = "Cloud search (Gemini)", Configured = m != null && m.CloudOn ? "ALLOWED this meeting (short query only)" : "off", Observed = cs, Active = a1 });
        bool gConn = GAuth != null && GAuth.Connected;
        l.Add(new Watchdog.PrivacyLine { Item = "Google account" + (GoogleIsMock ? " (MOCK)" : ""), Configured = GConfig == null ? "Drive feature off" : gConn ? "connected (drive.file: picked files only)" : "not connected", Observed = gConn ? "token stored, encrypted" : "no token" });
        l.Add(new Watchdog.PrivacyLine { Item = "Picked Drive files", Configured = Drive == null ? "-" : Drive.Count + " file(s)", Observed = Drive == null ? "-" : "names and dates only; text read only when you click read" });
        bool a2, a3;
        string ga = Watchdog.ExternalActivity.Describe("google-api", out a2), gs = Watchdog.ExternalActivity.Describe("google-signin", out a3);
        l.Add(new Watchdog.PrivacyLine { Item = "Data to Google (API)", Configured = GConfig == null ? "off" : "read-only allowlist", Observed = ga, Active = a2 });
        l.Add(new Watchdog.PrivacyLine { Item = "Google sign-in traffic", Configured = GConfig == null ? "off" : "token refresh as needed", Observed = gs, Active = a3 });
        l.Add(new Watchdog.PrivacyLine { Item = "Transcript", Configured = TrialTranscriptDir + (TrialTranscriptDir != null && Regex.IsMatch(TrialTranscriptDir, "OneDrive|Dropbox|Google Drive|iCloud") ? "  (SYNCED FOLDER)" : ""), Observed = rec ? "writing line by line" : "not writing" });
        return l;
    }

    PrivacyPanelHolder privacyHolder = new PrivacyPanelHolder();
    class PrivacyPanelHolder { public Watchdog.PrivacyPanel Panel; }
    public void ShowPrivacy()
    {
        if (privacyHolder.Panel != null && !privacyHolder.Panel.IsDisposed) { privacyHolder.Panel.Activate(); return; }
        privacyHolder.Panel = new Watchdog.PrivacyPanel(PrivacyLines, () => { var m = meeting; if (m != null && !m.IsStopping) m.Stop(); }, () => DisconnectDrive(), () => { var m = meeting; if (m != null) m.CloudOff(); });
        privacyHolder.Panel.Show();
    }

    void DisconnectDrive()
    {
        if (GAuth == null) return;
        Task.Run(async () =>
        {
            bool revoked = await GAuth.DisconnectAsync();
            Drive.Clear();
            // F5: say what really happened at Google.
            uiCtx.Post(_ => Notify(revoked ? "Google Drive disconnected: access revoked at Google, local token and file list deleted."
                                           : "Google Drive disconnected on this PC (token and file list deleted), but Google did not confirm the revocation. Remove Meeting Supporter's access at myaccount.google.com/connections.", revoked ? ToolTipIcon.Info : ToolTipIcon.Warning), null);
        });
    }

    // Pool thread. The classifier only proposes; the deterministic policy decides; the file index answers.
    Watchdog.Decision OnClassification(Watchdog.Intent intent, Watchdog.BridgeEvent ev)
    {
        var m = meeting;
        if (m == null) return new Watchdog.Decision { Reason = "no_meeting" };
        Policy.CloudEnabled = m.CloudOn;
        intent.Speaker = ev.Speaker ?? "";   // from the audio channel, never from the model
        var d = Policy.Evaluate(intent, ev.Text, DateTime.Now);
        if (d.Allowed && d.Action == Watchdog.Actions.File)
        {
            var sw = Stopwatch.StartNew();
            var hits = Files != null ? Files.Search(d.Query, 3) : new System.Collections.Generic.List<Watchdog.FileHit>();
            Log("  file search " + sw.ElapsedMilliseconds + " ms, " + hits.Count + " hits, card at " + DateTime.Now.ToString("HH:mm:ss.fff"));
            if (hits.Count > 0) { Implicit.MarkShown(hits[0].File); uiCtx.Post(_ => m.ShowFiles(d.Query, hits, intent.Source), null); }   // nothing found: stay silent
        }
        else if (!d.Allowed && d.Reason == "cloud_disabled")
            uiCtx.Post(_ => m.ShowNote("Web lookup possible; turn on Cloud search to allow it."), null);
        else if (!d.Allowed && d.Reason == "web_needs_your_voice")
            uiCtx.Post(_ => m.ShowNote("Another participant asked for a web lookup. Nothing was sent; ask it yourself to search."), null);
        return d;
    }

    public bool OnDeviceReady { get { return Bridge != null && Bridge.Paired && Bridge.Connected && Bridge.ClassifierState == "on_device_ready"; } }

    // Meeting worker thread: one transcript line -> companion (on-device) or rules fallback.
    public void Route(string speaker, string text, string context)
    {
        if (ImplicitFileRefs) DetectImplicit(text);
        if (OnDeviceReady) { Bridge.Enqueue(speaker, text, context); return; }
        var i = Watchdog.RuleClassifier.Classify(text);
        if (i.Action == Watchdog.Actions.None) return;
        var d = OnClassification(i, new Watchdog.BridgeEvent { Speaker = speaker, Text = text, Context = context });
        Log("  rules_fallback: " + i.Action + " -> " + d);
    }

    // Meeting worker thread. Separate from the explicit pathway above: exact, local title matches only (see ImplicitFileRefs).
    void DetectImplicit(string text)
    {
        var m = meeting;
        if (m == null || Files == null) return;
        try
        {
            foreach (var r in Implicit.Detect(text, Files.Snapshot()))
            {
                Log("  implicit file reference: " + r + (r.Files.Count > 0 ? ", top " + r.Files[0].Id : "") + (r.Status == "suppressed" ? "" : ", card at " + DateTime.Now.ToString("HH:mm:ss.fff")));
                if (r.Status == "match")
                {
                    var hits = new System.Collections.Generic.List<Watchdog.FileHit> { new Watchdog.FileHit { File = r.Files[0], Score = 1, Why = "named in the meeting" } };
                    uiCtx.Post(_ => m.ShowFiles(r.Title, hits, "mentioned"), null);
                }
                else if (r.Status == "ambiguous") uiCtx.Post(_ => m.ShowAmbiguous(r.Title, r.Files), null);
            }
        }
        catch (Exception ex) { Log("  implicit file reference failed: " + ex.Message); }
    }

    void OnWebResult(System.Text.Json.JsonElement b)
    {
        var m = meeting;
        if (m == null || !m.CloudOn) return;
        System.Text.Json.JsonElement err;
        if (b.TryGetProperty("error", out err) && err.ValueKind == System.Text.Json.JsonValueKind.String)
        {
            string why = Watchdog.TextNorm.Clean(err.GetString(), 120);
            Log("  web search failed in the companion: " + why);
            uiCtx.Post(_ => m.ShowNote("Cloud search failed: " + why), null);
            return;
        }
        Func<string, int, string> str = (k, n) => { System.Text.Json.JsonElement v; return b.TryGetProperty(k, out v) && v.ValueKind == System.Text.Json.JsonValueKind.String ? Watchdog.TextNorm.Clean(v.GetString(), n) : ""; };
        string title = "", url = ""; int count = 0;
        System.Text.Json.JsonElement src;
        if (b.TryGetProperty("sources", out src) && src.ValueKind == System.Text.Json.JsonValueKind.Array)
            foreach (var s in src.EnumerateArray())
            {
                if (s.ValueKind != System.Text.Json.JsonValueKind.Object) continue;
                System.Text.Json.JsonElement t, u;
                string uu = s.TryGetProperty("uri", out u) && u.ValueKind == System.Text.Json.JsonValueKind.String ? u.GetString() : "";
                if (!uu.StartsWith("https://")) continue;
                if (count == 0) { url = uu; title = s.TryGetProperty("title", out t) && t.ValueKind == System.Text.Json.JsonValueKind.String ? Watchdog.TextNorm.Clean(t.GetString(), 120) : ""; }
                count++;
            }
        bool grounded = b.TryGetProperty("grounded", out var g) && g.ValueKind == System.Text.Json.JsonValueKind.True && count > 0;
        string q = str("query", 80), ans = str("answer", 600);
        Log("  web result: grounded=" + grounded + ", sources=" + count);
        uiCtx.Post(_ => m.ShowWeb(q, ans, title, url, grounded, count), null);
    }

    public void ToggleMeeting()
    {
        if (meeting != null)
        {
            if (meeting.IsStopping) { Log("meeting toggle ignored: the previous meeting is still saving"); Notify("Still saving the last meeting; try again in a moment."); return; }
            meeting.Stop(); WriteState(); return;
        }
        if (Trial) { StartTrialMeeting(); WriteState(); return; }
        if (string.IsNullOrEmpty(ClaudeExe)) { Notify("Meeting assist needs the claude CLI on PATH.", ToolTipIcon.Error); return; }
        if (Transcriber == "groq")
        {
            if (string.IsNullOrEmpty(GroqKey)) { Notify("Meeting assist needs the GROQ_API_KEY environment variable.", ToolTipIcon.Error); return; }
        }
        else
        {
            if (string.IsNullOrEmpty(FfmpegExe)) { Notify("Meeting assist needs ffmpeg on PATH.", ToolTipIcon.Error); return; }
            if (!File.Exists(WhisperModel)) { Notify("Whisper model not found: " + WhisperModel, ToolTipIcon.Error); return; }
        }
        try
        {
            PurgeStaleMeetingAudio();   // F6: leftovers of a crashed classic meeting (audio, screenshots) go before a new one starts
            meeting = new MeetingAssist(this);
            meeting.Finished = () => { meeting = null; tray.Text = "clcx: ready"; };
            meeting.Start();
            tray.Text = "clcx: meeting assist on";
        }
        catch (Exception ex) { meeting = null; Notify("Meeting assist failed to start: " + ex.Message, ToolTipIcon.Error); }
    }

    // Trial: no Claude, no screenshots, no summary. Audio never goes to the cloud unless "groq" was chosen explicitly.
    void StartTrialMeeting()
    {
        if (Transcriber == "local")
        {
            if (string.IsNullOrEmpty(FfmpegExe)) { Notify("Local transcription unavailable: ffmpeg is not on PATH. Trial mode does not fall back to cloud transcription.", ToolTipIcon.Error); return; }
            if (!File.Exists(WhisperModel)) { Notify("Local transcription unavailable: Whisper model not found at " + WhisperModel + ". Trial mode does not fall back to cloud transcription. Run trial.ps1 -Status.", ToolTipIcon.Error); return; }
        }
        else if (Transcriber == "groq")
        {
            if (string.IsNullOrEmpty(GroqKey)) { Notify("Groq was selected explicitly but GROQ_API_KEY is not set.", ToolTipIcon.Error); return; }
        }
        else if (Transcriber == "synthetic")
        {
            if (string.IsNullOrEmpty(SyntheticFixture) || !File.Exists(SyntheticFixture)) { Notify("Synthetic transcriber selected but the fixture is missing: " + SyntheticFixture, ToolTipIcon.Error); return; }
        }
        else { Notify("Unknown transcriber '" + Transcriber + "' in trial.json.", ToolTipIcon.Error); return; }
        try
        {
            Policy.Reset();
            Implicit.Reset();
            if (Bridge != null) Bridge.ResetPairingLockout();
            RefreshDrive();   // picked Drive files: current names, trashed or unshared ones drop out
            if (Bridge != null) Bridge.ClearQueue();
            meeting = new MeetingAssist(this);
            meeting.Finished = () => { meeting = null; tray.Text = "clcx: ready"; WriteState(); };
            meeting.Start();
            tray.Text = "clcx: Meeting Supporter on";
        }
        catch (Exception ex) { meeting = null; Notify("Meeting Supporter failed to start: " + ex.Message, ToolTipIcon.Error); }
    }

    public void Notify(string msg, ToolTipIcon icon = ToolTipIcon.Info)
    {
        Log(msg);
        tray.ShowBalloonTip(4000, "clcx", msg, icon);
    }

    readonly object logGate = new object();
    public void Log(string msg)
    {
        lock (logGate) try { File.AppendAllText(LogPath, DateTime.Now.ToString("s") + "  " + msg + Environment.NewLine); } catch {}
    }

    void SetBusy(bool b, string what)
    {
        busy = b;
        tray.Icon = b ? SystemIcons.Information : SystemIcons.Application;
        tray.Text = b ? ("clcx: asking " + what + "...") : "clcx: ready";
    }

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == WM_HOTKEY && (int)m.WParam == HOTKEY_ID) OnHotkey();
        if (m.Msg == WM_HOTKEY && (int)m.WParam == MEETING_ID) ToggleMeeting();
        base.WndProc(ref m);
    }

    void WaitForModifiersUp(uint extra = 0)
    {
        int[] keys = { 0x11, 0x12, 0x10, 0x5B, 0x5C, (int)extra }; // ctrl alt shift win win hotkey
        for (int i = 0; i < 100; i++)
        {
            bool down = false;
            foreach (int k in keys) if ((GetAsyncKeyState(k) & 0x8000) != 0) down = true;
            if (!down) return;
            Thread.Sleep(10);
        }
    }

    static void Chord(byte key)
    {
        keybd_event(0x11, 0, 0, UIntPtr.Zero);
        keybd_event(key, 0, 0, UIntPtr.Zero);
        keybd_event(key, 0, 2, UIntPtr.Zero);
        keybd_event(0x11, 0, 2, UIntPtr.Zero);
    }

    static string TryGetText() { try { return Clipboard.ContainsText() ? Clipboard.GetText() : null; } catch { return null; } }
    static void TrySetText(string t)
    {
        for (int i = 0; i < 10; i++) { try { if (string.IsNullOrEmpty(t)) Clipboard.Clear(); else Clipboard.SetText(t); return; } catch { Thread.Sleep(30); } }
    }

    void OnHotkey()
    {
        if (busy) { Notify("Still working on the last request."); return; }
        busy = true;   // set now: DoEvents below can deliver another hotkey press
        IntPtr target = GetForegroundWindow();
        WaitForModifiersUp(HotkeyVk);

        string saved = TryGetText();
        TrySetText(null);
        Chord(0x43); // Ctrl+C
        string sel = null;
        for (int i = 0; i < 40 && sel == null; i++) { Application.DoEvents(); Thread.Sleep(15); sel = TryGetText(); }

        var m = sel == null ? null : Regex.Match(sel, @"^\s*(?:(cl|cx)\b[\s:,.\-]*)?(.+)$", RegexOptions.Singleline | RegexOptions.IgnoreCase);
        if (m == null || !m.Success || m.Groups[2].Value.Trim().Length == 0)
        {
            busy = false;
            TrySetText(saved);
            Notify("Nothing was selected.", ToolTipIcon.Warning);
            return;
        }

        bool codex = m.Groups[1].Value.ToLower() == "cx";
        string prompt = m.Groups[2].Value.Trim();
        string who = codex ? "Codex" : "Claude";
        SetBusy(true, who);
        Log(who + " <- " + prompt.Length + " chars");   // F6: the selected text is not logged

        var ui = SynchronizationContext.Current;
        Task.Run(() =>
        {
            string answer = null, error = null;
            try { answer = codex ? RunCodex(prompt) : RunClaude(prompt); }
            catch (Exception ex) { error = ex.Message; }
            ui.Post(_ => Finish(target, saved, who, answer, error), null);
        });
    }

    void Finish(IntPtr target, string saved, string who, string answer, string error)
    {
        SetBusy(false, who);
        if (error != null || string.IsNullOrWhiteSpace(answer))
        {
            TrySetText(saved);
            Notify(who + " failed: " + (error ?? "empty answer"), ToolTipIcon.Error);
            return;
        }
        answer = Plain(answer);
        Log(who + " -> " + answer.Length + " chars");
        TrySetText(answer);
        if (GetForegroundWindow() != target) SetForegroundWindow(target);
        Thread.Sleep(80);
        if (GetForegroundWindow() != target)
        {
            Notify(who + "'s answer is on the clipboard; paste it with Ctrl+V.");
            return;
        }
        WaitForModifiersUp();
        Chord(0x56); // Ctrl+V replaces the still-selected text
        var t = new System.Windows.Forms.Timer { Interval = 600 };
        t.Tick += (s, e) => { t.Stop(); t.Dispose(); TrySetText(saved); };
        t.Start();
    }

    // Safety net for formatting the model slips in despite the instruction.
    public static string Plain(string t)
    {
        t = t.Replace("\r\n", "\n");
        t = Regex.Replace(t, @"^\s*```[^\n]*\n?", "", RegexOptions.Multiline);           // code fences
        t = Regex.Replace(t, @"^[ \t]*#{1,6}[ \t]*", "", RegexOptions.Multiline);         // headings
        t = Regex.Replace(t, @"^([ \t]*)[*\u2022\u25CF\u25AA\u2023+-][ \t]+", "$1", RegexOptions.Multiline); // bullets
        t = Regex.Replace(t, @"(\*\*|__)(.+?)\1", "$2");                                 // bold
        t = Regex.Replace(t, @"(?<![\w*])\*(?!\s)([^*\n]+?)(?<!\s)\*(?![\w*])", "$1");   // italics
        t = Regex.Replace(t, @"(?<=\s|^)\*+|\*+(?=\s|$)", "", RegexOptions.Multiline);   // stray asterisks (keeps 9*9)
        t = t.Replace("`", "").Replace("#", "");
        t = t.Replace(" \u2014 ", ", ").Replace("\u2014", ", ").Replace("\u2013", "-");
        t = t.Replace("\u2018", "'").Replace("\u2019", "'").Replace("\u201C", "\"").Replace("\u201D", "\"").Replace("\u2026", "...");
        t = Regex.Replace(t, @"[\u2190-\u21FF\u2600-\u27BF\u2B00-\u2BFF]|\uD83C[\uDC00-\uDFFF]|\uD83D[\uDC00-\uDFFF]|\uD83E[\uDD00-\uDFFF]|\uFE0F", "");  // arrows, emoji
        t = Regex.Replace(t, @"[ \t]+\n", "\n");
        t = Regex.Replace(t, @"\n{3,}", "\n\n");
        return t.Trim().Replace("\n", Environment.NewLine);
    }

    string Instr() { return Instruction.Replace("{DATE}", DateTime.Now.ToString("yyyy-MM-dd")); }

    string RunClaude(string prompt)
    {
        // No MCP servers or plugin hooks: the helper needs neither and they slow every start.
        // The debug file shows where a slow start spends its time.
        var args = "-p --strict-mcp-config --settings \"{\\\"disableAllHooks\\\":true}\" --debug-file \"" + Path.Combine(WorkDir, "claude-debug.log") + "\" --tools \"WebSearch,WebFetch\" --allowedTools \"WebSearch,WebFetch\" --append-system-prompt \"" + Instr().Replace("\"", "\\\"") + "\"";
        if (!string.IsNullOrEmpty(ClaudeModel)) args += " --model " + ClaudeModel;
        if (!string.IsNullOrEmpty(ClaudeEffort)) args += " --effort " + ClaudeEffort;
        return Run(ClaudeExe, args, prompt, null);
    }

    // Meeting calls: web search plus Read (for the screenshot), run inside the session folder.
    public string RunMeetingClaude(string prompt, string cwd)
    {
        string instr = MeetingInstruction.Replace("{DATE}", DateTime.Now.ToString("yyyy-MM-dd"));
        // Release blocker F1: no WebFetch, Read only inside the meeting folder, nothing else approved (see ClassicMeeting).
        var args = Watchdog.ClassicMeeting.ClaudeArgs(instr, cwd, ClaudeModel, MeetingEffort);
        return Run(ClaudeExe, args, prompt, null, cwd);
    }

    string RunCodex(string prompt)
    {
        string outFile = Path.Combine(WorkDir, "codex-last.txt");
        try { File.Delete(outFile); } catch {}
        var args = "exec --skip-git-repo-check --ephemeral -s read-only --color never -c web_search=\"live\"";
        if (!string.IsNullOrEmpty(CodexModel)) args += " -m " + CodexModel;
        args += " -o \"" + outFile + "\" -";
        Run(CodexExe, args, Instr() + "\n\n" + prompt, outFile);
        return File.Exists(outFile) ? File.ReadAllText(outFile, Encoding.UTF8) : null;
    }

    public string Run(string exe, string args, string stdin, string outFile, string cwd = null)
    {
        if (string.IsNullOrEmpty(exe)) throw new Exception("CLI not found on PATH");
        var psi = new ProcessStartInfo(exe, args)
        {
            UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = cwd ?? WorkDir,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardInputEncoding = new UTF8Encoding(false), StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8
        };
        // A call that lands on a CLI update waits for the download (once 90s); updates happen elsewhere.
        if (exe == ClaudeExe) psi.Environment["DISABLE_AUTOUPDATER"] = "1";
        var sw = Stopwatch.StartNew();
        using (var p = Process.Start(psi))
        {
            var so = p.StandardOutput.ReadToEndAsync();
            var se = p.StandardError.ReadToEndAsync();
            if (stdin != null) p.StandardInput.Write(stdin);
            p.StandardInput.Close();
            if (!p.WaitForExit(TimeoutSec * 1000)) { try { p.Kill(true); } catch {} throw new Exception("timed out after " + TimeoutSec + "s"); }
            p.WaitForExit();
            Log("  " + Path.GetFileNameWithoutExtension(exe) + " took " + (int)sw.Elapsed.TotalSeconds + "s");
            if (p.ExitCode != 0)
            {
                string err = (se.Result + "\n" + so.Result).Trim();
                var lines = err.Split('\n');
                throw new Exception("exit " + p.ExitCode + ": " + lines[lines.Length - 1].Trim());
            }
            return so.Result;
        }
    }

    public void Dispose()
    {
        UnregisterHotKey(Handle, HOTKEY_ID);
        UnregisterHotKey(Handle, MEETING_ID);
        if (meeting != null) meeting.Abort();
        if (Bridge != null) Bridge.Dispose();
        if (Files != null) Files.Dispose();
        tray.Visible = false;
        tray.Dispose();
        DestroyHandle();
    }
}

// ---------- WASAPI capture: system audio (loopback) or the default microphone ----------
[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class MMDeviceEnumeratorCom {}
[ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDeviceEnumerator
{
    void EnumAudioEndpoints(int dataFlow, int stateMask, out IntPtr devices);
    void GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice device);
}
[ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDevice
{
    void Activate(ref Guid iid, int clsCtx, IntPtr activationParams, [MarshalAs(UnmanagedType.IUnknown)] out object iface);
}
[ComImport, Guid("1CB9AD4C-DBFA-4c32-B178-C2F568A703B2"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioClient
{
    void Initialize(int shareMode, int streamFlags, long bufferDuration, long periodicity, IntPtr format, IntPtr sessionGuid);
    void GetBufferSize(out uint frames);
    void GetStreamLatency(out long latency);
    void GetCurrentPadding(out uint padding);
    void IsFormatSupported(int shareMode, IntPtr format, out IntPtr closest);
    void GetMixFormat(out IntPtr format);
    void GetDevicePeriod(out long def, out long min);
    void Start();
    void Stop();
    void Reset();
    void SetEventHandle(IntPtr h);
    void GetService(ref Guid iid, [MarshalAs(UnmanagedType.IUnknown)] out object iface);
}
[ComImport, Guid("C8ADBD64-E71E-48a0-A4DE-185C395CD317"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioCaptureClient
{
    void GetBuffer(out IntPtr data, out uint frames, out uint flags, out long devPos, out long qpcPos);
    void ReleaseBuffer(uint frames);
    void GetNextPacketSize(out uint frames);
}

// Writes 16 kHz mono float32 to the current chunk file; silence fills gaps so both sources stay in step.
public class AudioSource
{
    public const int Rate = 16000;
    public string Name;
    bool loopback;
    volatile bool running;
    Thread thread;
    readonly object gate = new object();
    FileStream fs;
    long written;
    Stopwatch chunkClock = new Stopwatch();
    public Action<string> Log = s => {};
    // resampler state
    int srcRate = 48000; long phase; double sum; int count;
    byte[] outBuf = new byte[0];

    public AudioSource(string name, bool loopback) { Name = name; this.loopback = loopback; }

    public void Start(string path)
    {
        fs = new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.Read);
        chunkClock.Restart();
        running = true;
        thread = new Thread(Loop) { IsBackground = true, Name = "capture " + Name };
        thread.Start();
    }

    public void Stop() { running = false; if (thread != null) thread.Join(2000); }

    // Closes the current chunk (padded with silence to wall-clock length) and starts the next one.
    public void Rotate(string nextPath)
    {
        lock (gate)
        {
            Pad();
            fs.Dispose();
            fs = nextPath == null ? null : new FileStream(nextPath, FileMode.Create, FileAccess.Write, FileShare.Read);
            written = 0;
            chunkClock.Restart();
        }
    }

    void Pad()
    {
        long expected = (long)(chunkClock.Elapsed.TotalSeconds * Rate);
        long missing = expected - written;
        if (missing <= 0) return;
        var zeros = new byte[Math.Min(missing, Rate) * 4];
        while (missing > 0)
        {
            int n = (int)Math.Min(missing, zeros.Length / 4);
            fs.Write(zeros, 0, n * 4);
            missing -= n; written += n;
        }
    }

    void Loop()
    {
        while (running)
        {
            IAudioClient client = null; IAudioCaptureClient cap = null; object devObj = null, clientObj = null, capObj = null;
            IntPtr fmt = IntPtr.Zero;
            try
            {
                var en = (IMMDeviceEnumerator)new MMDeviceEnumeratorCom();
                IMMDevice dev; en.GetDefaultAudioEndpoint(loopback ? 0 : 1, 0, out dev);
                devObj = dev;
                Guid iidClient = typeof(IAudioClient).GUID;
                dev.Activate(ref iidClient, 23, IntPtr.Zero, out clientObj);
                client = (IAudioClient)clientObj;
                client.GetMixFormat(out fmt);
                int tag = Marshal.ReadInt16(fmt, 0), channels = Marshal.ReadInt16(fmt, 2), bits = Marshal.ReadInt16(fmt, 14);
                srcRate = Marshal.ReadInt32(fmt, 4);
                bool isFloat = tag == 3;
                if (tag == unchecked((short)0xFFFE)) { var sub = new byte[16]; Marshal.Copy(fmt + 24, sub, 0, 16); isFloat = new Guid(sub) == new Guid("00000003-0000-0010-8000-00aa00389b71"); }
                client.Initialize(0, loopback ? 0x20000 : 0, 10000000, 0, fmt, IntPtr.Zero);
                Guid iidCap = typeof(IAudioCaptureClient).GUID;
                client.GetService(ref iidCap, out capObj);
                cap = (IAudioCaptureClient)capObj;
                client.Start();
                Log("  " + Name + " capture: " + srcRate + " Hz, " + channels + " ch, " + bits + (isFloat ? "-bit float" : "-bit"));
                while (running)
                {
                    Thread.Sleep(20);
                    uint n; cap.GetNextPacketSize(out n);
                    while (n > 0 && running)
                    {
                        IntPtr data; uint frames, flags; long a, b;
                        cap.GetBuffer(out data, out frames, out flags, out a, out b);
                        Convert(data, (int)frames, channels, bits, isFloat, (flags & 2) != 0);
                        cap.ReleaseBuffer(frames);
                        cap.GetNextPacketSize(out n);
                    }
                }
                client.Stop();
            }
            catch (Exception ex) { Log("  " + Name + " capture error (retrying): " + ex.Message); Thread.Sleep(1000); }
            finally
            {
                if (fmt != IntPtr.Zero) Marshal.FreeCoTaskMem(fmt);
                foreach (var o in new[] { capObj, clientObj, devObj }) if (o != null) try { Marshal.ReleaseComObject(o); } catch {}
            }
        }
    }

    void Convert(IntPtr data, int frames, int channels, int bits, bool isFloat, bool silent)
    {
        int bps = bits / 8, block = bps * channels;
        var raw = new byte[frames * block];
        if (!silent) Marshal.Copy(data, raw, 0, raw.Length);
        int outMax = (int)((long)frames * Rate / srcRate) + 2;
        if (outBuf.Length < outMax * 4) outBuf = new byte[outMax * 4];
        int outN = 0;
        for (int f = 0; f < frames; f++)
        {
            double s = 0;
            if (!silent)
            {
                for (int c = 0; c < channels; c++)
                {
                    int o = f * block + c * bps;
                    if (isFloat && bps == 4) s += BitConverter.ToSingle(raw, o);
                    else if (bps == 2) s += BitConverter.ToInt16(raw, o) / 32768.0;
                    else if (bps == 3) s += ((raw[o] << 8 | raw[o + 1] << 16 | raw[o + 2] << 24) >> 8) / 8388608.0;
                    else if (bps == 4) s += BitConverter.ToInt32(raw, o) / 2147483648.0;
                }
                s /= channels;
            }
            sum += s; count++;
            phase += Rate;
            if (phase >= srcRate)
            {
                phase -= srcRate;
                float v = (float)(sum / count);
                sum = 0; count = 0;
                if (outN < outMax) { BitConverter.TryWriteBytes(new Span<byte>(outBuf, outN * 4, 4), v); outN++; }
            }
        }
        lock (gate) { if (fs != null) { fs.Write(outBuf, 0, outN * 4); written += outN; } }
    }
}

// ---------- One meeting session ----------
public class MeetingAssist
{
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr ctx);
    [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr h, uint flags);
    [DllImport("user32.dll")] static extern bool GetMonitorInfo(IntPtr mon, ref MONITORINFO mi);
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }
    [StructLayout(LayoutKind.Sequential)] struct MONITORINFO { public int cbSize; public RECT rcMonitor, rcWork; public uint dwFlags; }

    ClcxHelper host;
    public Action Finished;
    string dir, shotPath, transcriptPath;
    AudioSource them, me;
    MeetingPanel panel;
    SynchronizationContext ui;
    System.Windows.Forms.Timer chunkTimer, shotTimer, assistTimer, clockTimer;
    readonly System.Collections.Concurrent.BlockingCollection<Action> work = new System.Collections.Concurrent.BlockingCollection<Action>();
    Thread worker;
    DateTime started;
    int chunkNo;
    double chunkStartSec;
    readonly object tGate = new object();
    readonly System.Collections.Generic.List<string> lines = new System.Collections.Generic.List<string>();
    int linesAtLastAssist = -1;
    volatile bool assistBusy, stopping, aborted, assistAfterChunk;
    string lastSummary = "";
    string lastReply = "";

    public MeetingAssist(ClcxHelper h) { host = h; }

    // ---- Trial V0.1 ----
    Watchdog.TranscriptWriter tw;
    Watchdog.TrialPanel tpanel;
    System.Collections.Generic.List<Watchdog.TranscriptLine> synth;
    int synthNext;
    bool demoPending;        // synthetic demo: prepared, waiting for the user's Start Demo click
    DateTime synthStart;     // when playback started (the script's 0:00)
    string lastLine = "";
    public bool CloudOn { get { return tpanel != null && tpanel.CloudOn; } }
    public void CloudOff() { if (tpanel != null) tpanel.CloudOff(); }
    public int Chunks { get { return chunkNo; } }
    public bool IsStopping { get { return stopping; } }
    public DateTime StartedAt { get { return started; } }
    public bool PanelVisible { get { return tpanel != null && tpanel.Visible; } }

    void StartTrial()
    {
        tw = new Watchdog.TranscriptWriter(string.IsNullOrEmpty(host.TrialTranscriptDir) ? host.MeetingNotesDir : host.TrialTranscriptDir, started, host.Transcriber == "local" ? "local whisper.cpp, " + Path.GetFileName(host.WhisperModel) : host.Transcriber == "groq" ? "Groq " + host.GroqModel + ", cloud" : "synthetic fixture");
        host.Log("Meeting Supporter (trial) started, transcript: " + tw.TxtPath);
        host.Log("  same-clause rule for file requests: " + (host.Policy.SameClauseRule ? "on" : "off (rollback)") + ", implicit file references " + (host.ImplicitFileRefs ? "on" : "off"));
        worker = new Thread(() => { foreach (var a in work.GetConsumingEnumerable()) { try { a(); } catch (Exception ex) { host.Log("  meeting worker: " + ex.Message); } } }) { IsBackground = true, Name = "meeting worker" };
        worker.Start();
        tpanel = new Watchdog.TrialPanel(host.Transcriber == "groq" ? "Groq (cloud)" : host.Transcriber);
        tpanel.StopRequested += Stop;
        tpanel.CompanionRequested += host.OpenCompanion;
        tpanel.TeleprompterRequested += host.OpenTeleprompter;
        tpanel.PrivacyRequested += host.ShowPrivacy;
        tpanel.ReadRequested += host.ReadWorkspace;
        tpanel.DriveLabel = host.GoogleIsMock ? "Google Drive (MOCK test server)" : "Google Drive";
        tpanel.CloudToggled += on => host.Log("  cloud web search " + (on ? "enabled" : "disabled") + " for this meeting");
        tpanel.FindRequested += q =>
        {
            var i = new Watchdog.Intent { Action = Watchdog.Actions.File, Query = q, Source = "manual" };
            var d = host.Policy.Evaluate(i, q, DateTime.Now);
            if (!d.Allowed) { if (d.Reason == "duplicate_query") host.Policy.ForgetQueries(); d.Query = Watchdog.IntentPolicy.CleanQuery(q); }   // F9: never resets the cloud search cap
            var hits = host.Files != null ? host.Files.Search(d.Query, 3) : new System.Collections.Generic.List<Watchdog.FileHit>();
            ShowFiles(d.Query, hits, "manual");
        };
        tpanel.CanOpen = p => host.Files != null && ((host.Files.ByPath(p) != null && File.Exists(p) && host.Files.InScope(p)) || (host.Files.External(p) != null && Watchdog.FileOpenPolicy.IsSafeLink(p) && !host.GoogleIsMock));
        tpanel.Show();
        ClassifierChanged();
        if (host.Bridge != null && !host.OnDeviceReady) ShowPairCode();
        if (host.Transcriber == "synthetic")
        {
            // Preparation is separate from playback: the script does not advance until the user presses Start Demo,
            // which is enabled once the companion reports the on-device model ready. Real meetings are unchanged.
            synth = Watchdog.SyntheticScript.Parse(File.ReadAllText(host.SyntheticFixture));
            synthNext = 0;
            demoPending = true;
            tpanel.StartDemoRequested += StartSyntheticPlayback;
            tpanel.SetDemo(true, host.OnDeviceReady);
            tpanel.SetLive("Synthetic demo prepared. Pair the companion, wait for the on-device model, then press Start Demo.");
            host.Log("  synthetic demo prepared (" + synth.Count + " lines); waiting for Start Demo");
            if (host.SyntheticAutoStart) StartSyntheticPlayback();   // unattended test harnesses only ("syntheticAutoStart": true)
        }
        else
        {
            them = new AudioSource("system audio", true) { Log = host.Log };
            me = new AudioSource("mic", false) { Log = host.Log };
            chunkNo = 1; chunkStartSec = 0;
            them.Start(ChunkPath("them", chunkNo));
            me.Start(ChunkPath("me", chunkNo));
            chunkTimer = MakeTimer(host.MeetingChunkSec, Rotate);
        }
        clockTimer = MakeTimer(1, UpdateStatus);
    }

    void StartSyntheticPlayback()
    {
        if (!demoPending || stopping) return;
        demoPending = false;
        synthStart = DateTime.Now;
        host.Log("  synthetic demo playback started (on-device ready: " + host.OnDeviceReady + ")");
        tpanel.SetLive("Listening. Results show up here only when you ask for something.");
        chunkTimer = new System.Windows.Forms.Timer { Interval = 250 };
        chunkTimer.Tick += (s, e) => SynthTick();
        chunkTimer.Start();
    }

    void SynthTick()
    {
        double now = (DateTime.Now - synthStart).TotalSeconds * host.SyntheticSpeed;
        double lead = (synthStart - started).TotalSeconds;   // transcript times stay relative to the meeting start
        var segs = new System.Collections.Generic.List<Tuple<double, string>>();
        while (synthNext < synth.Count && synth[synthNext].OffsetSec <= now)
        {
            var l = synth[synthNext++];
            segs.Add(Tuple.Create(lead + l.OffsetSec / host.SyntheticSpeed, l.Speaker + ": " + l.Text));
        }
        if (segs.Count > 0) { var copy = segs; work.Add(() => AddSegments(copy)); }
    }

    // Trial path for new transcript segments ("Me: text" / "Them: text").
    void AddSegments(System.Collections.Generic.List<Tuple<double, string>> segs)
    {
        if (aborted || segs.Count == 0) return;
        var add = new System.Collections.Generic.List<Watchdog.TranscriptLine>();
        foreach (var s in segs)
        {
            int c = s.Item2.IndexOf(": ");
            add.Add(new Watchdog.TranscriptLine { OffsetSec = s.Item1, Wall = started.AddSeconds(s.Item1), Speaker = s.Item2.Substring(0, c), Text = s.Item2.Substring(c + 2) });
        }
        try { tw.Add(add); } catch (Exception ex) { host.Log("  transcript write failed: " + ex.Message); }
        lock (tGate) foreach (var l in add) lines.Add("[" + l.Stamp() + "] " + l.Speaker + ": " + l.Text);
        // Each line becomes one short classification event with the previous line as context. Never the whole transcript.
        // Without a ready on-device companion, the deterministic rules classifier stands in (labelled rules_fallback).
        foreach (var l in add) { host.Route(l.Speaker, l.Text, lastLine); lastLine = l.Text; }
        string tail = Tail(2);
        ui.Post(_ => { if (tpanel != null && !aborted) tpanel.SetLive(tail); }, null);
    }

    public void ClassifierChanged()
    {
        if (tpanel == null) return;
        tpanel.SetClassifier(host.ClassifierLabel());
        bool ready = host.OnDeviceReady;
        if (host.Bridge != null && host.Bridge.Paired && host.Bridge.Connected) tpanel.SetPairCode("");   // paired: the code line goes away
        if (demoPending) tpanel.SetDemo(true, ready);
    }
    // The pairing code gets its own line with a Copy button (it used to be appended to the status text and got clipped).
    public void ShowPairCode() { if (tpanel != null && host.Bridge != null) tpanel.SetPairCode(host.Bridge.PairCode); }
    public void ShowFiles(string q, System.Collections.Generic.List<Watchdog.FileHit> hits, string source) { if (tpanel != null && !stopping) tpanel.AddFiles(q, hits, source); }
    public void ShowAmbiguous(string title, System.Collections.Generic.List<Watchdog.IndexedFile> files) { if (tpanel != null && !stopping) tpanel.AddAmbiguous(title, files); }
    public void ShowWeb(string q, string ans, string title, string url, bool grounded, int n) { if (tpanel != null && !stopping) tpanel.AddWeb(q, ans, title, url, grounded, n); }
    DateTime lastNote = DateTime.MinValue;
    public void ShowNote(string s) { if (tpanel != null && !stopping && (DateTime.Now - lastNote).TotalSeconds > 60) { lastNote = DateTime.Now; tpanel.AddHint(s); } }

    void FinishTrial()
    {
        if (aborted) return;
        try { tw.Finish(DateTime.Now); } catch (Exception ex) { host.Log("  transcript finish failed: " + ex.Message); }
        host.Log("Meeting Supporter stopped, transcript: " + tw.TxtPath + " (" + tw.Count + " lines)");
        ui.Post(_ =>
        {
            try { tpanel.Close(); } catch {}
            try { if (dir != null) Directory.Delete(dir, true); } catch {}
            // Ready for the next meeting before anything else can block this thread.
            if (Finished != null) Finished();
            host.Notify("Transcript saved to " + tw.TxtPath + " (and .md)");
            // Opening the file can block for minutes (shell/app activation), so never on the UI thread.
            string txt = tw.TxtPath;
            if (host.OpenTranscriptOnStop) Task.Run(() => { try { Process.Start(new ProcessStartInfo(txt) { UseShellExecute = true }); } catch {} });
        }, null);
    }

    public void Start()
    {
        ui = SynchronizationContext.Current;
        started = DateTime.Now;
        dir = Path.Combine(Path.GetDirectoryName(host.WorkDir), "meetings", started.ToString("yyyyMMdd-HHmmss"));
        Directory.CreateDirectory(dir);
        shotPath = Path.Combine(dir, "screen.jpg");
        transcriptPath = Path.Combine(dir, "transcript.txt");
        if (host.Trial) { StartTrial(); return; }
        host.Log("Meeting assist started: " + dir);

        them = new AudioSource("system audio", true) { Log = host.Log };
        me = new AudioSource("mic", false) { Log = host.Log };
        chunkNo = 1; chunkStartSec = 0;
        them.Start(ChunkPath("them", chunkNo));
        me.Start(ChunkPath("me", chunkNo));

        worker = new Thread(() => { foreach (var a in work.GetConsumingEnumerable()) { try { a(); } catch (Exception ex) { host.Log("  meeting worker: " + ex.Message); } } }) { IsBackground = true, Name = "meeting worker" };
        worker.Start();

        panel = new MeetingPanel();
        panel.SuggestNow += () => { assistAfterChunk = true; Rotate(); TakeShot(); panel.SetStatus("Catching up..."); };
        panel.StopRequested += Stop;
        panel.Asked += Ask;
        panel.Show();
        panel.SetAssist("Listening. A summary and a suggested reply appear here in about " + (host.MeetingAssistSec + host.MeetingChunkSec) + " seconds.\r\n\r\nType a question below any time; it is answered with the meeting so far and a web search when needed.");

        chunkTimer = MakeTimer(host.MeetingChunkSec, Rotate);
        shotTimer = MakeTimer(host.MeetingShotSec, TakeShot);
        assistTimer = MakeTimer(host.MeetingAssistSec, () => { if (!assistBusy && LineCount() != linesAtLastAssist && LineCount() > 0) RunAssist(); });
        clockTimer = MakeTimer(1, UpdateStatus);
        TakeShot();
    }

    System.Windows.Forms.Timer MakeTimer(int sec, Action a)
    {
        var t = new System.Windows.Forms.Timer { Interval = Math.Max(1, sec) * 1000 };
        t.Tick += (s, e) => a();
        t.Start();
        return t;
    }

    string ChunkPath(string who, int n) { return Path.Combine(dir, who + "-" + n.ToString("0000") + ".f32"); }
    int LineCount() { lock (tGate) return lines.Count; }
    string Elapsed() { var e = DateTime.Now - started; return ((int)e.TotalMinutes).ToString() + ":" + e.Seconds.ToString("00"); }

    void UpdateStatus()
    {
        if (tpanel != null) { tpanel.SetElapsed(Elapsed(), stopping); if (DateTime.Now.Second % 5 == 0) ClassifierChanged(); return; }
        if (stopping) return;
        panel.SetStatus("Listening " + Elapsed() + (assistBusy ? "   thinking..." : "") + (work.Count > 1 ? "   transcribing..." : ""));
    }

    void Rotate()
    {
        if (them == null) return;
        int n = chunkNo; double startSec = chunkStartSec;
        chunkNo++;
        chunkStartSec = (DateTime.Now - started).TotalSeconds;
        string nt = stopping ? null : ChunkPath("them", chunkNo), nm = stopping ? null : ChunkPath("me", chunkNo);
        them.Rotate(nt); me.Rotate(nm);
        string pt = ChunkPath("them", n), pm = ChunkPath("me", n);
        work.Add(() => TranscribeChunk(pt, pm, startSec));
    }

    void TranscribeChunk(string themPath, string mePath, double startSec)
    {
        if (aborted) return;
        var segs = new System.Collections.Generic.List<Tuple<double, string>>();
        Transcribe(themPath, "Them", startSec, segs);
        int themCount = segs.Count;
        Transcribe(mePath, "Me", startSec, segs);
        // On speakers the mic also hears the other side; drop "Me" lines that repeat a "Them" line.
        for (int i = segs.Count - 1; i >= themCount; i--)
            for (int j = 0; j < themCount; j++)
                if (Math.Abs(segs[i].Item1 - segs[j].Item1) < 10 && Overlap(segs[i].Item2.Substring(4), segs[j].Item2.Substring(6)) >= 0.6) { segs.RemoveAt(i); break; }
        segs.Sort((a, b) => a.Item1.CompareTo(b.Item1));
        if (host.Trial) { AddSegments(segs); return; }
        var added = new System.Collections.Generic.List<string>();
        foreach (var s in segs)
        {
            var ts = TimeSpan.FromSeconds(s.Item1);
            added.Add("[" + (int)ts.TotalMinutes + ":" + ts.Seconds.ToString("00") + "] " + s.Item2);
        }
        if (added.Count > 0)
        {
            lock (tGate) lines.AddRange(added);
            try { File.AppendAllLines(transcriptPath, added, Encoding.UTF8); } catch {}
            string tail = Tail(12);
            ui.Post(_ => panel.SetLive(tail), null);
        }
        if (assistAfterChunk && !stopping) { assistAfterChunk = false; RunAssist(); }
    }

    static double Overlap(string a, string b)
    {
        var wa = Regex.Split(a.ToLowerInvariant(), @"\W+"); var wb = new System.Collections.Generic.HashSet<string>(Regex.Split(b.ToLowerInvariant(), @"\W+"));
        int n = 0, hit = 0;
        foreach (var w in wa) { if (w.Length == 0) continue; n++; if (wb.Contains(w)) hit++; }
        return n == 0 ? 0 : (double)hit / n;
    }

    string Tail(int n)
    {
        lock (tGate) return string.Join("\r\n", lines.GetRange(Math.Max(0, lines.Count - n), Math.Min(n, lines.Count)));
    }

    static readonly Regex Junk = new Regex(@"^\s*([\[\(].*[\]\)]|thank you\.?|thanks for watching!?|you|시청해\s?주셔서 감사합니다\.?|감사합니다\.?|MBC 뉴스.*|구독과 좋아요.*)\s*$", RegexOptions.IgnoreCase);

    void Transcribe(string path, string who, double startSec, System.Collections.Generic.List<Tuple<double, string>> segs)
    {
        try
        {
            if (!File.Exists(path)) { if (host.Trial) host.Log("  chunk " + Path.GetFileName(path) + ": MISSING (capture produced no file)"); return; }
            // Trial diagnostics: capture (bytes, seconds, level) vs. chunking vs. transcription. No audio content leaves here.
            if (host.Trial)
            {
                long bytes = new FileInfo(path).Length;
                double rms; int loud; ChunkLevel(path, out rms, out loud);
                host.Log("  chunk " + Path.GetFileName(path) + ": " + (bytes / 4.0 / AudioSource.Rate).ToString("0.0") + " s, rms " + rms.ToString("0.0000") + ", loud 100ms-windows " + loud + (loud >= 3 ? " -> transcribe" : " -> silent, skipped"));
            }
            if (!HasSpeech(path)) return;
            if (host.Transcriber == "groq") { TranscribeGroq(path, who, startSec, segs); return; }
            string srt = Path.Combine(dir, Path.GetFileNameWithoutExtension(path) + ".srt");
            // Run from the models folder so no path inside the filter needs a drive colon (ffmpeg would need it escaped).
            string modelDir = Path.GetDirectoryName(host.WhisperModel);
            string rel = Path.GetRelativePath(modelDir, srt).Replace('\\', '/');
            // Model and meeting folder on different drives: the path keeps its "C:", which the filter graph must see escaped and quoted.
            if (Path.IsPathRooted(rel)) rel = "'" + rel.Replace(":", "\\:") + "'";
            string args = "-hide_banner -nostats -loglevel error -f f32le -ar " + AudioSource.Rate + " -ac 1 -i \"" + path + "\" -af \"whisper=model=" + Path.GetFileName(host.WhisperModel) + ":language=" + (host.Trial ? "en" : "auto") + ":queue=" + (host.MeetingChunkSec + 30) + ":format=srt:destination=" + rel + "\" -f null -";
            var sw = Stopwatch.StartNew();
            host.Run(host.FfmpegExe, args, null, null, modelDir);
            if (!File.Exists(srt)) return;
            string text = File.ReadAllText(srt, Encoding.UTF8).Replace("\r\n", "\n");
            int count = 0;
            foreach (Match m in Regex.Matches(text, @"(\d+):(\d+):(\d+)[,.](\d+)\s*-->[^\n]*\n(.*?)(?=\n\s*\n|\n\d+\n\d+:|$)", RegexOptions.Singleline))
            {
                string t = Regex.Replace(m.Groups[5].Value, @"\s+", " ").Trim();
                if (t.Length == 0 || Junk.IsMatch(t)) continue;
                double sec = int.Parse(m.Groups[1].Value) * 3600 + int.Parse(m.Groups[2].Value) * 60 + int.Parse(m.Groups[3].Value) + int.Parse(m.Groups[4].Value) / 1000.0;
                segs.Add(Tuple.Create(startSec + sec, who + ": " + t));
                count++;
            }
            host.Log("  whisper " + who + " " + (int)sw.Elapsed.TotalSeconds + "s, " + count + " segments (" + sw.ElapsedMilliseconds + " ms)");
            try { File.Delete(srt); } catch {}
        }
        catch (Exception ex) { host.Log("  whisper " + who + " failed: " + ex.Message); }
        finally { try { File.Delete(path); } catch {} }
    }

    static readonly System.Net.Http.HttpClient http = new System.Net.Http.HttpClient { Timeout = TimeSpan.FromSeconds(60) };

    // Groq's hosted Whisper (whisper-large-v3-turbo): 16-bit WAV up, segments with start times back.
    void TranscribeGroq(string path, string who, double startSec, System.Collections.Generic.List<Tuple<double, string>> segs)
    {
        var sw = Stopwatch.StartNew();
        byte[] wav = ToWav16(File.ReadAllBytes(path));
        string json = null;
        for (int attempt = 0; attempt < 3 && json == null; attempt++)
        {
            using (var form = new System.Net.Http.MultipartFormDataContent())
            {
                var file = new System.Net.Http.ByteArrayContent(wav);
                file.Headers.ContentType = new System.Net.Http.Headers.MediaTypeHeaderValue("audio/wav");
                form.Add(file, "file", "chunk.wav");
                form.Add(new System.Net.Http.StringContent(host.GroqModel), "model");
                form.Add(new System.Net.Http.StringContent("verbose_json"), "response_format");
                form.Add(new System.Net.Http.StringContent("0"), "temperature");
                var req = new System.Net.Http.HttpRequestMessage(System.Net.Http.HttpMethod.Post, "https://api.groq.com/openai/v1/audio/transcriptions") { Content = form };
                req.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", host.GroqKey);
                var res = http.SendAsync(req).Result;
                string body = res.Content.ReadAsStringAsync().Result;
                if (res.IsSuccessStatusCode) { json = body; break; }
                host.Log("  groq " + who + " HTTP " + (int)res.StatusCode + ": " + (body.Length > 200 ? body.Substring(0, 200) : body));
                if ((int)res.StatusCode != 429 && (int)res.StatusCode < 500) return;
                Thread.Sleep(3000 * (attempt + 1));
            }
        }
        if (json == null) return;
        int count = 0;
        using (var doc = System.Text.Json.JsonDocument.Parse(json))
        {
            System.Text.Json.JsonElement arr;
            if (!doc.RootElement.TryGetProperty("segments", out arr)) return;
            foreach (var seg in arr.EnumerateArray())
            {
                string t = Regex.Replace(seg.GetProperty("text").GetString() ?? "", @"\s+", " ").Trim();
                System.Text.Json.JsonElement ns;
                if (seg.TryGetProperty("no_speech_prob", out ns) && ns.GetDouble() > 0.6) continue;
                if (t.Length == 0 || Junk.IsMatch(t)) continue;
                segs.Add(Tuple.Create(startSec + seg.GetProperty("start").GetDouble(), who + ": " + t));
                count++;
            }
        }
        host.Log("  groq " + who + " " + (int)sw.Elapsed.TotalSeconds + "s, " + count + " segments");
    }

    static byte[] ToWav16(byte[] f32)
    {
        int n = f32.Length / 4;
        var ms = new MemoryStream(44 + n * 2);
        var w = new BinaryWriter(ms);
        w.Write(Encoding.ASCII.GetBytes("RIFF")); w.Write(36 + n * 2); w.Write(Encoding.ASCII.GetBytes("WAVEfmt "));
        w.Write(16); w.Write((short)1); w.Write((short)1); w.Write(AudioSource.Rate); w.Write(AudioSource.Rate * 2); w.Write((short)2); w.Write((short)16);
        w.Write(Encoding.ASCII.GetBytes("data")); w.Write(n * 2);
        for (int i = 0; i < n; i++) { float v = BitConverter.ToSingle(f32, i * 4); w.Write((short)Math.Max(-32768, Math.Min(32767, (int)(v * 32767)))); }
        w.Flush();
        return ms.ToArray();
    }

    static void ChunkLevel(string path, out double rms, out int loud)
    {
        var bytes = File.ReadAllBytes(path);
        int n = bytes.Length / 4, win = AudioSource.Rate / 10; double all = 0; loud = 0;
        for (int i = 0; i + win <= n; i += win)
        {
            double e = 0;
            for (int j = i; j < i + win; j++) { float v = BitConverter.ToSingle(bytes, j * 4); e += v * v; }
            all += e;
            if (Math.Sqrt(e / win) > 0.006) loud++;
        }
        rms = n == 0 ? 0 : Math.Sqrt(all / n);
    }

    // Skips whisper on near-silent chunks: it is slow there and makes things up.
    static bool HasSpeech(string path)
    {
        var bytes = File.ReadAllBytes(path);
        int n = bytes.Length / 4, win = AudioSource.Rate / 10, loud = 0;
        for (int i = 0; i + win <= n; i += win)
        {
            double e = 0;
            for (int j = i; j < i + win; j++) { float v = BitConverter.ToSingle(bytes, j * 4); e += v * v; }
            if (Math.Sqrt(e / win) > 0.006) loud++;
        }
        return loud >= 3;
    }

    void TakeShot()
    {
        if (stopping) return;
        IntPtr fg = GetForegroundWindow();
        Task.Run(() =>
        {
            IntPtr old = SetThreadDpiAwarenessContext((IntPtr)(-4));
            try
            {
                var mi = new MONITORINFO { cbSize = Marshal.SizeOf(typeof(MONITORINFO)) };
                GetMonitorInfo(MonitorFromWindow(fg, 2), ref mi);
                int w = mi.rcMonitor.R - mi.rcMonitor.L, h = mi.rcMonitor.B - mi.rcMonitor.T;
                if (w <= 0 || h <= 0) return;
                using (var bmp = new Bitmap(w, h))
                {
                    using (var g = Graphics.FromImage(bmp)) g.CopyFromScreen(mi.rcMonitor.L, mi.rcMonitor.T, 0, 0, new Size(w, h));
                    double scale = Math.Min(1.0, 1600.0 / w);
                    using (var small = new Bitmap(bmp, new Size((int)(w * scale), (int)(h * scale))))
                    {
                        string tmp = shotPath + ".tmp";
                        var enc = Array.Find(System.Drawing.Imaging.ImageCodecInfo.GetImageEncoders(), c => c.MimeType == "image/jpeg");
                        var ps = new System.Drawing.Imaging.EncoderParameters(1);
                        ps.Param[0] = new System.Drawing.Imaging.EncoderParameter(System.Drawing.Imaging.Encoder.Quality, 80L);
                        small.Save(tmp, enc, ps);
                        File.Move(tmp, shotPath, true);
                    }
                }
            }
            catch (Exception ex) { host.Log("  screenshot failed: " + ex.Message); }
            finally { if (old != IntPtr.Zero) SetThreadDpiAwarenessContext(old); }
        });
    }

    string TranscriptForPrompt(int maxChars)
    {
        string all;
        lock (tGate) all = string.Join("\n", lines);
        if (all.Length <= maxChars) return all;
        string cut = all.Substring(all.Length - maxChars);
        int nl = cut.IndexOf('\n');
        return "(earlier part trimmed; summary of it so far: " + lastSummary + ")\n" + (nl >= 0 ? cut.Substring(nl + 1) : cut);
    }

    string ShotNote() { return File.Exists(shotPath) ? "A screenshot of the user's screen taken in the last minute is at " + shotPath + " (read it if it helps).\n\n" : ""; }

    void RunAssist()
    {
        if (assistBusy || stopping) return;
        assistBusy = true;
        linesAtLastAssist = LineCount();
        string prompt = ShotNote() + "Transcript so far (meeting started " + started.ToString("HH:mm") + "):\n" + Watchdog.ClassicMeeting.Untrusted(TranscriptForPrompt(14000)) +
            "\n\nReply in exactly this form, plain text:\nNOW\nOne or two lines on what is being discussed right now.\nSAY\nOne or two things the user could say next, written ready to say aloud. If the last question was for the user, answer it here, checking facts with a web search if needed.\nSO FAR\nUp to four short numbered lines: key points, decisions and action items so far.";
        Task.Run(() =>
        {
            string answer = null, error = null;
            var sw = Stopwatch.StartNew();
            try { answer = host.RunMeetingClaude(prompt, dir); } catch (Exception ex) { error = ex.Message; }
            host.Log("  meeting assist " + (error == null ? "ok" : "failed: " + error) + " in " + (int)sw.Elapsed.TotalSeconds + "s");
            ui.Post(_ =>
            {
                assistBusy = false;
                if (stopping || answer == null) return;
                answer = ClcxHelper.Plain(answer);
                host.Log("  assist -> " + answer.Length + " chars");   // F6: no meeting content in the log
                var m = Regex.Match(answer, @"SAY\s*\r?\n(.*?)(\r?\nSO FAR|$)", RegexOptions.Singleline);
                lastReply = m.Success ? m.Groups[1].Value.Trim() : "";
                var s = Regex.Match(answer, @"SO FAR\s*\r?\n(.*)$", RegexOptions.Singleline);
                if (s.Success) lastSummary = s.Groups[1].Value.Trim().Replace("\r\n", " ");
                panel.SetAssist(answer, lastReply);
                UpdateStatus();
            }, null);
        });
    }

    void Ask(string q)
    {
        panel.SetAnswer("Looking into it...");
        TakeShot();
        string prompt = ShotNote() + "Transcript so far:\n" + Watchdog.ClassicMeeting.Untrusted(TranscriptForPrompt(10000)) + "\n\nThe user typed this question during the meeting. Answer it directly in at most five short lines, ready to use. Search the web if it needs facts.\n\nQuestion: " + q;
        Task.Run(() =>
        {
            string answer;
            try { answer = ClcxHelper.Plain(host.RunMeetingClaude(prompt, dir)); } catch (Exception ex) { answer = "That failed: " + ex.Message; }
            host.Log("  question -> " + (answer ?? "").Length + " chars");   // F6: no meeting content in the log
            ui.Post(_ => { if (!aborted) panel.SetAnswer(answer); }, null);
        });
    }

    public void Stop()
    {
        if (stopping) return;
        stopping = true;
        foreach (var t in new[] { chunkTimer, shotTimer, assistTimer, clockTimer }) if (t != null) t.Stop();
        if (tpanel != null) tpanel.SetElapsed(Elapsed(), true);
        else panel.SetStatus("Stopping: finishing the transcript and writing notes...");
        Rotate();
        if (them != null) { them.Stop(); me.Stop(); }
        work.Add(host.Trial ? (Action)FinishTrial : WriteNotes);
        work.CompleteAdding();
    }

    // Ends without notes (helper exit).
    public void Abort()
    {
        aborted = true; stopping = true;
        try { if (them != null) { them.Stop(); me.Stop(); } work.CompleteAdding(); } catch {}
        try { if (panel != null) panel.Close(); } catch {}
        try { if (tpanel != null) { tpanel.Close(); tw.Finish(DateTime.Now); } } catch {}
        // The helper is exiting mid-meeting: the temporary audio chunks and screenshots are deleted in both modes (F6).
        // Trial keeps its transcript (written elsewhere); classic mode writes no notes on abort.
        try { if (dir != null) Directory.Delete(dir, true); } catch {}
    }

    void WriteNotes()
    {
        if (aborted) return;
        Directory.CreateDirectory(host.MeetingNotesDir);
        string file = Path.Combine(host.MeetingNotesDir, "Meeting " + started.ToString("yyyy-MM-dd HHmm") + ".txt");
        string transcript;
        lock (tGate) transcript = string.Join(Environment.NewLine, lines);
        string notes = "";
        if (lines.Count > 0)
        {
            string prompt = "Full transcript of a meeting that started " + started.ToString("yyyy-MM-dd HH:mm") + ":\n" + Watchdog.ClassicMeeting.Untrusted(TranscriptForPrompt(60000)) +
                "\n\nWrite meeting notes in plain text with these sections, each a capitalized title on its own line followed by numbered lines: SUMMARY, DECISIONS, ACTION ITEMS (say who if known), OPEN QUESTIONS. Skip a section that would be empty. Do not search the web.";
            try { notes = ClcxHelper.Plain(host.RunMeetingClaude(prompt, dir)); } catch (Exception ex) { notes = "(Notes could not be written: " + ex.Message + ")"; }
        }
        else notes = "Nothing was transcribed. Check that the meeting audio plays through your default output device.";
        string body = "Meeting " + started.ToString("yyyy-MM-dd HH:mm") + " to " + DateTime.Now.ToString("HH:mm") + Environment.NewLine + Environment.NewLine +
                      notes + Environment.NewLine + Environment.NewLine + "TRANSCRIPT" + Environment.NewLine + transcript + Environment.NewLine;
        File.WriteAllText(file, body, new UTF8Encoding(true));
        host.Log("Meeting assist stopped, notes: " + file);
        ui.Post(_ =>
        {
            try { panel.Close(); } catch {}
            try { Process.Start(new ProcessStartInfo(file) { UseShellExecute = true }); } catch {}
            try { Directory.Delete(dir, true); } catch {}
            host.Notify("Meeting notes saved to " + file);
            if (Finished != null) Finished();
        }, null);
    }
}

// ---------- The small always-on-top popup ----------
public class MeetingPanel : Form
{
    [DllImport("user32.dll")] static extern bool SetWindowDisplayAffinity(IntPtr h, uint affinity);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    public event Action SuggestNow, StopRequested;
    public event Action<string> Asked;
    Label status;
    TextBox assist, ask, live;
    Button copy;
    string reply = "";
    bool closingForReal;

    public MeetingPanel()
    {
        Text = "Meeting assist";
        FormBorderStyle = FormBorderStyle.SizableToolWindow;
        TopMost = true; ShowInTaskbar = false; StartPosition = FormStartPosition.Manual;
        Font = new Font("Malgun Gothic", 9f);
        Size = new Size(380, 430);
        MinimumSize = new Size(260, 220);
        var wa = Screen.PrimaryScreen.WorkingArea;
        Location = new Point(wa.Right - Width - 10, wa.Bottom - Height - 10);

        var grid = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 5, Padding = new Padding(4) };
        grid.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        grid.RowStyles.Add(new RowStyle(SizeType.Percent, 62));
        grid.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        grid.RowStyles.Add(new RowStyle(SizeType.Percent, 38));
        grid.RowStyles.Add(new RowStyle(SizeType.AutoSize));

        status = new Label { AutoSize = true, ForeColor = Color.DimGray, Text = "Starting...", Margin = new Padding(2) };
        assist = new TextBox { Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Vertical, Dock = DockStyle.Fill, BackColor = SystemColors.Window };
        ask = new TextBox { Dock = DockStyle.Fill, PlaceholderText = "Ask or search, then Enter" };
        live = new TextBox { Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Vertical, Dock = DockStyle.Fill, ForeColor = Color.DimGray, Font = new Font("Malgun Gothic", 8f) };

        var buttons = new FlowLayoutPanel { AutoSize = true, Dock = DockStyle.Fill, FlowDirection = FlowDirection.LeftToRight, Margin = new Padding(0) };
        var suggest = new Button { Text = "Suggest now", AutoSize = true };
        copy = new Button { Text = "Copy reply", AutoSize = true, Enabled = false };
        var stop = new Button { Text = "Stop", AutoSize = true };
        suggest.Click += (s, e) => { if (SuggestNow != null) SuggestNow(); };
        copy.Click += (s, e) => { try { Clipboard.SetText(reply); } catch {} };
        stop.Click += (s, e) => { if (StopRequested != null) StopRequested(); };
        buttons.Controls.AddRange(new Control[] { suggest, copy, stop });

        // The window never takes focus on its own; clicking the ask box hands it focus so you can type.
        ask.MouseDown += (s, e) => { SetForegroundWindow(Handle); ask.Focus(); };
        ask.KeyDown += (s, e) =>
        {
            if (e.KeyCode == Keys.Enter && ask.Text.Trim().Length > 0) { e.SuppressKeyPress = true; var q = ask.Text.Trim(); ask.Text = ""; if (Asked != null) Asked(q); }
            if (e.KeyCode == Keys.Escape) { e.SuppressKeyPress = true; ask.Text = ""; }
        };

        grid.Controls.Add(status, 0, 0);
        grid.Controls.Add(assist, 0, 1);
        grid.Controls.Add(ask, 0, 2);
        grid.Controls.Add(live, 0, 3);
        grid.Controls.Add(buttons, 0, 4);
        Controls.Add(grid);

        FormClosing += (s, e) => { if (!closingForReal && e.CloseReason == CloseReason.UserClosing) { e.Cancel = true; if (StopRequested != null) StopRequested(); } };
    }

    protected override bool ShowWithoutActivation { get { return true; } }
    protected override CreateParams CreateParams { get { var cp = base.CreateParams; cp.ExStyle |= 0x08000000; return cp; } } // WS_EX_NOACTIVATE

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        // Hidden from screen sharing and from our own screenshots (Windows 10 2004+).
        try { SetWindowDisplayAffinity(Handle, 0x11); } catch {}
    }

    public new void Close() { closingForReal = true; base.Close(); }
    public void SetStatus(string s) { status.Text = s; }
    public void SetAssist(string text, string newReply = null)
    {
        assist.Text = text.Replace("\r\n", "\n").Replace("\n", "\r\n");
        if (newReply != null) { reply = newReply; copy.Enabled = reply.Length > 0; }
    }
    public void SetAnswer(string text) { assist.Text = "ANSWER\r\n" + text.Replace("\r\n", "\n").Replace("\n", "\r\n"); }
    public void SetLive(string text) { live.Text = text; live.SelectionStart = live.Text.Length; live.ScrollToCaret(); }
}
'@

# Compiling the C# above takes up to a minute, so keep the result as a DLL named
# after the source hash and the PowerShell version; edits to the C# rebuild it.
# The Trial V0.1 classes (src\TrialCore.cs, src\TrialUi.cs) are compiled in too; they stay idle unless trial.json enables them.
$trialSources = @('src\TrialCore.cs', 'src\TrialUi.cs', 'src\GoogleDrive.cs', 'src\GoogleWorkspace.cs') | ForEach-Object { Join-Path $PSScriptRoot $_ }
$refs += @('System.Net.Sockets', 'System.Security.Cryptography', 'System.IO.FileSystem.Watcher', 'System.Threading.ThreadPool') | Where-Object { try { [void][System.Reflection.Assembly]::Load($_); $true } catch { $false } }
$allText = (@($source) + @($trialSources | ForEach-Object { Get-Content $_ -Raw })) -join "`n"
$sha = [System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($allText + $PSVersionTable.PSVersion))
$dll = Join-Path $dataDir ('ClcxHelper-' + [Convert]::ToHexString($sha).Substring(0, 12) + '.dll')
if (-not (Test-Path $dll)) {
    Get-ChildItem $dataDir -Filter 'ClcxHelper-*.dll' | Remove-Item -ErrorAction SilentlyContinue
    $mainCs = Join-Path $workDir 'ClcxHelper.cs'
    Set-Content -LiteralPath $mainCs -Value $source -Encoding utf8
    Add-Type -ReferencedAssemblies $refs -Path (@($mainCs) + $trialSources) -OutputAssembly $dll -OutputType Library
}
Add-Type -Path $dll

[System.Windows.Forms.Application]::EnableVisualStyles()
# Needed so WinForms installs a SynchronizationContext on this thread before the helper uses it.
[System.Windows.Forms.WindowsFormsSynchronizationContext]::AutoInstall = $true
[System.Threading.SynchronizationContext]::SetSynchronizationContext([System.Windows.Forms.WindowsFormsSynchronizationContext]::new())

$h = [ClcxHelper]::new()
$h.ClaudeExe   = (Get-Command claude -ErrorAction SilentlyContinue).Source
if (-not $h.ClaudeExe -and (Test-Path "$env:USERPROFILE\.local\bin\claude.exe")) { $h.ClaudeExe = "$env:USERPROFILE\.local\bin\claude.exe" }   # native installer location, in case PATH lost it
# -CommandType Application: npm installs codex.ps1 next to codex.cmd, and a .ps1 can't be started directly.
$h.CodexExe    = (Get-Command codex -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
$h.CodexModel  = $CodexModel
$h.ClaudeModel = $ClaudeModel
$h.ClaudeEffort = $ClaudeEffort
$h.Instruction = $Instruction
$h.TimeoutSec  = $TimeoutSec
$h.HotkeyVk    = [uint32][char]$HotkeyKey.ToUpper()
$h.WorkDir     = $workDir
$h.LogPath     = Join-Path $dataDir 'clcx.log'
$h.Transcriber = $Transcriber
$h.GroqModel   = $GroqModel
$h.GroqKey     = if ($env:GROQ_API_KEY) { $env:GROQ_API_KEY } else { [Environment]::GetEnvironmentVariable('GROQ_API_KEY', 'User') }
$h.FfmpegExe   = (Get-Command ffmpeg -ErrorAction SilentlyContinue).Source
$h.WhisperModel = $WhisperModel
$h.MeetingKey  = $MeetingKey.ToUpper()
$h.MeetingVk   = [uint32][char]$MeetingKey.ToUpper()
$h.MeetingEffort = $MeetingEffort
$h.MeetingInstruction = $MeetingInstruction
$h.MeetingChunkSec = $MeetingChunkSec
$h.MeetingShotSec = $MeetingShotSec
$h.MeetingAssistSec = $MeetingAssistSec
$h.MeetingNotesDir = $MeetingNotesDir

if ($Trial) {
    # Trial defaults: local transcription, no screenshots, no summaries, cloud search off until ticked per meeting.
    $h.Transcriber = if ($Trial.transcriber) { [string]$Trial.transcriber } else { 'local' }
    if ($Trial.whisperModel) { $h.WhisperModel = [Environment]::ExpandEnvironmentVariables([string]$Trial.whisperModel) }
    if ($Trial.chunkSec) { $h.MeetingChunkSec = [int]$Trial.chunkSec }
    $h.SyntheticFixture = if ($Trial.syntheticFixture) { [string]$Trial.syntheticFixture } else { Join-Path $PSScriptRoot 'tests\fixtures\synthetic-meeting.txt' }
    if ($Trial.syntheticSpeed) { $h.SyntheticSpeed = [double]$Trial.syntheticSpeed }
    $h.SyntheticAutoStart = [bool]$Trial.syntheticAutoStart
    $h.LogPrivateText = [bool]$Trial.logPrivateText
    # Trial transcripts stay out of synced folders (Documents may be redirected to OneDrive). Classic keeps $MeetingNotesDir.
    $h.TrialTranscriptDir = if ($Trial.transcriptDir) { [Environment]::ExpandEnvironmentVariables([string]$Trial.transcriptDir) } else { 'D:\AI\WatchdogPrivate\Transcripts' }
    if ($null -ne $Trial.openTranscriptOnStop) { $h.OpenTranscriptOnStop = [bool]$Trial.openTranscriptOnStop }
    # Same-clause rule for explicit file requests: on by default, "sameClauseRule": false (trial.ps1 -SameClause off) rolls back.
    if ($null -ne $Trial.sameClauseRule) { $h.Policy.SameClauseRule = [bool]$Trial.sameClauseRule }
    # Implicit file references (a file named exactly in the meeting gets a card without a request): off unless "implicitFileRefs": true.
    $h.ImplicitFileRefs = [bool]$Trial.implicitFileRefs
    # The popup is hidden from screen sharing unless "screenCapture": true (trial.ps1 -ScreenCapture on), for recording a demo.
    [Watchdog.TrialPanel]::AllowScreenCapture = [bool]$Trial.screenCapture
    if ($Trial.chromeProfile) {
        $h.ChromeProfile = [Environment]::ExpandEnvironmentVariables([string]$Trial.chromeProfile)
        $h.ChromeExe = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe", "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
    }
    $port = if ($Trial.port) { [int]$Trial.port } else { 47613 }
    $folders = [string[]]@($Trial.indexFolders | Where-Object { $_ })
    $h.StartTrial($folders, (Join-Path $dataDir 'trial\file-index.json'), $port, (Join-Path $PSScriptRoot 'companion'))
    # Google Drive milestone 1: off unless "googleDrive": true. Settings in the gitignored google-oauth.local.json.
    if ($Trial.googleDrive) { $h.StartDrive($(if ($Trial.googleConfig) { [string]$Trial.googleConfig } else { Join-Path $PSScriptRoot 'google-oauth.local.json' }), $dataDir) }
}

if (-not $h.Register()) {
    $h.Notify("Ctrl+Alt+$HotkeyKey is already taken by another app.", 'Error')
    Start-Sleep 5; $h.Dispose(); exit 1
}
$meetingNote = if ($h.RegisterMeeting()) { if ($Trial) { " Ctrl+Alt+$MeetingKey starts Meeting Supporter (trial)." } else { " Ctrl+Alt+$MeetingKey starts meeting assist." } } else { " (Ctrl+Alt+$MeetingKey is taken, so meeting assist is only in the tray menu.)" }
$h.Notify("Ready. Select text and press Ctrl+Alt+$HotkeyKey (start it with cx for Codex).$meetingNote")
try { [System.Windows.Forms.Application]::Run() } finally { $h.Dispose(); $mutex.ReleaseMutex() }
