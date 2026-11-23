# State-aware control of the running helper for the live/acoustic test scripts. Dot-source this file.
# Reads %LOCALAPPDATA%\clcx\trial\state.json (written by the helper every 2 s: meeting idle/running/stopping,
# classifier state, pairing status; never codes, tokens or meeting text). Every step checks its precondition and
# throws a clear "HARNESS:" error instead of toggling Ctrl+Alt+M blindly.
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
if (-not ('WdHarness.K' -as [type])) { Add-Type -Name K -Namespace WdHarness -MemberDefinition '[DllImport("user32.dll")] public static extern void keybd_event(byte v, byte s, uint f, UIntPtr e);' }
$script:HelperLog = Join-Path $env:LOCALAPPDATA 'clcx\clcx.log'
$script:HelperState = Join-Path $env:LOCALAPPDATA 'clcx\trial\state.json'

function Send-MeetingHotkey { foreach ($k in 0x11, 0x12, 0x4D) { [WdHarness.K]::keybd_event($k, 0, 0, [UIntPtr]::Zero) }; foreach ($k in 0x4D, 0x12, 0x11) { [WdHarness.K]::keybd_event($k, 0, 2, [UIntPtr]::Zero) } }
function Get-LogMark { (Get-Item $script:HelperLog).Length }
function Read-LogSince([long]$from) { $fs = [IO.File]::Open($script:HelperLog, 'Open', 'Read', 'ReadWrite'); $fs.Seek($from, 'Begin') | Out-Null; $t = [IO.StreamReader]::new($fs).ReadToEnd(); $fs.Dispose(); $t }

function Get-HelperState {
    if (-not (Test-Path $script:HelperState)) { return $null }
    try { $s = Get-Content $script:HelperState -Raw | ConvertFrom-Json } catch { return $null }
    $s | Add-Member -NotePropertyName ageSec -NotePropertyValue ((Get-Date) - [datetime]$s.updated).TotalSeconds -Force
    $s
}

# Helper process alive, Trial mode on, state fresh. Returns the state.
function Assert-HelperReady([string]$Transcriber) {
    $proc = Get-CimInstance Win32_Process -Filter "Name='pwsh.exe'" | Where-Object { $_.CommandLine -match 'clcx\.ps1' } | Select-Object -First 1
    if (-not $proc) { throw 'HARNESS: the clcx helper is not running. Start it: pwsh -File trial.ps1 -Restart' }
    $s = Get-HelperState
    if (-not $s) { throw "HARNESS: no helper state file at $script:HelperState. Is Trial mode enabled (trial.ps1 -Status) and the helper restarted since the update?" }
    if ($s.pid -ne $proc.ProcessId) { throw "HARNESS: state file belongs to pid $($s.pid), helper is pid $($proc.ProcessId). Restart the helper." }
    if ($s.ageSec -gt 30) { throw "HARNESS: helper state is $([int]$s.ageSec) s old; the helper's UI thread looks blocked (see 'UI thread was unresponsive' in the log)." }
    if (-not $s.trial) { throw 'HARNESS: helper is not in Trial mode.' }
    if ($Transcriber -and $s.transcriber -ne $Transcriber) { throw "HARNESS: helper transcriber is '$($s.transcriber)', this test needs '$Transcriber' (trial.ps1 -Transcriber $Transcriber -Restart)." }
    $s
}

function Wait-MeetingState([string]$Want, [int]$TimeoutSec = 30) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        $s = Get-HelperState
        if ($s -and $s.ageSec -lt 30 -and $s.meeting -eq $Want) { return $s }
        Start-Sleep -Milliseconds 300
    }
    $s = Get-HelperState
    throw "HARNESS: meeting did not reach '$Want' within $TimeoutSec s (now '$($s.meeting)', state age $([int]$s.ageSec) s)."
}

