# ACOUSTIC combined run: everything at once on the real hardware.
#   Windows TTS of the synthetic meeting plays through the speakers (audible, about 1 minute) ->
#   helper captures system audio (+ mic) -> local whisper.cpp (base.en, 15 s chunks) -> Gemini Nano in the companion
#   -> policy -> file index -> card; at the same time the teleprompter listens on the real mic (Chrome on-device ASR).
# Measures speech-to-file-card latency and CPU/RAM of helper + FFmpeg + the companion's Chrome processes.
# Needs: trial.ps1 -Enable -Transcriber local -ChromeProfile D:\AI\chrome-companion; helper running; Nano and the
# Chrome speech model already installed in that profile. Not a human-voice test: see TRIAL_V0.1_REPORT.md.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$work = Join-Path $PSScriptRoot '.work\acoustic'; New-Item -ItemType Directory -Force $work | Out-Null
Remove-Item "$work\companion.*" -ErrorAction SilentlyContinue
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -Name K -Namespace AcM -MemberDefinition '[DllImport("user32.dll")] public static extern void keybd_event(byte v, byte s, uint f, UIntPtr e);'
function Send-CtrlAltM { foreach ($k in 0x11, 0x12, 0x4D) { [AcM.K]::keybd_event($k, 0, 0, [UIntPtr]::Zero) }; foreach ($k in 0x4D, 0x12, 0x11) { [AcM.K]::keybd_event($k, 0, 2, [UIntPtr]::Zero) } }
$log = Join-Path $env:LOCALAPPDATA 'clcx\clcx.log'
function Read-NewLog($from) { $fs = [IO.File]::Open($log, 'Open', 'Read', 'ReadWrite'); $fs.Seek($from, 'Begin') | Out-Null; $t = [IO.StreamReader]::new($fs).ReadToEnd(); $fs.Dispose(); $t }
$mark = (Get-Item $log).Length

# 1. Speech: the fixture's lines as TTS, with exact audio segments from the WAV itself.
$lines = Get-Content (Join-Path $root 'tests\fixtures\synthetic-meeting.txt') | Where-Object { $_ -match '^\[\d+:\d\d\]' } | ForEach-Object { $_ -replace '^\[\d+:\d\d\]\s*(Me|Them):\s*', '' }
Set-Content "$work\meeting-lines.txt" $lines
powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'make-tts.ps1') -In "$work\meeting-lines.txt" -Out "$work\meeting" -GapMs 1200 | Out-Host
$segs = node (Join-Path $root 'companion\test\wav-segments.mjs') "$work\meeting.wav" $lines.Count | ConvertFrom-Json
if ($segs.Count -ne $lines.Count) { Write-Warning "$($segs.Count) segments for $($lines.Count) lines" }

# 2. Pairing code from the popup, then companion + teleprompter in the dedicated profile.
Send-CtrlAltM; Start-Sleep 3
$panel = [Windows.Automation.AutomationElement]::RootElement.FindFirst('Children', [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, 'Meeting Supporter (trial)'))
$code = [regex]::Match((($panel.FindAll('Descendants', [Windows.Automation.Condition]::TrueCondition) | ForEach-Object { $_.Current.Name }) -join ' '), 'pair code (\d{6})').Groups[1].Value
Send-CtrlAltM; Start-Sleep 4
$job = Start-Job -ScriptBlock { param($dir, $c, $w) Set-Location $dir; node test\acoustic-companion.mjs 47613 $c D:\AI\chrome-companion $w 2>&1 } -ArgumentList (Join-Path $root 'companion'), $code, $work
$sw = [Diagnostics.Stopwatch]::StartNew()
while (-not (Test-Path "$work\companion.ready") -and $sw.Elapsed.TotalSeconds -lt 240) { Start-Sleep 1 }
if (-not (Test-Path "$work\companion.ready")) { Receive-Job $job; throw 'companion did not become ready' }
Get-Content "$work\companion.ready" | Select-Object -Last 2 | Out-Host

