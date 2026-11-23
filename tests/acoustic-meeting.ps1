# ACOUSTIC combined run: everything at once on the real hardware (not a human voice).
#   Windows TTS of the synthetic meeting plays through the speakers (audible, about 1.5 minutes) ->
#   helper captures system audio (+ mic) -> local whisper.cpp (base.en, 15 s chunks) -> Gemini Nano in the companion
#   -> policy -> file index -> card; optionally the teleprompter listens on the real mic at the same time.
# Measures speech-to-file-card latency and CPU/RAM of helper + FFmpeg + the companion's Chrome processes.
# Every step is state-checked (tests\_helper.ps1). Measurements are recorded ONLY after the companion confirmed
# pairing + on_device_ready AND the helper saw on_device_ready; otherwise the run aborts with the failing stage.
# Needs: trial.ps1 -Enable -Transcriber local -ChromeProfile D:\AI\chrome-companion; helper running (restarted
# after the latest update); Gemini Nano and the Chrome speech model installed in that profile.
param([switch]$NoTeleprompter, [string]$WorkDir, [switch]$ReuseTts)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_helper.ps1')
$root = Split-Path $PSScriptRoot -Parent
$work = if ($WorkDir) { $WorkDir } else { Join-Path $PSScriptRoot '.work\acoustic' }; New-Item -ItemType Directory -Force $work | Out-Null
$ttsDir = Join-Path $PSScriptRoot '.work\acoustic'; New-Item -ItemType Directory -Force $ttsDir | Out-Null
Remove-Item "$work\companion.*", "$work\resources.csv" -ErrorAction SilentlyContinue
$runMark = Get-LogMark
$job = $null; $sampler = $null

