# Live check of the real capture path: plays synthetic TTS speech through the speakers while the helper runs a
# Trial meeting with LOCAL whisper.cpp. System audio (loopback) must come back as "Them" lines. Audible for ~1 minute.
# Needs: trial.ps1 -Transcriber local, helper running; tests\whisper-bench.ps1 run once (creates the WAV).
$ErrorActionPreference = 'Stop'
$wav = Join-Path $PSScriptRoot '.work\whisper\speech.wav'
if (-not (Test-Path $wav)) { throw 'Run tests\whisper-bench.ps1 first (it creates the synthetic speech WAV).' }
Add-Type -Name K -Namespace Live -MemberDefinition '[DllImport("user32.dll")] public static extern void keybd_event(byte v, byte s, uint f, UIntPtr e);'
function Send-CtrlAltM { foreach ($k in 0x11, 0x12, 0x4D) { [Live.K]::keybd_event($k, 0, 0, [UIntPtr]::Zero) }; foreach ($k in 0x4D, 0x12, 0x11) { [Live.K]::keybd_event($k, 0, 2, [UIntPtr]::Zero) } }
$log = Join-Path $env:LOCALAPPDATA 'clcx\clcx.log'; $mark = (Get-Item $log).Length
function New-Log { $fs = [IO.File]::Open($log, 'Open', 'Read', 'ReadWrite'); $fs.Seek($mark, 'Begin') | Out-Null; $t = [IO.StreamReader]::new($fs).ReadToEnd(); $fs.Dispose(); $t }
$helper = Get-Process -Name pwsh | Where-Object { (Get-CimInstance Win32_Process -Filter "ProcessId=$($_.Id)").CommandLine -match 'clcx\.ps1' } | Select-Object -First 1

# Sample CPU of the helper plus any ffmpeg it starts, and peak RAM.
$samples = [System.Collections.Concurrent.ConcurrentBag[object]]::new()
$job = Start-ThreadJob -ArgumentList $helper.Id, $samples -ScriptBlock {
    param($hid, $bag)
    $cpu = @{}; $t0 = Get-Date
    while ($true) {
        $ps = @(Get-Process -Id $hid -ErrorAction SilentlyContinue) + @(Get-Process ffmpeg -ErrorAction SilentlyContinue)
        $tot = 0; $ram = 0; foreach ($p in $ps) { $tot += $p.TotalProcessorTime.TotalSeconds; $ram += $p.WorkingSet64 }
        $bag.Add([pscustomobject]@{ t = ((Get-Date) - $t0).TotalSeconds; cpu = $tot; ramMB = $ram / 1MB; ff = @($ps).Count - 1 })
        Start-Sleep -Milliseconds 500
    }
}
Start-Sleep 2
Send-CtrlAltM
Start-Sleep 3
$player = [System.Media.SoundPlayer]::new($wav); $player.PlaySync()
Start-Sleep 20   # let the last chunk rotate and transcribe
Send-CtrlAltM
$sw = [Diagnostics.Stopwatch]::StartNew(); $tx = $null
while ($sw.Elapsed.TotalSeconds -lt 60 -and -not $tx) { Start-Sleep 1; $m = [regex]::Match((New-Log), 'Meeting Supporter stopped, transcript: (.+?\.txt) \((\d+) lines\)'); if ($m.Success) { $tx = $m.Groups[1].Value } }
Stop-Job $job; Remove-Job $job -Force
$s = $samples.ToArray() | Sort-Object t
$dur = $s[-1].t - $s[0].t
"helper+ffmpeg CPU during meeting: {0:N1}% of all cores (avg), peak RAM {1:N0} MB, wall {2:N0}s" -f (100 * ($s[-1].cpu - $s[0].cpu) / $dur / [Environment]::ProcessorCount), ($s | Measure-Object ramMB -Maximum).Maximum, $dur
(New-Log) -split "`n" | Where-Object { $_ -match 'whisper|capture|transcript|rules_fallback|file search' }
if ($tx) { "----- transcript"; Get-Content $tx | Select-Object -First 30 }
if ($tx) { Remove-Item $tx, ([IO.Path]::ChangeExtension($tx, ".md")) -ErrorAction SilentlyContinue; Get-Process notepad -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -like "*transcript*" } | ForEach-Object { $_.CloseMainWindow() | Out-Null } }   # synthetic output