# 3. Resource sampler: helper, FFmpeg and the companion profile's Chrome processes, plus system totals.
$helperPid = (Get-CimInstance Win32_Process -Filter "Name='pwsh.exe'" | Where-Object { $_.CommandLine -match 'clcx\.ps1' } | Select-Object -First 1).ProcessId
$samplerFile = "$work\resources.csv"; Remove-Item $samplerFile -ErrorAction SilentlyContinue
$sampler = Start-Job -ArgumentList $helperPid, $samplerFile -ScriptBlock {
    param($hp, $out)
    $prev = @{}; $t0 = Get-Date; 'sec,helperCpuPct,helperMB,ffmpegCpuPct,ffmpegMB,chromeCpuPct,chromeMB,chromeProcs,systemCpuPct,availMB' | Set-Content $out
    $cores = [Environment]::ProcessorCount
    while ($true) {
        $chromeIds = (Get-CimInstance Win32_Process -Filter "Name='chrome.exe'" | Where-Object { $_.CommandLine -match 'chrome-companion' }).ProcessId
        $groups = @{ helper = @(Get-Process -Id $hp -ErrorAction SilentlyContinue); ffmpeg = @(Get-Process ffmpeg -ErrorAction SilentlyContinue); chrome = @(foreach ($i in $chromeIds) { Get-Process -Id $i -ErrorAction SilentlyContinue }) }
        $now = Get-Date; $row = @([math]::Round(($now - $t0).TotalSeconds, 1))
        foreach ($g in 'helper', 'ffmpeg', 'chrome') {
            $cpu = 0; $mb = 0
            foreach ($p in $groups[$g]) { $key = "$g$($p.Id)"; $tp = $p.TotalProcessorTime.TotalSeconds; if ($prev.ContainsKey($key)) { $cpu += ($tp - $prev[$key].cpu) / [math]::Max(0.1, ($now - $prev[$key].t).TotalSeconds) }; $prev[$key] = @{ cpu = $tp; t = $now }; $mb += $p.WorkingSet64 / 1MB }
            $row += [math]::Round(100 * $cpu / $cores, 1); $row += [math]::Round($mb)
            if ($g -eq 'chrome') { $row += $groups[$g].Count }
        }
        $sys = (Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime
        $avail = (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1KB
        $row += $sys; $row += [math]::Round($avail)
        ($row -join ',') | Add-Content $out
        Start-Sleep -Milliseconds 700
    }
}
Start-Sleep 10   # idle baseline with everything loaded

# 4. The meeting: start, play the speech, let the last chunk finish, stop.
$meetMark = (Get-Item $log).Length
Send-CtrlAltM; Start-Sleep 3
$playStart = [DateTimeOffset]::Now
$p = New-Object Media.SoundPlayer "$work\meeting.wav"; $p.Load(); $playStart = [DateTimeOffset]::Now; $p.PlaySync()
Start-Sleep 25
Send-CtrlAltM; Start-Sleep 8
'' | Set-Content "$work\companion.done"
Wait-Job $job -Timeout 60 | Out-Null; Receive-Job $job | Out-Host; Remove-Job $job -Force
Stop-Job $sampler; Remove-Job $sampler -Force

# 5. Results.
$new = Read-NewLog $meetMark
$cards = [regex]::Matches($new, 'file search \d+ ms, (\d+) hits, card at (\d\d:\d\d:\d\d\.\d{3})') | ForEach-Object { [pscustomobject]@{ hits = [int]$_.Groups[1].Value; at = [datetime]::ParseExact($_.Groups[2].Value, 'HH:mm:ss.fff', $null) } }
$req = @(
    @{ name = 'Q3 budget report'; idx = [array]::IndexOf($lines, ($lines | Where-Object { $_ -like 'Could you pull up the Q3 budget report?' })) },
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
"== helper log (decisions)"; $new -split "`n" | Where-Object { $_ -match 'whisper|companion event|file search|rules_fallback|stopped' } | Out-Host
"== companion"; Get-Content "$work\companion.json" -Raw | ConvertFrom-Json | Format-List | Out-Host
"== resources (per-sample; idle first 10 s)"; $csv = Import-Csv $samplerFile
$csv | Select-Object -First 3 | Format-Table | Out-Host
$num = { param($c) [double]$c }
foreach ($col in 'helperCpuPct', 'helperMB', 'ffmpegCpuPct', 'ffmpegMB', 'chromeCpuPct', 'chromeMB', 'systemCpuPct', 'availMB') {
    $idle = $csv | Where-Object { [double]$_.sec -lt 10 } | ForEach-Object { [double]$_.$col }
    $act = $csv | Where-Object { [double]$_.sec -ge 13 } | ForEach-Object { [double]$_.$col }
    "{0,-14} idle avg {1,8:N1}   active avg {2,8:N1}   active max {3,8:N1}" -f $col, ($idle | Measure-Object -Average).Average, ($act | Measure-Object -Average).Average, ($act | Measure-Object -Maximum).Maximum
}
$res | ConvertTo-Json | Set-Content "$work\card-latency.json"
# Synthetic output: remove the transcript this run wrote.
foreach ($m in [regex]::Matches((Read-NewLog $mark), 'stopped, transcript: (.+?\.txt)')) { Remove-Item $m.Groups[1].Value, ([IO.Path]::ChangeExtension($m.Groups[1].Value, '.md')) -ErrorAction SilentlyContinue }
Get-Process notepad -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -like '*transcript*' } | ForEach-Object { $_.CloseMainWindow() | Out-Null }
