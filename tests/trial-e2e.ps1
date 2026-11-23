# End-to-end check of the running helper in Trial mode with the synthetic transcriber.
# Needs: trial.ps1 -Enable -Transcriber synthetic -Folder <demo-files>, helper running (trial.ps1 -Restart).
# State-aware (tests\_helper.ps1): starts a meeting only from "idle", reads the popup through UI Automation (the
# popup is hidden from screenshots on purpose), stops it, checks the exported transcript, then runs two quick
# back-to-back start/stop cycles to prove a stop never leaves the helper stuck.
param([int]$PlaySec = 40)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_helper.ps1')
$fails = 0
function Check([bool]$c, [string]$n) { if ($c) { Write-Host "  PASS  $n" -ForegroundColor Green } else { $script:fails++; Write-Host "  FAIL  $n" -ForegroundColor Red } }
$runMark = Get-LogMark
try {
    $s = Assert-HelperReady 'synthetic'
    Check $true "helper running in Trial mode (pid $($s.pid)), transcripts -> $($s.transcriptDir)"
    Check ($s.transcriptDir -notmatch 'OneDrive') 'trial transcripts are not written to a OneDrive folder'
    Reset-Meeting
    $proc = Get-Process -Id $s.pid
    $idle = [Math]::Round($proc.WorkingSet64 / 1MB)

    $m = Start-Meeting
    Check $true 'Ctrl+Alt+M from idle -> meeting running and the trial popup found'
    $cpu0 = $proc.TotalProcessorTime.TotalSeconds
    Start-Sleep -Seconds $PlaySec
    $proc.Refresh()
    $cpuPct = [Math]::Round(100 * ($proc.TotalProcessorTime.TotalSeconds - $cpu0) / $PlaySec / [Environment]::ProcessorCount, 2)
    $ui = ($m.Panel.FindAll('Descendants', [Windows.Automation.Condition]::TrueCondition) | ForEach-Object { $_.Current.Name } | Where-Object { $_ }) -join ' | '
    Check ($ui -match 'Q3 Budget Report\.csv') 'popup shows a file card for the Q3 budget report'
    Check ($ui -match 'Client kickoff presentation\.html') 'popup shows a file card for the presentation from Friday'
    Check ($ui -match 'rules fallback|on-device') 'file cards say which classifier produced them'
    Check ($ui -notmatch '(?i)summary|suggested reply|SAY') 'no summaries or suggested replies in the popup'
    $l = Read-LogSince $m.LogMark
    Check ($l -match 'LOCAL_FILE_SEARCH -> allow') 'a spoken file request was allowed by the policy'
    Check ($l -match 'duplicate_query') 'the repeated request ("again") was suppressed'
    Check ($l -match 'WEB_SEARCH -> deny WEB_SEARCH \(cloud_disabled\)') 'web request held back because cloud search is off'
    Check ($l -notmatch 'claude took') 'no Claude call during the trial meeting'

    $sw = [Diagnostics.Stopwatch]::StartNew()
    Stop-Meeting 30
    Check ($sw.Elapsed.TotalSeconds -lt 10) ("stop returns the helper to idle quickly ({0:N1} s)" -f $sw.Elapsed.TotalSeconds)
    $mt = [regex]::Match((Read-LogSince $m.LogMark), 'Meeting Supporter stopped, transcript: (.+?\.txt) \((\d+) lines\)')
    $tx = if ($mt.Success) { $mt.Groups[1].Value } else { $null }
    Check ($tx -and (Test-Path $tx)) 'stop exports the transcript TXT'
    if ($tx) {
        $body = Get-Content $tx -Raw
        Check ([int]$mt.Groups[2].Value -ge 14) "transcript has the fixture lines ($($mt.Groups[2].Value))"
        Check ((Test-Path ([IO.Path]::ChangeExtension($tx, '.md')))) 'Markdown export written'
        Check ($body -match 'Them: Could you pull up the Q3 budget report\?') 'speaker labels and text preserved'
        Check ($tx -like "$($s.transcriptDir)*") 'transcript is in the configured private Trial folder'
    }

    # Back-to-back cycles: the old harness failed here when a stop blocked the helper.
    foreach ($i in 1..2) {
        $m2 = Start-Meeting 20
        Start-Sleep 2
        Stop-Meeting 30
        Check ((Get-HelperState).meeting -eq 'idle') "back-to-back cycle ${i}: start -> running -> stop -> idle"
    }
    "idle: $idle MB; during synthetic meeting: $cpuPct% CPU (all cores)"
}
catch { $fails++; Write-Host "  FAIL  $($_.Exception.Message)" -ForegroundColor Red }
finally {
    try { Reset-Meeting } catch { Write-Warning $_ }
    Remove-TestTranscripts (Read-LogSince $runMark)
}
if ($fails) { exit 1 }
