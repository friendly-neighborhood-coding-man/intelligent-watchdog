# Turns the Meeting Supporter Trial V0.1 on or off and shows what it needs.
#   pwsh -File trial.ps1 -Status
#   pwsh -File trial.ps1 -Enable [-Folder D:\Work\Docs,D:\Work\Decks] [-Transcriber local|synthetic|groq] [-Model <path to ggml .bin>]
#   pwsh -File trial.ps1 -Disable          (rollback: the original clcx meeting assist comes back)
# Settings live in %LOCALAPPDATA%\clcx\trial.json, never in the repository. Restart the helper afterwards
# (tray icon > Exit, then Start-ScheduledTask 'clcx helper').
param(
    [switch]$Enable, [switch]$Disable, [switch]$Status,
    [string[]]$Folder, [ValidateSet('local', 'synthetic', 'groq')][string]$Transcriber,
    [string]$Model, [int]$ChunkSec, [double]$SyntheticSpeed, [switch]$Restart,
    [string]$Fixture,
    [ValidateSet('on', 'off')][string]$ScreenCapture,  # popup visible to screen capture, for recording a demo (default off: hidden from screen sharing)        # synthetic transcriber script, e.g. demo\demo-meeting.txt ('default' = tests\fixtures\synthetic-meeting.txt)
    [string]$ChromeProfile,  # e.g. D:\AI\chrome-companion; "default" = your normal Chrome
    [string]$TranscriptDir,  # Trial transcripts; default D:\AI\WatchdogPrivate\Transcripts (keep it out of synced folders)
    [ValidateSet('on', 'off')][string]$OpenTranscript,  # open the transcript when a meeting stops (default on)
    [ValidateSet('on', 'off')][string]$SameClause,     # explicit file requests: cue, document word and query in one clause (default on; off = rollback)
    [ValidateSet('on', 'off')][string]$ImplicitFiles,  # card when a meeting line names an indexed file exactly, without a request (default off)
    [ValidateSet('on', 'off')][string]$GoogleDrive,    # read-only metadata of Drive files you pick (default off; needs google-oauth.local.json)
    [string]$GoogleConfig    # path of the Google config to use ('default' = google-oauth.local.json); demo\mock-google.ps1 points it at the MOCK server
)
$ErrorActionPreference = 'Stop'
$dataDir = Join-Path $env:LOCALAPPDATA 'clcx'
$cfgPath = Join-Path $dataDir 'trial.json'
New-Item -ItemType Directory -Force $dataDir | Out-Null
$cfg = if (Test-Path $cfgPath) { Get-Content $cfgPath -Raw | ConvertFrom-Json -AsHashtable } else { @{} }
if (-not $cfg.ContainsKey('transcriber')) { $cfg.transcriber = 'local' }
if (-not $cfg.ContainsKey('whisperModel')) { $cfg.whisperModel = 'D:\AI\models\whisper\ggml-base.en.bin' }
if (-not $cfg.ContainsKey('chunkSec')) { $cfg.chunkSec = 15 }
if (-not $cfg.ContainsKey('port')) { $cfg.port = 47613 }
if (-not $cfg.ContainsKey('indexFolders')) { $cfg.indexFolders = @() }
if (-not $cfg.ContainsKey('logPrivateText')) { $cfg.logPrivateText = $false }
if (-not $cfg.ContainsKey('transcriptDir')) { $cfg.transcriptDir = 'D:\AI\WatchdogPrivate\Transcripts' }

if ($Enable) { $cfg.enabled = $true }
if ($Disable) { $cfg.enabled = $false }
if ($Folder) { $cfg.indexFolders = @($Folder | ForEach-Object { (Resolve-Path $_).Path }) }
if ($Transcriber) { $cfg.transcriber = $Transcriber }
if ($Model) { $cfg.whisperModel = $Model }
if ($ChunkSec) { $cfg.chunkSec = $ChunkSec }
if ($SyntheticSpeed) { $cfg.syntheticSpeed = $SyntheticSpeed }
if ($ScreenCapture) { $cfg.screenCapture = ($ScreenCapture -eq 'on') }
if ($Fixture) { if ($Fixture -eq 'default') { $cfg.Remove('syntheticFixture') } else { $cfg.syntheticFixture = (Resolve-Path $Fixture).Path } }
if ($TranscriptDir) { $cfg.transcriptDir = $TranscriptDir }
if ($OpenTranscript) { $cfg.openTranscriptOnStop = ($OpenTranscript -eq 'on') }
if ($SameClause) { $cfg.sameClauseRule = ($SameClause -eq 'on') }
if ($ImplicitFiles) { $cfg.implicitFileRefs = ($ImplicitFiles -eq 'on') }
if ($GoogleDrive) { $cfg.googleDrive = ($GoogleDrive -eq 'on') }
if ($GoogleConfig) { if ($GoogleConfig -eq 'default') { $cfg.Remove('googleConfig') } else { $cfg.googleConfig = (Resolve-Path $GoogleConfig).Path } }
if ($ChromeProfile) { if ($ChromeProfile -eq 'default') { $cfg.Remove('chromeProfile') } else { $cfg.chromeProfile = $ChromeProfile } }
if ($Enable -or $Disable -or $Folder -or $Transcriber -or $Model -or $ChunkSec -or $SyntheticSpeed -or $Fixture -or $ScreenCapture -or $ChromeProfile -or $TranscriptDir -or $OpenTranscript -or $SameClause -or $ImplicitFiles -or $GoogleDrive -or $GoogleConfig) {
    $cfg | ConvertTo-Json -Depth 4 | Set-Content $cfgPath -Encoding utf8
    Write-Host "Saved $cfgPath"
}

