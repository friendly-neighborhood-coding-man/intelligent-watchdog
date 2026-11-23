# End-to-end check of the running helper in Trial mode with the synthetic transcriber.
# Needs: trial.ps1 -Enable -Transcriber synthetic -Folder <demo-files>, helper running (trial.ps1 -Restart).
# Presses Ctrl+Alt+M, waits for the fixture to play, reads the popup through UI Automation (the popup is
# hidden from screenshots on purpose), presses Ctrl+Alt+M again and checks the exported transcript.
param([int]$PlaySec = 40)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -Name K -Namespace E2E -MemberDefinition '[DllImport("user32.dll")] public static extern void keybd_event(byte v, byte s, uint f, UIntPtr e);'
function Send-CtrlAltM { foreach ($k in 0x11, 0x12, 0x4D) { [E2E.K]::keybd_event($k, 0, 0, [UIntPtr]::Zero) }; foreach ($k in 0x4D, 0x12, 0x11) { [E2E.K]::keybd_event($k, 0, 2, [UIntPtr]::Zero) } }
$log = Join-Path $env:LOCALAPPDATA 'clcx\clcx.log'
$mark = (Get-Item $log).Length
$fails = 0
function Check([bool]$c, [string]$n) { if ($c) { Write-Host "  PASS  $n" -ForegroundColor Green } else { $script:fails++; Write-Host "  FAIL  $n" -ForegroundColor Red } }
function New-Log { $fs = [IO.File]::Open($log, 'Open', 'Read', 'ReadWrite'); $fs.Seek($mark, 'Begin') | Out-Null; $t = [IO.StreamReader]::new($fs).ReadToEnd(); $fs.Dispose(); $t }

$proc = Get-Process -Name pwsh | Where-Object { (Get-CimInstance Win32_Process -Filter "ProcessId=$($_.Id)").CommandLine -match 'clcx\.ps1' } | Select-Object -First 1
Check ($proc -ne $null) 'helper is running'
$idle = [pscustomobject]@{ CpuSec = $proc.TotalProcessorTime.TotalSeconds; RamMB = [Math]::Round($proc.WorkingSet64 / 1MB) }

Send-CtrlAltM
$sw = [Diagnostics.Stopwatch]::StartNew()
$panel = $null
while ($sw.Elapsed.TotalSeconds -lt 15 -and -not $panel) {
    Start-Sleep -Milliseconds 300
    $panel = [Windows.Automation.AutomationElement]::RootElement.FindFirst('Children', [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, 'Meeting Supporter (trial)'))
}
Check ($panel -ne $null) 'Ctrl+Alt+M opens the trial popup'
$cpu0 = $proc.TotalProcessorTime.TotalSeconds
Start-Sleep -Seconds $PlaySec
$proc.Refresh()
$active = [pscustomobject]@{ CpuPct = [Math]::Round(100 * ($proc.TotalProcessorTime.TotalSeconds - $cpu0) / $PlaySec / [Environment]::ProcessorCount, 2); RamMB = [Math]::Round($proc.WorkingSet64 / 1MB) }
$texts = @()
if ($panel) { $texts = $panel.FindAll('Descendants', [Windows.Automation.Condition]::TrueCondition) | ForEach-Object { $_.Current.Name } | Where-Object { $_ } }
$ui = $texts -join ' | '
Check ($ui -match 'Q3 Budget Report\.csv') 'popup shows a file card for the Q3 budget report'
Check ($ui -match 'Client kickoff presentation\.html') 'popup shows a file card for the presentation from Friday'
Check ($ui -match 'rules fallback|on-device') 'file cards say which classifier produced them'
Check ($ui -notmatch '(?i)summary|suggested reply|SAY') 'no summaries or suggested replies in the popup'
$l = New-Log
Check ($l -match 'rules_fallback: LOCAL_FILE_SEARCH -> allow' -or $l -match 'on_device.*LOCAL_FILE_SEARCH.*allow') 'a spoken file request was allowed by the policy'
Check ($l -match 'duplicate_query') 'the repeated request ("again") was suppressed'
Check ($l -match 'WEB_SEARCH -> deny WEB_SEARCH \(cloud_disabled\)') 'web request held back because cloud search is off'
Check ($l -notmatch 'claude took') 'no Claude call during the trial meeting'

Send-CtrlAltM
$sw.Restart(); $tx = $null
while ($sw.Elapsed.TotalSeconds -lt 20 -and -not $tx) { Start-Sleep -Milliseconds 500; $m = [regex]::Match((New-Log), 'Meeting Supporter stopped, transcript: (.+?\.txt) \((\d+) lines\)'); if ($m.Success) { $tx = $m.Groups[1].Value; $n = [int]$m.Groups[2].Value } }
Check ($tx -and (Test-Path $tx)) 'stop exports the transcript TXT'
if ($tx) {
    $body = Get-Content $tx -Raw
    Check ($n -ge 14) "transcript has the fixture lines ($n)"
    Check ((Test-Path ([IO.Path]::ChangeExtension($tx, '.md')))) 'Markdown export written'
    Check ($body -match 'Them: Could you pull up the Q3 budget report\?') 'speaker labels and text preserved'
    Remove-Item $tx, ([IO.Path]::ChangeExtension($tx, '.md')) -ErrorAction SilentlyContinue   # synthetic output, not a real meeting
    Get-Process | Where-Object { $_.MainWindowTitle -like '*transcript*' -and $_.ProcessName -match 'notepad' } | ForEach-Object { $_.CloseMainWindow() | Out-Null }
}
"idle: $($idle.RamMB) MB; during synthetic meeting: $($active.CpuPct)% CPU (all cores), $($active.RamMB) MB"
if ($fails) { exit 1 }
