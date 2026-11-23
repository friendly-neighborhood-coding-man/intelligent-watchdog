# LIVE: real Gemini Nano classification through the companion while the helper plays the synthetic meeting.
# Needs: trial.ps1 -Enable -Transcriber synthetic -ChromeProfile D:\AI\chrome-companion, helper running,
# Gemini Nano already downloaded in that profile (first run: the page's Start click downloads it).
# 1) starts a meeting only to read the pairing code from the popup, stops it; 2) opens the companion in the
# dedicated profile and pairs; 3) after "on_device_ready", runs the synthetic meeting; 4) prints every decision.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -Name K -Namespace LiveOD -MemberDefinition '[DllImport("user32.dll")] public static extern void keybd_event(byte v, byte s, uint f, UIntPtr e);'
function Send-CtrlAltM { foreach ($k in 0x11, 0x12, 0x4D) { [LiveOD.K]::keybd_event($k, 0, 0, [UIntPtr]::Zero) }; foreach ($k in 0x4D, 0x12, 0x11) { [LiveOD.K]::keybd_event($k, 0, 2, [UIntPtr]::Zero) } }
$log = Join-Path $env:LOCALAPPDATA 'clcx\clcx.log'
function Read-NewLog($from) { $fs = [IO.File]::Open($log, 'Open', 'Read', 'ReadWrite'); $fs.Seek($from, 'Begin') | Out-Null; $t = [IO.StreamReader]::new($fs).ReadToEnd(); $fs.Dispose(); $t }
function Remove-Transcripts($text) { foreach ($m in [regex]::Matches($text, 'stopped, transcript: (.+?\.txt)')) { $p = $m.Groups[1].Value; Remove-Item $p, ([IO.Path]::ChangeExtension($p, '.md')) -ErrorAction SilentlyContinue }; Get-Process notepad -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -like '*transcript*' } | ForEach-Object { $_.CloseMainWindow() | Out-Null } }
$mark = (Get-Item $log).Length

Send-CtrlAltM; Start-Sleep 3
$panel = [Windows.Automation.AutomationElement]::RootElement.FindFirst('Children', [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty, 'Meeting Supporter (trial)'))
$txt = ($panel.FindAll('Descendants', [Windows.Automation.Condition]::TrueCondition) | ForEach-Object { $_.Current.Name }) -join ' | '
$code = [regex]::Match($txt, 'pair code (\d{6})').Groups[1].Value
Send-CtrlAltM; Start-Sleep 4
if ($code.Length -ne 6) { throw 'pairing code not found in the popup' }

$companion = Join-Path (Split-Path $PSScriptRoot -Parent) 'companion'
$job = Start-Job -ScriptBlock { param($dir, $c) Set-Location $dir; node test\live-ondevice.mjs 47613 $c D:\AI\chrome-companion 8 2>&1 } -ArgumentList $companion, $code
$ready = $false
for ($i = 0; $i -lt 90 -and -not $ready; $i++) { Start-Sleep 2; $ready = (Read-NewLog $mark) -match 'classifier on_device_ready'; if ($job.State -ne 'Running') { break } }
Write-Host "companion on-device ready: $ready"
if ($ready) { Send-CtrlAltM; Start-Sleep 150; Send-CtrlAltM }
Wait-Job $job -Timeout 300 | Out-Null
Receive-Job $job
Remove-Job $job -Force
Start-Sleep 4
$new = Read-NewLog $mark
$new -split "`n" | Where-Object { $_ -match 'companion (event|: classifier)|file search|rules_fallback' }
Remove-Transcripts $new