$model = [Environment]::ExpandEnvironmentVariables($cfg.whisperModel)
$ff = (Get-Command ffmpeg -ErrorAction SilentlyContinue).Source
$hasFilter = $ff -and ((& $ff -hide_banner -filters 2>$null) -match '\bwhisper\b')
$companion = Join-Path $PSScriptRoot 'companion'
[pscustomobject]@{
    TrialEnabled      = [bool]$cfg.enabled
    Transcriber       = $cfg.transcriber
    SameClauseRule    = if ($cfg.sameClauseRule -eq $false) { 'off (rollback)' } else { 'on (default)' }
    ImplicitFileRefs  = if ($cfg.implicitFileRefs) { 'on' } else { 'off (default)' }
    ScreenCapture     = if ($cfg.screenCapture) { 'on: popup VISIBLE to screen sharing and recording' } else { 'off (default): popup hidden from screen sharing' }
    GoogleDrive       = if ($cfg.googleDrive) { 'on' + $(if (Test-Path $(if ($cfg.googleConfig) { $cfg.googleConfig } else { "$PSScriptRoot\google-oauth.local.json" })) { ' (google-oauth.local.json ok, gitignored)' } else { ' but google-oauth.local.json is MISSING' }) + $(if (Test-Path "$dataDir\google-token.bin") { ', connected' } else { ', not connected' }) } else { 'off (default)' }
    FfmpegWhisper     = if ($hasFilter) { "ok ($ff)" } else { 'MISSING: install an ffmpeg build with the whisper filter' }
    WhisperModel      = if (Test-Path $model) { "ok ($model)" } else { "MISSING: $model" }
    IndexFolders      = if ($cfg.indexFolders.Count) { $cfg.indexFolders -join '; ' } else { '(none: pick folders with -Folder)' }
    CompanionBuilt    = if (Test-Path "$companion\dist\companion.js") { 'ok' } else { 'no: cd companion; npm ci; npm run build' }
    FirebaseConfig    = if (Test-Path "$companion\firebase-config.local.json") { 'ok (gitignored)' } else { 'MISSING: companion\firebase-config.local.json' }
    CompanionUrl      = "http://localhost:$($cfg.port)/"
    TranscriptDir     = $cfg.transcriptDir + $(if ($cfg.transcriptDir -match 'OneDrive|Dropbox|Google Drive|iCloud') { '  WARNING: synced folder' } else { '' })
    ChromeProfile     = if ($cfg.chromeProfile) { $cfg.chromeProfile + " (drive free: " + [math]::Round((Get-PSDrive ($cfg.chromeProfile.Substring(0,1))).Free / 1GB) + " GB; Gemini Nano needs 20)" } else { "your default Chrome (C: free: " + [math]::Round((Get-PSDrive C).Free / 1GB) + " GB; Gemini Nano needs 20)" }
} | Format-List

if ($Restart) {
    Get-CimInstance Win32_Process -Filter "Name='pwsh.exe'" | Where-Object { $_.CommandLine -match 'clcx\.ps1' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    # Wait until the old instance is really gone: its single-instance mutex released and the task no longer running.
    # Starting earlier made the new copy see the mutex and exit at once (no helper, no error).
    for ($i = 0; $i -lt 30; $i++) {
        $held = $true; try { [Threading.Mutex]::OpenExisting('Global\clcx-helper').Dispose() } catch { $held = $false }
        if (-not $held -and (Get-ScheduledTask 'clcx helper').State -ne 'Running') { break }
        if ((Get-ScheduledTask 'clcx helper').State -eq 'Running') { Stop-ScheduledTask 'clcx helper' }
        Start-Sleep 1
    }
    $log = Join-Path $dataDir 'clcx.log'; $n = (Get-Item $log).Length; $ok = $false
    foreach ($attempt in 1, 2) {
        Start-ScheduledTask 'clcx helper'
        for ($i = 0; $i -lt 240 -and -not $ok; $i++) {
            Start-Sleep 1
            $fs = [IO.File]::Open($log, 'Open', 'Read', 'ReadWrite'); $fs.Seek($n, 'Begin') | Out-Null; $ok = [IO.StreamReader]::new($fs).ReadToEnd() -match 'Ready\.'; $fs.Dispose()
            # No helper process 15 s after the start means this copy exited (for example it lost the mutex race): retry once.
            if (-not $ok -and $i -ge 15 -and -not (Get-CimInstance Win32_Process -Filter "Name='pwsh.exe'" | Where-Object { $_.CommandLine -match 'clcx\.ps1' })) { break }
        }
        if ($ok) { break }
    }
    Write-Host $(if ($ok) { 'Helper restarted.' } else { 'Helper did not report Ready within 240 s (a changed helper recompiles first, which can take a few minutes); check the log.' })
}
