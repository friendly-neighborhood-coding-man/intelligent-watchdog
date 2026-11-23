# Offline A/B of chunking on identical recorded speech: fixed 15 s vs pause-aware (min 1.5 / 3 / 5 s).
# For each fixture (tests\fixtures\chunking\*.txt, Windows TTS; "noisy" = conversation + pink noise with 10 s of
# noise first), the exact helper decision logic (Watchdog.ChunkSimulator / LevelTracker / PauseChunker) plans the
# chunks, then each chunk goes through the same FFmpeg whisper.cpp command the helper runs, one at a time.
# Measures: WER (substitutions, deletions = lost words, insertions = duplicated/invented words), whether each request
# sentence stayed intact inside one Whisper segment, transcript-ready latency per utterance (single worker queue
# simulated with the measured Whisper times), Whisper CPU-seconds per audio-second, peak FFmpeg RAM, queue backlog.
# No audio is played. Run: pwsh -NoProfile -Command "& .\tests\chunk-sim.ps1"  (optionally -Fixtures/-Configs)
param(
    [string[]]$Fixtures = @('conversation', 'short-utterances', 'mid-sentence-pauses', 'noisy', 'continuous'),
    [string[]]$Configs = @('fixed15', 'pause1.5', 'pause3', 'pause5'),
    [string]$Model = 'D:\AI\models\whisper\ggml-base.en.bin', [int]$PauseMs = 700, [int]$MaxSec = 15
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_core.ps1')
$root = Split-Path $PSScriptRoot -Parent
$work = Join-Path $PSScriptRoot '.work\chunking'; New-Item -ItemType Directory -Force $work | Out-Null
$ff = (Get-Command ffmpeg).Source
$modelDir = Split-Path $Model

function Get-Words([string]$s) { @(($s.ToLower() -replace "[^a-z0-9' ]", ' ' -replace "'", '') -split '\s+' | Where-Object { $_ }) }
function Get-Alignment($ref, $hyp) {
    $n = $ref.Count; $m = $hyp.Count; $d = New-Object 'int[,]' ($n + 1), ($m + 1)
    for ($i = 0; $i -le $n; $i++) { $d[$i, 0] = $i }; for ($j = 0; $j -le $m; $j++) { $d[0, $j] = $j }
    for ($i = 1; $i -le $n; $i++) { for ($j = 1; $j -le $m; $j++) { $c = if ($ref[$i - 1] -eq $hyp[$j - 1]) { 0 } else { 1 }; $d[$i, $j] = [Math]::Min([Math]::Min($d[($i - 1), $j] + 1, $d[$i, ($j - 1)] + 1), $d[($i - 1), ($j - 1)] + $c) } }
    $i = $n; $j = $m; $sub = 0; $del = 0; $ins = 0
    while ($i -gt 0 -or $j -gt 0) {
        if ($i -gt 0 -and $j -gt 0 -and $d[$i, $j] -eq $d[($i - 1), ($j - 1)] + $(if ($ref[$i - 1] -eq $hyp[$j - 1]) { 0 } else { 1 })) { if ($ref[$i - 1] -ne $hyp[$j - 1]) { $sub++ }; $i--; $j-- }
        elseif ($i -gt 0 -and $d[$i, $j] -eq $d[($i - 1), $j] + 1) { $del++; $i-- }
        else { $ins++; $j-- }
    }
    [pscustomobject]@{ wer = [math]::Round(($sub + $del + $ins) / [math]::Max(1, $n), 3); sub = $sub; del = $del; ins = $ins; refWords = $n }
}

# 1. Audio for each fixture (cached).
$audio = @{}
foreach ($f in $Fixtures) {
    $src = if ($f -eq 'noisy') { 'conversation' } else { $f }
    $lines = @(Get-Content (Join-Path $root "tests\fixtures\chunking\$src.txt") | Where-Object { $_.Trim() -and -not $_.StartsWith('#') })
    $expect = @((Get-Content (Join-Path $root "tests\fixtures\chunking\$src.txt") | Where-Object { $_ -match '^# expect:' }) -replace '^# expect:\s*', '' -split '\s*\|\s*' | Where-Object { $_ })
    $requests = @((Get-Content (Join-Path $root "tests\fixtures\chunking\$src.txt") | Where-Object { $_ -match '^# request:' }) -replace '^# request:\s*', '' -replace '\s*=>.*$', '')
    $base = Join-Path $work $src
    if (-not (Test-Path "$base.wav")) {
        Set-Content "$base.lines.txt" $lines
        $gap = if ($src -eq 'continuous') { 0 } else { 900 }
        powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'make-tts.ps1') -In "$base.lines.txt" -Out $base -GapMs $gap | Out-Null
    }
    $wav = "$base.wav"; $lead = 0
    if ($f -eq 'noisy') {
        $wav = Join-Path $work 'noisy.wav'; $lead = 10
        if (-not (Test-Path $wav)) { & $ff -hide_banner -loglevel error -y -i "$base.wav" -f lavfi -i 'anoisesrc=color=pink:amplitude=0.03:sample_rate=22050' -filter_complex '[0:a]adelay=10000,apad=pad_dur=2[s];[s][1:a]amix=inputs=2:duration=first:normalize=0' $wav }
    }
    $raw = Join-Path $work "$f.f32"
    & $ff -hide_banner -loglevel error -y -i $wav -f f32le -ar 16000 -ac 1 $raw
    $bytes = [IO.File]::ReadAllBytes($raw); $smp = New-Object float[] ($bytes.Length / 4); [Buffer]::BlockCopy($bytes, 0, $smp, 0, $bytes.Length)
    $segs = node (Join-Path $root 'companion\test\wav-segments.mjs') "$base.wav" $lines.Count | ConvertFrom-Json
    $utt = for ($k = 0; $k -lt $lines.Count; $k++) { [pscustomobject]@{ text = ($lines[$k] -replace '\{pause \d+\}', '' -replace '\s+', ' '); endSec = $segs[$k][1] / 1000 + $lead } }
    $audio[$f] = [pscustomobject]@{ samples = $smp; utt = $utt; expect = $expect; requests = $requests; seconds = $smp.Length / 16000 }
}

