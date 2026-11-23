# LIVE HUMAN-VOICE validation (about 6 minutes, needs you at the laptop, ideally with headphones off).
#   Part 1, teleprompter: read the script aloud from the teleprompter page, with one planned pause, one off-script
#           remark and one skipped paragraph. Measures speech-to-scroll lag.
#   Part 2, meeting: with a Trial meeting running on local Whisper and Gemini Nano, say four sentences into the
#           microphone. Measures speech-to-file-card latency and CPU/RAM with everything running.
# Run from D:\supporter:  pwsh -NoProfile -File tests\live-voice.ps1   [-Part teleprompter|meeting|both]
# Results go to tests\.work\voice\ (gitignored). The meeting transcript of this session is deleted afterwards.
param([ValidateSet('teleprompter', 'meeting', 'both')][string]$Part = 'both')
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$work = Join-Path $PSScriptRoot '.work\voice'; New-Item -ItemType Directory -Force $work | Out-Null
function Say([string]$t, [string]$c = 'Cyan') { Write-Host $t -ForegroundColor $c }

if ($Part -in 'teleprompter', 'both') {
    Say "`nPART 1: TELEPROMPTER" Yellow
    Say 'A Chrome window opens with the teleprompter and starts listening. Read the big text aloud at a normal pace:'
    Say '  1. Read paragraph 1 ("Good morning everyone...").'
    Say '  2. Stay SILENT for about 5 seconds (watch: the highlight must not move).'
    Say '  3. Read paragraph 2 ("Revenue for the third quarter...").'
    Say '  4. Say something off-script: "Sorry, my camera froze for a second."'
    Say '  5. SKIP paragraph 3 ("Operating costs...") and read paragraphs 4, 5 and 6 to the end.'
    Read-Host 'Press Enter when you are ready'
    Push-Location (Join-Path $root 'companion')
    node test\voice-teleprompter.mjs 47613 D:\AI\chrome-companion "$work\teleprompter.json" 240
    Pop-Location
}

if ($Part -in 'meeting', 'both') {
    Say "`nPART 2: MEETING (local Whisper + Gemini Nano + file cards)" Yellow
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
    Add-Type -Name K -Namespace LV -MemberDefinition '[DllImport("user32.dll")] public static extern void keybd_event(byte v, byte s, uint f, UIntPtr e);'
    function Send-CtrlAltM { foreach ($k in 0x11, 0x12, 0x4D) { [LV.K]::keybd_event($k, 0, 0, [UIntPtr]::Zero) }; foreach ($k in 0x4D, 0x12, 0x11) { [LV.K]::keybd_event($k, 0, 2, [UIntPtr]::Zero) } }
    $log = Join-Path $env:LOCALAPPDATA 'clcx\clcx.log'
    function Read-NewLog($from) { $fs = [IO.File]::Open($log, 'Open', 'Read', 'ReadWrite'); $fs.Seek($from, 'Begin') | Out-Null; $t = [IO.StreamReader]::new($fs).ReadToEnd(); $fs.Dispose(); $t }
    $mark = (Get-Item $log).Length
    Remove-Item "$work\companion.*" -ErrorAction SilentlyContinue
    Send-CtrlAltM; Start-Sleep 3
    $panel = [Windows.Automation.AutomationElement]::RootElement.FindFirst('Children', [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, 'Meeting Supporter (trial)'))
    $code = [regex]::Match((($panel.FindAll('Descendants', [Windows.Automation.Condition]::TrueCondition) | ForEach-Object { $_.Current.Name }) -join ' '), 'pair code (\d{6})').Groups[1].Value
    Send-CtrlAltM; Start-Sleep 4
    Say 'Starting the companion and Gemini Nano (up to 30 s)...'
    $job = Start-Job -ScriptBlock { param($dir, $c, $w) Set-Location $dir; node test\acoustic-companion.mjs 47613 $c D:\AI\chrome-companion $w 2>&1 } -ArgumentList (Join-Path $root 'companion'), $code, $work
    $sw = [Diagnostics.Stopwatch]::StartNew(); while (-not (Test-Path "$work\companion.ready") -and $sw.Elapsed.TotalSeconds -lt 240) { Start-Sleep 1 }
    $helperPid = (Get-CimInstance Win32_Process -Filter "Name='pwsh.exe'" | Where-Object { $_.CommandLine -match 'clcx\.ps1' } | Select-Object -First 1).ProcessId
    $sampler = Start-Job -ArgumentList $helperPid, "$work\resources.csv" -ScriptBlock {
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
    $meet = (Get-Item $log).Length
    Send-CtrlAltM; Start-Sleep 2
    $sentences = @('Good morning, thanks for joining.', 'Could you pull up the Q3 budget report?', 'Let''s talk about the hiring plan for a moment.', 'Where did I save the presentation from Friday?')
    $prompts = @()
    foreach ($s in $sentences) {
        Say "`nSay now, into the microphone:  $s" Green
        $prompts += [pscustomobject]@{ sentence = $s; promptedAt = Get-Date }
        Start-Sleep 22
    }
    Say "`nThanks, you can stop talking. Finishing the last chunk..."
    Start-Sleep 20
    Send-CtrlAltM; Start-Sleep 8
    '' | Set-Content "$work\companion.done"
    Wait-Job $job -Timeout 60 | Out-Null; Remove-Job $job -Force; Stop-Job $sampler; Remove-Job $sampler -Force
    $new = Read-NewLog $meet
    $tx = [regex]::Match((Read-NewLog $mark), 'stopped, transcript: (.+?\.txt)').Groups[1].Value
    $lines = if ($tx -and (Test-Path $tx)) { Get-Content $tx | Where-Object { $_ -match '^\[' } } else { @() }
    $cards = [regex]::Matches($new, 'file search \d+ ms, (\d+) hits, card at (\d\d:\d\d:\d\d\.\d{3})') | ForEach-Object { [datetime]::ParseExact($_.Groups[2].Value, 'HH:mm:ss.fff', $null) }
    $out = [ordered]@{ kind = 'LIVE HUMAN VOICE, real microphone'; prompts = $prompts; transcript = $lines; cards = $cards; decisions = ($new -split "`n" | Where-Object { $_ -match 'whisper Me|whisper Them|companion event|file search|rules_fallback' }); resources = (Import-Csv "$work\resources.csv") }
    $out | ConvertTo-Json -Depth 5 | Set-Content "$work\meeting.json"
    Say "`nTranscript of this session:"; $lines | Out-Host
    Say "Decisions:"; $out.decisions | Out-Host
    if ($tx) { Remove-Item $tx, ([IO.Path]::ChangeExtension($tx, '.md')) -ErrorAction SilentlyContinue }
    Get-Process notepad -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -like '*transcript*' } | ForEach-Object { $_.CloseMainWindow() | Out-Null }
}
Say "`nDone. Results: $work (teleprompter.json, meeting.json). Tell Claude in the thread that you've finished." Yellow
