# LIVE HUMAN-VOICE validation (about 6 minutes, needs you at the laptop).
#   Part 1, teleprompter: read the script aloud from the teleprompter page, with one planned pause, one off-script
#           remark and one skipped paragraph. Measures speech-to-scroll lag and checks how each paragraph was followed.
#   Part 2, meeting: with a Trial meeting running on local Whisper and Gemini Nano, say four sentences into the
#           microphone. Measures speech-to-file-card latency and CPU/RAM with everything running.
# Every step is state-checked (tests\_helper.ps1); a failed precondition stops the run with a "HARNESS:" message
# and leaves no meeting running. Measurements are recorded only after on-device readiness is confirmed.
# Run from D:\supporter:  pwsh -NoProfile -File tests\live-voice.ps1   [-Part teleprompter|meeting|both]
# Results: tests\.work\voice\ (gitignored). The meeting transcript of this session is deleted afterwards.
param([ValidateSet('teleprompter', 'meeting', 'both')][string]$Part = 'both')
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_helper.ps1')
$root = Split-Path $PSScriptRoot -Parent
$work = Join-Path $PSScriptRoot '.work\voice'; New-Item -ItemType Directory -Force $work | Out-Null
function Say([string]$t, [string]$c = 'Cyan') { Write-Host $t -ForegroundColor $c }
$runMark = Get-LogMark
$s = Assert-HelperReady
Reset-Meeting

if ($Part -in 'teleprompter', 'both') {
    Say "`nPART 1: TELEPROMPTER" Yellow
    Say 'A Chrome window opens with the teleprompter and starts listening. Read the big text aloud at a normal pace:'
    Say '  1. Read paragraph 1 ("Good morning everyone...").'
    Say '  2. Stay SILENT for about 5 seconds (watch: the highlight must not move).'
    Say '  3. Read paragraph 2 ("Revenue for the third quarter...").'
    Say '  4. Say something off-script: "Sorry, my camera froze for a second."'
    Say '  5. SKIP paragraph 3 ("Operating costs were flat...") completely, and read paragraphs 4, 5 and 6 to the end.'
    Read-Host 'Press Enter when you are ready'
    Push-Location (Join-Path $root 'companion')
    node test\voice-teleprompter.mjs 47613 D:\AI\chrome-companion "$work\teleprompter.json" 240
    $tpExit = $LASTEXITCODE
    Pop-Location
    if ($tpExit -ne 0) { Say "Teleprompter part failed (exit $tpExit); see above." Red }
}