try {
    # 0. Preconditions.
    $s = Assert-HelperReady 'local'
    Reset-Meeting
    Write-Host "helper ok: pid $($s.pid), transcriber $($s.transcriber), $($s.indexedFiles) indexed files, transcripts -> $($s.transcriptDir)"

    # 1. Speech: the fixture's lines as TTS; utterance timing from the WAV itself.
    $lines = Get-Content (Join-Path $root 'tests\fixtures\synthetic-meeting.txt') | Where-Object { $_ -match '^\[\d+:\d\d\]' } | ForEach-Object { $_ -replace '^\[\d+:\d\d\]\s*(Me|Them):\s*', '' }
    # Identical input for every benchmark trial: the WAV is generated once and reused with -ReuseTts.
    if (-not ($ReuseTts -and (Test-Path "$ttsDir\meeting.wav"))) {
        Set-Content "$ttsDir\meeting-lines.txt" $lines
        powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'make-tts.ps1') -In "$ttsDir\meeting-lines.txt" -Out "$ttsDir\meeting" -GapMs 1200 | Out-Host
    }
    $wavHash = (Get-FileHash "$ttsDir\meeting.wav").Hash.Substring(0, 12)
    $segs = node (Join-Path $root 'companion\test\wav-segments.mjs') "$ttsDir\meeting.wav" $lines.Count | ConvertFrom-Json
    if ($segs.Count -ne $lines.Count) { throw "HARNESS: $($segs.Count) speech segments for $($lines.Count) lines in the TTS audio" }

    # 2. Pairing code (popup of a short setup meeting), then the companion. A companion from an earlier run must
    #    be gone first, otherwise the helper still counts it as ready and shows no code.
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ((Get-HelperState).companionConnected -and $sw.Elapsed.TotalSeconds -lt 60) { Start-Sleep 1 }
    $m = Start-Meeting
    $code = Get-PairCode $m
    Stop-Meeting
    $job = Start-Job -ScriptBlock { param($dir, $c, $w, $f) Set-Location $dir; node test\acoustic-companion.mjs 47613 $c D:\AI\chrome-companion $w $f 2>&1 } -ArgumentList (Join-Path $root 'companion'), $code, $work, $(if ($NoTeleprompter) { '--no-teleprompter' } else { '' })
    $sw.Restart()
    while (-not (Test-Path "$work\companion.ready") -and -not (Test-Path "$work\companion.failed") -and $job.State -eq 'Running' -and $sw.Elapsed.TotalSeconds -lt 260) { Start-Sleep 1 }
    if (-not (Test-Path "$work\companion.ready")) {
        Receive-Job $job -ErrorAction SilentlyContinue | Out-Host
        if (Test-Path "$work\companion.failed") { Get-Content "$work\companion.failed" | Out-Host }
        Write-Host '--- helper log during startup:'; (Read-LogSince $runMark) -split "`n" | Where-Object { $_ -match 'companion|bridge' } | Out-Host
        throw 'HARNESS: companion did not reach on-device readiness; no measurement recorded.'
    }
    $null = Wait-OnDeviceReady 30
    Get-Content "$work\companion.ready" | Out-Host

    # 3. Resource sampler.
    $helperPid = (Get-HelperState).pid
    $sampler = Start-Job -ArgumentList $helperPid, "$work\resources.csv" -ScriptBlock {
        param($hp, $out)
        $prev = @{}; $t0 = Get-Date; 'sec,helperCpuPct,helperMB,ffmpegCpuPct,ffmpegMB,chromeCpuPct,chromeMB,chromeProcs,systemCpuPct,availMB' | Set-Content $out
        $cores = [Environment]::ProcessorCount
        while ($true) {
            $ids = (Get-CimInstance Win32_Process -Filter "Name='chrome.exe'" | Where-Object { $_.CommandLine -match 'chrome-companion' }).ProcessId
            $g = @{ h = @(Get-Process -Id $hp -ErrorAction SilentlyContinue); f = @(Get-Process ffmpeg -ErrorAction SilentlyContinue); c = @(foreach ($i in $ids) { Get-Process -Id $i -ErrorAction SilentlyContinue }) }
            $now = Get-Date; $row = @([math]::Round(($now - $t0).TotalSeconds, 1))
            foreach ($k in 'h', 'f', 'c') {
                $cpu = 0; $mb = 0
                foreach ($p in $g[$k]) { $key = "$k$($p.Id)"; $tp = $p.TotalProcessorTime.TotalSeconds; if ($prev[$key]) { $cpu += ($tp - $prev[$key].cpu) / [math]::Max(0.1, ($now - $prev[$key].t).TotalSeconds) }; $prev[$key] = @{ cpu = $tp; t = $now }; $mb += $p.WorkingSet64 / 1MB }
                $row += [math]::Round(100 * $cpu / $cores, 1); $row += [math]::Round($mb)
                if ($k -eq 'c') { $row += $g[$k].Count }
            }
            $row += (Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime
            $row += [math]::Round((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1KB)
            ($row -join ',') | Add-Content $out
            Start-Sleep -Milliseconds 700
        }
    }
    Start-Sleep 10   # baseline with everything loaded, no meeting

    # 4. The meeting.
    $m = Start-Meeting
    if ((Get-HelperState).onDeviceReady -ne $true) { throw 'HARNESS: on-device readiness was lost before the meeting started.' }
    Start-Sleep 2
    $p = New-Object Media.SoundPlayer "$ttsDir\meeting.wav"; $p.Load(); $playStart = [DateTimeOffset]::Now; $p.PlaySync()
    Start-Sleep 25
    Stop-Meeting
    '' | Set-Content "$work\companion.done"
    Wait-Job $job -Timeout 60 | Out-Null; Receive-Job $job | Out-Host
    Stop-Job $sampler

    # 5. Results.
    $new = Read-LogSince $m.LogMark
    $cards = [regex]::Matches($new, 'file search \d+ ms, (\d+) hits, (?:top \S+, )?card at (\d\d:\d\d:\d\d\.\d{3})') | ForEach-Object { [pscustomobject]@{ hits = [int]$_.Groups[1].Value; at = [datetime]::ParseExact($_.Groups[2].Value, 'HH:mm:ss.fff', $null) } }
    $req = @(
        @{ name = 'Q3 budget report'; idx = [array]::IndexOf($lines, 'Could you pull up the Q3 budget report?') },
        @{ name = 'presentation from Friday'; idx = [array]::IndexOf($lines, ($lines | Where-Object { $_ -like '*presentation from Friday*' })) }
    )
    $used = @()
    $res = foreach ($r in $req) {
        $spokenEnd = $playStart.LocalDateTime.AddMilliseconds($segs[$r.idx][1])
        $card = $cards | Where-Object { $_.at -gt $spokenEnd -and $used -notcontains $_.at } | Select-Object -First 1
        if ($card) { $used += $card.at }
        [pscustomobject]@{ request = $r.name; spokenEnd = $spokenEnd.ToString('HH:mm:ss.fff'); cardAt = if ($card) { $card.at.ToString('HH:mm:ss.fff') } else { 'none' }; latencySec = if ($card) { [math]::Round(($card.at - $spokenEnd).TotalSeconds, 1) } else { $null } }
    }
    "`n== speech-to-file-card"; $res | Format-Table -AutoSize | Out-Host
    "== helper log (chunks, transcription, decisions)"; $new -split "`n" | Where-Object { $_ -match '  chunk |whisper|companion event|file search|rules_fallback|stopped|bridge' } | Out-Host
    "== companion"; $cj = Get-Content "$work\companion.json" -Raw | ConvertFrom-Json; "latency: $($cj.latency)"; "external hosts: $($cj.externalHosts -join ', ')"; "teleprompter: $($cj.teleprompterHeard)"
    "== resources (idle = first 10 s, all loaded; active = meeting)"; $csv = Import-Csv "$work\resources.csv"
    foreach ($col in 'helperCpuPct', 'helperMB', 'ffmpegCpuPct', 'ffmpegMB', 'chromeCpuPct', 'chromeMB', 'systemCpuPct', 'availMB') {
        $idle = $csv | Where-Object { [double]$_.sec -lt 10 } | ForEach-Object { [double]$_.$col }
        $act = $csv | Where-Object { [double]$_.sec -ge 12 } | ForEach-Object { [double]$_.$col }
        "{0,-14} idle avg {1,8:N1}   active avg {2,8:N1}   active max {3,8:N1}   (samples {4}/{5})" -f $col, ($idle | Measure-Object -Average).Average, ($act | Measure-Object -Average).Average, ($act | Measure-Object -Maximum).Maximum, @($idle).Count, @($act).Count
    }
    $res | ConvertTo-Json | Set-Content "$work\card-latency.json"
    # Machine-readable summary for tests\benchmark.ps1.
    $ready = Get-Content "$work\companion.ready" -Raw | ConvertFrom-Json
    $nanoMs = @([regex]::Matches(($cj.log -join "`n"), ' in (\d+) ms -> ') | ForEach-Object { [int]$_.Groups[1].Value })
    $whisper = @([regex]::Matches($new, 'whisper (Them|Me) \d+s, (\d+) segments \((\d+) ms\)') | ForEach-Object { [pscustomobject]@{ who = $_.Groups[1].Value; segments = [int]$_.Groups[2].Value; ms = [int]$_.Groups[3].Value } })
    $num = { param($col, $from) @($csv | Where-Object { [double]$_.sec -ge $from } | ForEach-Object { [double]$_.$col }) }
    [ordered]@{
        wav = $wavHash; preflight = $ready.diag.preflight; coldStartMs = ($ready.diag.stages | Where-Object stage -eq 'warm-up').ms
        cards = $res; nanoCallsMs = $nanoMs
        nanoSkips = @($cj.log | Where-Object { $_ -match 'local preflight' }).Count
        nanoTimeouts = @($cj.log | Where-Object { $_ -match 'timed out' }).Count
        whisperChunks = $whisper; externalHosts = $cj.externalHosts
        active = [ordered]@{ systemCpuAvg = (& $num 'systemCpuPct' 12 | Measure-Object -Average).Average; availMinMB = (& $num 'availMB' 12 | Measure-Object -Minimum).Minimum; chromeMaxMB = (& $num 'chromeMB' 12 | Measure-Object -Maximum).Maximum; chromeCpuAvg = (& $num 'chromeCpuPct' 12 | Measure-Object -Average).Average }
    } | ConvertTo-Json -Depth 5 | Set-Content "$work\results.json"
}
finally {
    # Leave the machine as we found it, whatever happened above.
    if (-not (Test-Path "$work\companion.done")) { '' | Set-Content "$work\companion.done" }
    try { Reset-Meeting } catch { Write-Warning $_ }
    if ($job) { Wait-Job $job -Timeout 30 | Out-Null; Remove-Job $job -Force }
    if ($sampler) { Stop-Job $sampler; Remove-Job $sampler -Force }
    Remove-TestTranscripts (Read-LogSince $runMark)
}
