# Benchmarks the existing local transcription path (ffmpeg's whisper filter + a GGML model) on synthetic speech.
# The speech is generated with Windows text-to-speech from tests\fixtures\synthetic-meeting.txt: no real meetings.
# Run: pwsh -NoProfile -File tests\whisper-bench.ps1 [-Model D:\AI\models\whisper\ggml-base.en.bin] [-ChunkSec 15]
param([string]$Model = 'D:\AI\models\whisper\ggml-base.en.bin', [int[]]$ChunkSec = @(15, 30), [int]$Threads = 0)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$work = Join-Path $PSScriptRoot '.work\whisper'
New-Item -ItemType Directory -Force $work | Out-Null
$ff = (Get-Command ffmpeg).Source
if (-not (Test-Path $Model)) { throw "Model not found: $Model" }

# 1. Synthetic speech (Windows PowerShell 5.1 has System.Speech).
$lines = Get-Content (Join-Path $root 'tests\fixtures\synthetic-meeting.txt') | Where-Object { $_ -match '^\[\d+:\d\d\]' } | ForEach-Object { ($_ -replace '^\[\d+:\d\d\]\s*(Me|Them):\s*', '') }
$text = $lines -join ' '
$wav = Join-Path $work 'speech.wav'
if (-not (Test-Path $wav)) {
    $txtFile = Join-Path $work 'speech.txt'; Set-Content $txtFile $text
    powershell.exe -NoProfile -Command "Add-Type -AssemblyName System.Speech; `$s = New-Object System.Speech.Synthesis.SpeechSynthesizer; `$v = `$s.GetInstalledVoices() | ? { `$_.VoiceInfo.Culture.Name -like 'en-*' } | select -First 1; if (`$v) { `$s.SelectVoice(`$v.VoiceInfo.Name) }; `$s.Rate = 0; `$s.SetOutputToWaveFile('$wav'); `$s.Speak([IO.File]::ReadAllText('$txtFile')); `$s.Dispose()"
}
$raw = Join-Path $work 'speech.f32'
& $ff -hide_banner -loglevel error -y -i $wav -f f32le -ar 16000 -ac 1 $raw
$totalSec = (Get-Item $raw).Length / 4 / 16000
Write-Host ("synthetic speech: {0:N1} s, {1} words" -f $totalSec, ($text -split '\s+').Count)

function Get-Wer([string]$ref, [string]$hyp) {
    $r = ($ref.ToLower() -replace "[^a-z0-9' ]", ' ' -split '\s+') | Where-Object { $_ }
    $h = ($hyp.ToLower() -replace "[^a-z0-9' ]", ' ' -split '\s+') | Where-Object { $_ }
    $d = New-Object 'int[,]' ($r.Count + 1), ($h.Count + 1)
    for ($i = 0; $i -le $r.Count; $i++) { $d[$i, 0] = $i }
    for ($j = 0; $j -le $h.Count; $j++) { $d[0, $j] = $j }
    for ($i = 1; $i -le $r.Count; $i++) { for ($j = 1; $j -le $h.Count; $j++) {
        $c = if ($r[$i - 1] -eq $h[$j - 1]) { 0 } else { 1 }
        $d[$i, $j] = [Math]::Min([Math]::Min($d[($i - 1), $j] + 1, $d[$i, ($j - 1)] + 1), $d[($i - 1), ($j - 1)] + $c) } }
    return $d[$r.Count, $h.Count] / [double]$r.Count
}

# 2. Same command line the helper uses (clcx.ps1 MeetingAssist.Transcribe), chunk by chunk.
$modelDir = Split-Path $Model; $results = @()
foreach ($cs in $ChunkSec) {
    $bytes = [IO.File]::ReadAllBytes($raw); $per = $cs * 16000 * 4; $hyp = @(); $times = @(); $peakMb = 0; $cpu = 0
    for ($off = 0; $off -lt $bytes.Length; $off += $per) {
        $n = [Math]::Min($per, $bytes.Length - $off)
        $chunk = Join-Path $work "chunk.f32"; $fs = [IO.File]::Create($chunk); $fs.Write($bytes, $off, $n); $fs.Dispose()
        $srt = Join-Path $work 'chunk.srt'; Remove-Item $srt -ErrorAction SilentlyContinue
        $rel = [IO.Path]::GetRelativePath($modelDir, $srt).Replace('\', '/')
        $args = "-hide_banner -nostats -loglevel error -f f32le -ar 16000 -ac 1 -i `"$chunk`" -af `"whisper=model=$(Split-Path $Model -Leaf):language=en:queue=$($cs + 30):format=srt:destination=$rel`" -f null -"
        $psi = [Diagnostics.ProcessStartInfo]::new($ff, $args); $psi.WorkingDirectory = $modelDir; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
        $sw = [Diagnostics.Stopwatch]::StartNew(); $p = [Diagnostics.Process]::Start($psi)
        while (-not $p.HasExited) { try { $p.Refresh(); $peakMb = [Math]::Max($peakMb, $p.PeakWorkingSet64 / 1MB) } catch {}; Start-Sleep -Milliseconds 100 }
        $times += $sw.Elapsed.TotalSeconds; $cpu += $p.TotalProcessorTime.TotalSeconds
        if (Test-Path $srt) { $hyp += ((Get-Content $srt) | Where-Object { $_ -and $_ -notmatch '^\d+$' -and $_ -notmatch '-->' }) -join ' ' }
    }
    $wer = Get-Wer $text ($hyp -join ' ')
    $results += [pscustomobject]@{
        Model = (Split-Path $Model -Leaf); ChunkSec = $cs; Chunks = $times.Count
        AvgSecPerChunk = [Math]::Round(($times | Measure-Object -Average).Average, 2)
        RealTimeFactor = [Math]::Round(($times | Measure-Object -Sum).Sum / $totalSec, 3)
        CpuSecPerAudioSec = [Math]::Round($cpu / $totalSec, 2)
        PeakRamMB = [Math]::Round($peakMb)
        WER = [Math]::Round($wer, 3)
    }
}
$results | Format-Table -AutoSize | Out-String -Width 200
"cores: $([Environment]::ProcessorCount); note: the helper transcribes Them and Me as two chunks per interval"