# Leaves the helper with no meeting: waits out a stop in progress, stops a running one.
function Reset-Meeting([int]$TimeoutSec = 60) {
    $s = Get-HelperState
    if (-not $s) { throw 'HARNESS: no helper state.' }
    if ($s.meeting -eq 'stopping') { $null = Wait-MeetingState 'idle' $TimeoutSec; return }
    if ($s.meeting -eq 'running') { Send-MeetingHotkey; $null = Wait-MeetingState 'idle' $TimeoutSec }
}

function Start-Meeting([int]$TimeoutSec = 30) {
    $s = Get-HelperState
    if ($s.meeting -ne 'idle') { throw "HARNESS: cannot start a meeting, helper meeting state is '$($s.meeting)'. Call Reset-Meeting first." }
    $mark = Get-LogMark
    Send-MeetingHotkey
    $s = Wait-MeetingState 'running' $TimeoutSec
    $panel = $null; $sw = [Diagnostics.Stopwatch]::StartNew()
    while (-not $panel -and $sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        $panel = [Windows.Automation.AutomationElement]::RootElement.FindFirst('Children', [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, 'Meeting Supporter (trial)'))
        if (-not $panel) { Start-Sleep -Milliseconds 300 }
    }
    if (-not $panel) { throw "HARNESS: meeting is running but the 'Meeting Supporter (trial)' popup was not found within $TimeoutSec s." }
    [pscustomobject]@{ Panel = $panel; LogMark = $mark; Started = Get-Date }
}

function Stop-Meeting([int]$TimeoutSec = 90) {
    $s = Get-HelperState
    if ($s.meeting -eq 'idle') { return $null }
    if ($s.meeting -eq 'running') { Send-MeetingHotkey }
    # Under heavy load a synthetic hotkey can be lost while the helper's UI thread is stalled. If the helper still
    # reports 'running' (not 'stopping') after 15 s, send it once more: state-checked, so it cannot start a meeting.
    $sw = [Diagnostics.Stopwatch]::StartNew(); $retried = $false
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        $s = Get-HelperState
        if ($s.meeting -eq 'idle') { return $null }
        if (-not $retried -and $sw.Elapsed.TotalSeconds -gt 15 -and $s.meeting -eq 'running') { Write-Warning 'stop hotkey not taken yet; sending it once more'; Send-MeetingHotkey; $retried = $true }
        Start-Sleep -Milliseconds 500
    }
    throw "HARNESS: meeting did not stop within $TimeoutSec s (now '$($s.meeting)')."
}

# The 6-digit code is only on the popup (never in files or HTTP). Requires a running meeting and an unpaired/not-ready companion.
function Get-PairCode($Meeting, [int]$TimeoutSec = 15) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        $txt = ($Meeting.Panel.FindAll('Descendants', [Windows.Automation.Condition]::TrueCondition) | ForEach-Object { $_.Current.Name }) -join ' '
        $m = [regex]::Match($txt, 'pair code (\d{6})')
        if ($m.Success) { return $m.Groups[1].Value }
        Start-Sleep -Milliseconds 300
    }
    $s = Get-HelperState
    throw "HARNESS: no pairing code on the popup within $TimeoutSec s (companion paired=$($s.paired), classifier=$($s.classifier)). The code is shown only while the companion is not on-device ready."
}

function Wait-OnDeviceReady([int]$TimeoutSec = 180) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        $s = Get-HelperState
        if ($s.onDeviceReady -and $s.classifier -eq 'on_device_ready') { return $s }
        Start-Sleep -Milliseconds 500
    }
    $s = Get-HelperState
    throw "HARNESS: helper never saw on_device_ready within $TimeoutSec s (paired=$($s.paired), connected=$($s.companionConnected), classifier=$($s.classifier))."
}

# Deletes transcripts that a test run wrote (synthetic or scripted speech only).
function Remove-TestTranscripts([string]$LogText) {
    foreach ($m in [regex]::Matches($LogText, 'stopped, transcript: (.+?\.txt)')) { Remove-Item $m.Groups[1].Value, ([IO.Path]::ChangeExtension($m.Groups[1].Value, '.md')) -ErrorAction SilentlyContinue }
}
