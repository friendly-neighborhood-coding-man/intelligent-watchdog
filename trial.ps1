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
    [string]$ChromeProfile,  # e.g. D:\AI\chrome-companion; "default" = your normal Chrome
    [string]$TranscriptDir,  # Trial transcripts; default D:\AI\WatchdogPrivate\Transcripts (keep it out of synced folders)
    [ValidateSet('on', 'off')][string]$OpenTranscript,  # open the transcript when a meeting stops (default on)
    [ValidateSet('fixed', 'pause')][string]$ChunkMode,   # experiment: 'fixed' (default) or 'pause'-aware chunking
    [double]$PauseMs, [double]$MinChunkSec, [double]$MinSpeechMs,
    [ValidateSet('global', 'same-query')][string]$Cooldown,  # experiment: file-action cooldown (default global 8 s)
    [ValidateSet('on', 'off')][string]$SameClause   # experiment: cue, document word and query must share one clause (default off)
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
if ($TranscriptDir) { $cfg.transcriptDir = $TranscriptDir }
if ($OpenTranscript) { $cfg.openTranscriptOnStop = ($OpenTranscript -eq 'on') }
if ($ChunkMode) { $cfg.chunkMode = $ChunkMode }
if ($PauseMs) { $cfg.pauseMs = $PauseMs }
if ($MinChunkSec) { $cfg.minChunkSec = $MinChunkSec }
if ($MinSpeechMs) { $cfg.minSpeechMs = $MinSpeechMs }
if ($Cooldown) { $cfg.cooldownMode = $Cooldown }
if ($SameClause) { $cfg.sameClauseRule = ($SameClause -eq 'on') }
if ($ChromeProfile) { if ($ChromeProfile -eq 'default') { $cfg.Remove('chromeProfile') } else { $cfg.chromeProfile = $ChromeProfile } }
if ($Enable -or $Disable -or $Folder -or $Transcriber -or $Model -or $ChunkSec -or $SyntheticSpeed -or $ChromeProfile -or $TranscriptDir -or $OpenTranscript -or $ChunkMode -or $PauseMs -or $MinChunkSec -or $MinSpeechMs -or $Cooldown -or $SameClause) {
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
    SameClauseRule    = if ($cfg.sameClauseRule) { 'on (experiment)' } else { 'off (default)' }
    Cooldown          = if ($cfg.cooldownMode -eq 'same-query') { 'same-query only (experiment)' } else { 'global 8 s (default)' }
    Chunking          = if ($cfg.chunkMode -eq 'pause') { "pause-aware: pause $(if ($cfg.pauseMs) { $cfg.pauseMs } else { 700 }) ms, min chunk $(if ($cfg.minChunkSec) { $cfg.minChunkSec } else { 3 }) s, cap $($cfg.chunkSec) s" } else { "fixed $($cfg.chunkSec) s" }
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
