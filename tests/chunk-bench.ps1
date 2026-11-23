# LIVE acoustic A/B of chunking configurations (pause-aware chunking experiment).
# For every configuration (fixed15 = V0.2 baseline, pause1.5, pause3, pause5) the helper is restarted with that
# setting, the companion pairs once and must reach on_device_ready, then each fixture's TTS speech is played through
# the speakers during its own Trial meeting (system-audio capture -> local Whisper -> Gemini Nano -> policy -> card).
# Rounds rotate the configuration order. Before each configuration a 15 s baseline records CPU, free RAM, top processes.
# Per request: speech-to-file-card latency and whether the right file was offered (index id -> name), plus false
# actions (cards nobody asked for), missed actions, Whisper ms per chunk, queue waits, Nano calls/skips/timeouts,
# Them-line WER against the fixture text, and CPU/RAM samples.
# Audible: about 1.5 minutes of speech per fixture per configuration. Results: tests\.work\chunkbench\<stamp>\.
# Run: pwsh -NoProfile -Command "& .\tests\chunk-bench.ps1 -Rounds 2"
param(
    [int]$Rounds = 2,
    [string[]]$Configs = @('fixed15', 'pause1.5', 'pause3', 'pause5'),
    [string[]]$Fixtures = @('conversation', 'mid-sentence-pauses', 'noisy', 'short-utterances', 'continuous'),
    [switch]$MeetingLoad   # Phase 4: run companion\test\meeting-load.mjs (video call + screen share) throughout
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_helper.ps1')
$root = Split-Path $PSScriptRoot -Parent
$out = Join-Path $PSScriptRoot (".work\chunkbench\" + (Get-Date -Format 'yyyyMMdd-HHmmss')); New-Item -ItemType Directory -Force $out | Out-Null
$simDir = Join-Path $PSScriptRoot '.work\chunking'   # WAVs made by tests\chunk-sim.ps1 (identical audio)
$index = Get-Content (Join-Path $env:LOCALAPPDATA 'clcx\trial\file-index.json') -Raw | ConvertFrom-Json
function Get-FileName($id) { ($index.Files | Where-Object Id -eq $id | Select-Object -First 1).Name }
function Get-Words([string]$s) { @(($s.ToLower() -replace "[^a-z0-9' ]", ' ' -replace "'", '') -split '\s+' | Where-Object { $_ }) }
function Get-Wer($ref, $hyp) {
    $n = $ref.Count; $m = $hyp.Count; $d = New-Object 'int[,]' ($n + 1), ($m + 1)
    for ($i = 0; $i -le $n; $i++) { $d[$i, 0] = $i }; for ($j = 0; $j -le $m; $j++) { $d[0, $j] = $j }
    for ($i = 1; $i -le $n; $i++) { for ($j = 1; $j -le $m; $j++) { $c = if ($ref[$i - 1] -eq $hyp[$j - 1]) { 0 } else { 1 }; $d[$i, $j] = [Math]::Min([Math]::Min($d[($i - 1), $j] + 1, $d[$i, ($j - 1)] + 1), $d[($i - 1), ($j - 1)] + $c) } }
    [math]::Round($d[$n, $m] / [math]::Max(1, $n), 3)
}
function Get-Fixture($f) {
    $src = if ($f -eq 'noisy') { 'conversation' } else { $f }
    $all = Get-Content (Join-Path $root "tests\fixtures\chunking\$src.txt")
    $lines = @($all | Where-Object { $_.Trim() -and -not $_.StartsWith('#') } | ForEach-Object { ($_ -replace '\{pause \d+\}', '' -replace '\s+', ' ').Trim() })
    $reqs = @($all | Where-Object { $_ -match '^# request: (.+?) => (.+)$' } | ForEach-Object { $null = $_ -match '^# request: (.+?) => (.+)$'; [pscustomobject]@{ phrase = $Matches[1].Trim(); file = $Matches[2].Trim() } })
    $wav = if ($f -eq 'noisy') { Join-Path $simDir 'noisy.wav' } else { Join-Path $simDir "$src.wav" }
    if (-not (Test-Path $wav)) { throw "HARNESS: $wav missing; run tests\chunk-sim.ps1 first (it builds the fixture audio)." }
    # Timing comes from the clean speech; "noisy" is the same speech delayed by 10 s under pink noise.
    $segs = node (Join-Path $root 'companion\test\wav-segments.mjs') (Join-Path $simDir "$src.wav") $lines.Count | ConvertFrom-Json
    $lead = if ($f -eq 'noisy') { 10000 } else { 0 }
    # Each request phrase belongs to the utterance that contains it; its spoken end is that utterance's end
    # (continuous speech: the request's position inside the single utterance, by word proportion).
    $r2 = foreach ($r in $reqs) {
        $norm = { param($s) (($s.ToLower() -replace "[^a-z0-9 ]", " ") -replace "\s+", " ").Trim() }
        $k = 0; for ($q = 0; $q -lt $lines.Count; $q++) { if ((& $norm $lines[$q]).Contains((& $norm $r.phrase))) { $k = $q; break } }
        $endMs = $segs[$k][1] + $lead
        if ($lines.Count -eq 1) { $w = Get-Words $lines[0]; $pw = Get-Words $r.phrase; $pos = 0; for ($q = 0; $q -le $w.Count - $pw.Count; $q++) { if (($w[$q..($q + $pw.Count - 1)] -join ' ') -eq ($pw -join ' ')) { $pos = $q + $pw.Count; break } }; $endMs = $lead + $segs[0][0] + ($segs[0][1] - $segs[0][0]) * $pos / $w.Count }
        [pscustomobject]@{ phrase = $r.phrase; file = $r.file; endMs = $endMs }
    }
    [pscustomobject]@{ name = $f; wav = $wav; lines = $lines; requests = $r2; expectFiles = @($reqs | Where-Object file -ne 'SUPPRESSED' | ForEach-Object file | Sort-Object -Unique) }
}
function Get-Baseline {
    $cpu = @(); 1..15 | ForEach-Object { $cpu += (Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime; Start-Sleep -Milliseconds 700 }
    $os = Get-CimInstance Win32_OperatingSystem
    [ordered]@{ systemCpuAvg = [math]::Round(($cpu | Measure-Object -Average).Average, 1); freeMB = [math]::Round($os.FreePhysicalMemory / 1KB)
        top = @(Get-Process | Group-Object ProcessName | ForEach-Object { "{0} {1} MB" -f $_.Name, [math]::Round(($_.Group | Measure-Object WorkingSet64 -Sum).Sum / 1MB) } | Sort-Object { [int](($_ -split ' ')[-2]) } -Descending | Select-Object -First 8) }
}

$fx = @{}; foreach ($f in $Fixtures) { $fx[$f] = Get-Fixture $f }
$results = @()
$cfgOrder = @(); for ($r = 0; $r -lt $Rounds; $r++) { $rot = $r % $Configs.Count; $cfgOrder += ,(@($Configs[$rot..($Configs.Count - 1)]) + @(if ($rot) { $Configs[0..($rot - 1)] })) }
$loadJob = $null
try {
    if ($MeetingLoad) {
        Remove-Item (Join-Path $env:TEMP 'meeting-load.stop') -ErrorAction SilentlyContinue
        $loadJob = Start-Job -ScriptBlock { param($dir) Set-Location $dir; node test\meeting-load.mjs 240 2>&1 } -ArgumentList (Join-Path $root 'companion')
        Start-Sleep 20
        Write-Host ('meeting load: ' + ((Receive-Job $loadJob -Keep | Select-Object -Last 1) -join ''))
    }
    for ($r = 0; $r -lt $Rounds; $r++) {
        foreach ($cfg in $cfgOrder[$r]) {
            Write-Host "`n=== round $($r + 1) / $Rounds, config $cfg ===" -ForegroundColor Yellow
            # Config names: fixed15, pause<min s>[@<pause ms>] (pause default 700 ms), e.g. pause3@1000.
            $mode = if ($cfg -like 'pause*') { 'pause' } else { 'fixed' }
            $min = if ($mode -eq 'pause') { ($cfg -replace 'pause', '') -replace '@.*$', '' } else { '3' }
            $pms = if ($cfg -match '@(\d+)$') { $Matches[1] } else { '700' }
            pwsh -NoProfile -File (Join-Path $root 'trial.ps1') -ChunkMode $mode -MinChunkSec $min -PauseMs $pms -OpenTranscript off -Restart | Select-Object -Last 1 | Out-Host
            $null = Assert-HelperReady 'local'; Reset-Meeting
            $base = Get-Baseline
            # Companion: pairing via a short setup meeting, then on-device readiness or abort.
            $cdir = Join-Path $out ("r{0}-{1}-companion" -f ($r + 1), $cfg); New-Item -ItemType Directory -Force $cdir | Out-Null
            $sw = [Diagnostics.Stopwatch]::StartNew(); while ((Get-HelperState).companionConnected -and $sw.Elapsed.TotalSeconds -lt 60) { Start-Sleep 1 }
            $m = Start-Meeting; $code = Get-PairCode $m; Stop-Meeting
            $job = Start-Job -ScriptBlock { param($dir, $c, $w) Set-Location $dir; node test\acoustic-companion.mjs 47613 $c D:\AI\chrome-companion $w --no-teleprompter 2>&1 } -ArgumentList (Join-Path $root 'companion'), $code, $cdir
            $sw.Restart(); while (-not (Test-Path "$cdir\companion.ready") -and -not (Test-Path "$cdir\companion.failed") -and $job.State -eq 'Running' -and $sw.Elapsed.TotalSeconds -lt 260) { Start-Sleep 1 }
            if (-not (Test-Path "$cdir\companion.ready")) { Receive-Job $job -ErrorAction SilentlyContinue | Out-Host; throw "HARNESS: companion not on-device ready for $cfg" }
            $null = Wait-OnDeviceReady 30
            $cold = ((Get-Content "$cdir\companion.ready" -Raw | ConvertFrom-Json).diag.stages | Where-Object stage -eq 'warm-up').ms
            $fOrder = @($Fixtures[($r % $Fixtures.Count)..($Fixtures.Count - 1)]) + @(if ($r % $Fixtures.Count) { $Fixtures[0..(($r % $Fixtures.Count) - 1)] })
            foreach ($f in $fOrder) {
                $fix = $fx[$f]
                $hp = (Get-HelperState).pid
                $m = Start-Meeting
                $samples = [System.Collections.Generic.List[object]]::new()
                $player = New-Object Media.SoundPlayer $fix.wav; $player.Load()
                $playStart = [DateTimeOffset]::Now; $player.Play()
                $wavSec = (Get-Item $fix.wav).Length / 44100.0
                $until = (Get-Date).AddSeconds($wavSec + 20)
                while ((Get-Date) -lt $until) {
                    $ps = @(Get-Process -Id $hp -ErrorAction SilentlyContinue) + @(Get-Process ffmpeg -ErrorAction SilentlyContinue)
                    $chromeMB = (@(Get-CimInstance Win32_Process -Filter "Name='chrome.exe'" | Where-Object { $_.CommandLine -match 'chrome-companion' }) | ForEach-Object { (Get-Process -Id $_.ProcessId -ErrorAction SilentlyContinue).WorkingSet64 } | Measure-Object -Sum).Sum / 1MB
                    $samples.Add([pscustomobject]@{ helperFfmpegMB = (($ps | Measure-Object WorkingSet64 -Sum).Sum / 1MB); chromeMB = $chromeMB; sysCpu = (Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime; freeMB = (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1KB })
                    Start-Sleep -Milliseconds 800
                }
                Stop-Meeting
                $log = Read-LogSince $m.LogMark
                $mode2 = [regex]::Match($log, 'chunking: (.+)').Groups[1].Value.Trim()
                $cards = @([regex]::Matches($log, 'file search \d+ ms, (\d+) hits, top (\S+), card at (\d\d:\d\d:\d\d\.\d{3})') | ForEach-Object { [pscustomobject]@{ file = (Get-FileName $_.Groups[2].Value); at = [datetime]::ParseExact($_.Groups[3].Value, 'HH:mm:ss.fff', $null); used = $false } })
                $per = foreach ($q in $fix.requests) {
                    $spokenEnd = $playStart.LocalDateTime.AddMilliseconds($q.endMs)
                    if ($q.file -eq 'SUPPRESSED') { [pscustomobject]@{ phrase = $q.phrase; expected = 'no card (duplicate)'; latencySec = $null; outcome = 'checked below' }; continue }
                    $c = $cards | Where-Object { -not $_.used -and $_.file -eq $q.file -and $_.at -gt $spokenEnd.AddSeconds(-1) } | Select-Object -First 1
                    if ($c) { $c.used = $true; [pscustomobject]@{ phrase = $q.phrase; expected = $q.file; latencySec = [math]::Round(($c.at - $spokenEnd).TotalSeconds, 1); outcome = 'hit' } }
                    else { [pscustomobject]@{ phrase = $q.phrase; expected = $q.file; latencySec = $null; outcome = 'MISSED' } }
                }
                $extra = @($cards | Where-Object { -not $_.used })
                $falseCards = @($extra | Where-Object { $fix.expectFiles -notcontains $_.file })
                $dupCards = @($extra | Where-Object { $fix.expectFiles -contains $_.file })
                $tx = [regex]::Match($log, 'stopped, transcript: (.+?\.txt)').Groups[1].Value
                $them = if ($tx -and (Test-Path $tx)) { @(Get-Content $tx | Where-Object { $_ -match '\] Them: ' } | ForEach-Object { $_ -replace '^.*?\] Them: ', '' }) } else { @() }
                $me = if ($tx -and (Test-Path $tx)) { @(Get-Content $tx | Where-Object { $_ -match '\] Me: ' }).Count } else { 0 }
                $cj = Get-Content "$cdir\companion.json" -Raw -ErrorAction SilentlyContinue | ConvertFrom-Json -ErrorAction SilentlyContinue
                $row = [pscustomobject]@{
                    round = $r + 1; config = $cfg; fixture = $f; chunkingLogged = $mode2; coldStartMs = $cold
                    requests = $per; falseCards = @($falseCards | ForEach-Object file); duplicateCards = @($dupCards | ForEach-Object file)
                    rotations = @([regex]::Matches($log, 'rotate chunk \d+: ([\d.]+) s \((\w+)\), queue (\d+)') | ForEach-Object { "$($_.Groups[1].Value)s/$($_.Groups[2].Value)/q$($_.Groups[3].Value)" })
                    queueWaitsSec = @([regex]::Matches($log, 'starts transcription after ([\d.]+) s in queue') | ForEach-Object { [double]$_.Groups[1].Value })
                    whisperMs = @([regex]::Matches($log, 'whisper (Them|Me) \d+s, \d+ segments \((\d+) ms\)') | ForEach-Object { [int]$_.Groups[2].Value })
                    nanoMs = @([regex]::Matches($log, 'companion event \d+ \[on_device, (\d+) ms\]') | ForEach-Object { [int]$_.Groups[1].Value })
                    preflightSkips = @([regex]::Matches($log, 'companion event \d+ \[rules_fallback, 0 ms\]')).Count
                    themWER = Get-Wer (Get-Words ($fix.lines -join ' ')) (Get-Words ($them -join ' ')); themLines = $them.Count; meLines = $me
                    maxHelperFfmpegMB = [math]::Round(($samples | Measure-Object helperFfmpegMB -Maximum).Maximum); maxChromeMB = [math]::Round(($samples | Measure-Object chromeMB -Maximum).Maximum)
                    avgSysCpu = [math]::Round(($samples | Measure-Object sysCpu -Average).Average, 1); minFreeMB = [math]::Round(($samples | Measure-Object freeMB -Minimum).Minimum)
                    baseline = $base
                }
                $results += $row
                $row | ConvertTo-Json -Depth 6 | Set-Content (Join-Path $out ("r{0}-{1}-{2}.json" -f ($r + 1), $cfg, $f))
                Write-Host ("{0,-10} {1,-20} " -f $cfg, $f) -NoNewline
                Write-Host ((($per | ForEach-Object { "$($_.outcome) $($_.latencySec)" }) -join '; ') + "; false $($falseCards.Count), dup $($dupCards.Count); WER $($row.themWER); Nano $($row.nanoMs.Count)/skip $($row.preflightSkips)")
                Remove-TestTranscripts $log
            }
            '' | Set-Content "$cdir\companion.done"; Wait-Job $job -Timeout 60 | Out-Null; Remove-Job $job -Force
        }
    }
}
finally {
    if ($loadJob) { '' | Set-Content (Join-Path $env:TEMP 'meeting-load.stop'); Wait-Job $loadJob -Timeout 60 | Out-Null; Receive-Job $loadJob | Select-Object -Last 3 | Out-Host; Remove-Job $loadJob -Force }
    try { Reset-Meeting } catch { Write-Warning $_ }
    pwsh -NoProfile -File (Join-Path $root 'trial.ps1') -ChunkMode fixed -OpenTranscript on -Restart | Select-Object -Last 1 | Out-Host
    Write-Host 'helper restored to fixed 15 s chunking (the V0.2 baseline)'
}
$results | ConvertTo-Json -Depth 6 | Set-Content (Join-Path $out 'all.json')
Write-Host "Results: $out"