# 2. Plan, transcribe, score.
$rows = @()
foreach ($f in $Fixtures) {
    $a = $audio[$f]
    $refWords = Get-Words (($a.utt | ForEach-Object { $_.text }) -join ' ')
    foreach ($cfg in $Configs) {
        $mode = if ($cfg -like 'pause*') { 'pause' } else { 'fixed' }
        $min = if ($mode -eq 'pause') { [double]($cfg -replace 'pause', '') } else { $MaxSec }
        $plan = [Watchdog.ChunkSimulator]::Plan($a.samples, $mode, $min, $MaxSec, $PauseMs, 300)
        $hypSegs = @(); $cpu = 0; $peak = 0; $free = 0.0; $ready = @(); $maxQueue = 0; $finishTimes = @()
        foreach ($c in $plan) {
            $len = $c.End - $c.Start
            $chunk = Join-Path $work 'chunk.f32'
            $fs = [IO.File]::Create($chunk); $buf = New-Object byte[] ($len * 4); [Buffer]::BlockCopy($a.samples, $c.Start * 4, $buf, 0, $buf.Length); $fs.Write($buf, 0, $buf.Length); $fs.Dispose()
            # Same skip rule as the helper's HasSpeech(): at least three 100 ms windows above 0.006 RMS.
            $loud = [Watchdog.ChunkSimulator]::LoudWindows($a.samples, $c.Start, $c.End)
            $wallMs = 0
            if ($loud -ge 3) {
                $srt = Join-Path $work 'chunk.srt'; Remove-Item $srt -ErrorAction SilentlyContinue
                $rel = [IO.Path]::GetRelativePath($modelDir, $srt).Replace('\', '/'); if ([IO.Path]::IsPathRooted($rel)) { $rel = "'" + $rel.Replace(':', '\:') + "'" }
                $args = "-hide_banner -nostats -loglevel error -f f32le -ar 16000 -ac 1 -i `"$chunk`" -af `"whisper=model=$(Split-Path $Model -Leaf):language=en:queue=$($MaxSec + 30):format=srt:destination=$rel`" -f null -"
                $psi = [Diagnostics.ProcessStartInfo]::new($ff, $args); $psi.WorkingDirectory = $modelDir; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
                $sw = [Diagnostics.Stopwatch]::StartNew(); $p = [Diagnostics.Process]::Start($psi)
                while (-not $p.HasExited) { try { $p.Refresh(); $peak = [Math]::Max($peak, $p.PeakWorkingSet64 / 1MB) } catch {}; Start-Sleep -Milliseconds 50 }
                $wallMs = $sw.ElapsedMilliseconds; $cpu += $p.TotalProcessorTime.TotalSeconds
                if (Test-Path $srt) {
                    $txt = (Get-Content $srt -Raw) -replace "`r", ''
                    foreach ($m in [regex]::Matches($txt, '(\d+):(\d+):(\d+)[,.](\d+)\s*-->[^\n]*\n(.*?)(?=\n\s*\n|\n\d+\n\d+:|$)', 'Singleline')) {
                        $t = ($m.Groups[5].Value -replace '\s+', ' ').Trim()
                        if ($t -and $t -notmatch '^\s*([\[\(].*[\]\)]|thank you\.?|you)\s*$') { $hypSegs += [pscustomobject]@{ chunk = $c.Start; text = $t } }
                    }
                }
            }
            # Single worker queue: a chunk starts when it is closed AND the previous transcription finished.
            $closed = $c.EndSec; $startAt = [Math]::Max($closed, $free); $free = $startAt + $wallMs / 1000.0
            $maxQueue = [Math]::Max($maxQueue, @($finishTimes | Where-Object { $_ -gt $closed }).Count)
            $finishTimes += $free
            $c | Add-Member -NotePropertyName readySec -NotePropertyValue $free -Force
            $c | Add-Member -NotePropertyName whisperMs -NotePropertyValue $wallMs -Force
        }
        $hypWords = Get-Words (($hypSegs | ForEach-Object { $_.text }) -join ' ')
        $al = Get-Alignment $refWords $hypWords
        # Latency until each utterance's text exists (Nano and the card come after this).
        $lat = foreach ($u in $a.utt) { $c = $plan | Where-Object { $_.EndSec -ge $u.endSec - 0.05 } | Select-Object -First 1; if ($c) { $c.readySec - $u.endSec } }
        $latS = @($lat | Sort-Object)
        # Requests: does each request phrase appear intact (>= 80% of its words) inside ONE Whisper segment?
        # The helper sends each segment to the classifier as its own event, so a split request may lose its action.
        $reqLines = @($a.requests | ForEach-Object { [pscustomobject]@{ text = $_ } })
        $intact = 0
        foreach ($r in $reqLines) {
            $rw = Get-Words $r.text
            foreach ($s in $hypSegs) { $hw = Get-Words $s.text; $hit = @($rw | Where-Object { $hw -contains $_ }).Count; if ($hit / [math]::Max(1, $rw.Count) -ge 0.8) { $intact++; break } }
        }
        $rows += [pscustomobject]@{
            fixture = $f; config = $cfg; chunks = $plan.Count
            cuts = (($plan | Group-Object Reason | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join ' ')
            WER = $al.wer; sub = $al.sub; del_lost = $al.del; ins_dup = $al.ins; refWords = $al.refWords
            requestsIntact = "$intact/$($reqLines.Count)"
            readyMedianSec = if ($latS.Count) { [math]::Round($latS[[math]::Floor(($latS.Count - 1) / 2)], 1) } else { $null }
            readyMaxSec = if ($latS.Count) { [math]::Round($latS[-1], 1) } else { $null }
            cpuPerAudioSec = [math]::Round($cpu / $a.seconds, 3); whisperRuns = @($plan | Where-Object { $_.whisperMs -gt 0 }).Count
            peakRamMB = [math]::Round($peak); maxQueue = $maxQueue
            segments = @($hypSegs | ForEach-Object { $_.text })
        }
        Write-Host ("{0,-20} {1,-9} chunks {2,2}  WER {3:N3} (lost {4}, dup/extra {5})  requests intact {6}  ready median {7}s max {8}s  cpu/s {9}" -f $f, $cfg, $plan.Count, $al.wer, $al.del, $al.ins, "$intact/$($reqLines.Count)", $rows[-1].readyMedianSec, $rows[-1].readyMaxSec, $rows[-1].cpuPerAudioSec)
    }
}
$out = Join-Path $work ("sim-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.json')
$rows | ConvertTo-Json -Depth 4 | Set-Content $out
$rows | Format-Table -AutoSize | Out-String -Width 250 | Out-Host
Write-Host "Results: $out"