if ($Part -in 'meeting', 'both') {
    Say "`nPART 2: MEETING (local Whisper + Gemini Nano + file cards)" Yellow
    $s = Assert-HelperReady 'local'
    Remove-Item "$work\companion.*", "$work\resources.csv" -ErrorAction SilentlyContinue
    $job = $null; $sampler = $null
    try {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ((Get-HelperState).companionConnected -and $sw.Elapsed.TotalSeconds -lt 60) { Start-Sleep 1 }
        $m = Start-Meeting
        $code = Get-PairCode $m
        Stop-Meeting
        Say 'Starting the companion and Gemini Nano (up to about 30 s)...'
        $job = Start-Job -ScriptBlock { param($dir, $c, $w) Set-Location $dir; node test\acoustic-companion.mjs 47613 $c D:\AI\chrome-companion $w --no-teleprompter 2>&1 } -ArgumentList (Join-Path $root 'companion'), $code, $work
        $sw.Restart()
        while (-not (Test-Path "$work\companion.ready") -and -not (Test-Path "$work\companion.failed") -and $job.State -eq 'Running' -and $sw.Elapsed.TotalSeconds -lt 260) { Start-Sleep 1 }
        if (-not (Test-Path "$work\companion.ready")) {
            Receive-Job $job -ErrorAction SilentlyContinue | Out-Host
            if (Test-Path "$work\companion.failed") { Get-Content "$work\companion.failed" | Out-Host }
            throw 'HARNESS: companion did not reach on-device readiness; nothing was measured.'
        }
        $null = Wait-OnDeviceReady 30
        $sampler = Start-Job -ArgumentList (Get-HelperState).pid, "$work\resources.csv" -ScriptBlock {
            param($hp, $out)
            $prev = @{}; 'sec,helperCpuPct,helperMB,ffmpegCpuPct,ffmpegMB,chromeCpuPct,chromeMB,systemCpuPct,availMB' | Set-Content $out; $t0 = Get-Date; $cores = [Environment]::ProcessorCount
            while ($true) {
                $ids = (Get-CimInstance Win32_Process -Filter "Name='chrome.exe'" | Where-Object { $_.CommandLine -match 'chrome-companion' }).ProcessId
                $g = @{ h = @(Get-Process -Id $hp -ErrorAction SilentlyContinue); f = @(Get-Process ffmpeg -ErrorAction SilentlyContinue); c = @(foreach ($i in $ids) { Get-Process -Id $i -ErrorAction SilentlyContinue }) }
                $now = Get-Date; $row = @([math]::Round(($now - $t0).TotalSeconds, 1))
                foreach ($k in 'h', 'f', 'c') { $cpu = 0; $mb = 0; foreach ($p in $g[$k]) { $key = "$k$($p.Id)"; $tp = $p.TotalProcessorTime.TotalSeconds; if ($prev[$key]) { $cpu += ($tp - $prev[$key].cpu) / [math]::Max(0.1, ($now - $prev[$key].t).TotalSeconds) }; $prev[$key] = @{ cpu = $tp; t = $now }; $mb += $p.WorkingSet64 / 1MB }; $row += [math]::Round(100 * $cpu / $cores, 1); $row += [math]::Round($mb) }
                $row += (Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime; $row += [math]::Round((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1KB)
                ($row -join ',') | Add-Content $out; Start-Sleep -Milliseconds 700
            }
        }
        $m = Start-Meeting
        Start-Sleep 2
        $sentences = @('Good morning, thanks for joining.', 'Could you pull up the Q3 budget report?', 'Let''s talk about the hiring plan for a moment.', 'Where did I save the presentation from Friday?')
        $prompts = @()
        foreach ($t in $sentences) {
            Say "`nSay now, into the microphone:  $t" Green
            $prompts += [pscustomobject]@{ sentence = $t; promptedAt = (Get-Date).ToString('HH:mm:ss.fff') }
            Start-Sleep 22
        }
        Say "`nThanks, you can stop talking. Finishing the last chunk..."
        Start-Sleep 20
        Stop-Meeting
        '' | Set-Content "$work\companion.done"
        Wait-Job $job -Timeout 60 | Out-Null
        $new = Read-LogSince $m.LogMark
        $tx = [regex]::Match($new, 'stopped, transcript: (.+?\.txt)').Groups[1].Value
        $lines = if ($tx -and (Test-Path $tx)) { Get-Content $tx | Where-Object { $_ -match '^\[' } } else { @() }
        $cards = [regex]::Matches($new, 'file search \d+ ms, (\d+) hits, (?:top \S+, )?card at (\d\d:\d\d:\d\d\.\d{3})') | ForEach-Object { $_.Groups[2].Value }
        $out = [ordered]@{ kind = 'LIVE HUMAN VOICE, real microphone'; prompts = $prompts; transcript = $lines; cardsAt = $cards
            diagnostics = ($new -split "`n" | Where-Object { $_ -match '  chunk |whisper|companion event|file search|rules_fallback|bridge' }); resources = (Import-Csv "$work\resources.csv") }
        $out | ConvertTo-Json -Depth 5 | Set-Content "$work\meeting.json"
        Say "`nTranscript of this session:"; $lines | Out-Host
        Say 'Chunks, transcription and decisions:'; $out.diagnostics | Out-Host
    }
    finally {
        if (-not (Test-Path "$work\companion.done")) { '' | Set-Content "$work\companion.done" }
        try { Reset-Meeting } catch { Write-Warning $_ }
        if ($job) { Wait-Job $job -Timeout 30 | Out-Null; Remove-Job $job -Force }
        if ($sampler) { Stop-Job $sampler; Remove-Job $sampler -Force }
        Remove-TestTranscripts (Read-LogSince $runMark)
    }
}
Say "`nDone. Results: $work (teleprompter.json, meeting.json). Tell Claude in the thread that you've finished." Yellow
