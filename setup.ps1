# Intelligent Watchdog: first-run setup for the portable package. Run it through "Setup.cmd".
# Checks what is installed, prepares the synthetic demo, and points Meeting Supporter at THIS folder. It never downloads
# anything without asking, never asks for a password, and keeps every setting outside the package:
#   %LOCALAPPDATA%\clcx\trial.json                     settings
#   %LOCALAPPDATA%\IntelligentWatchdog\chrome-profile  the companion's Chrome profile (Gemini Nano downloads here)
#   %LOCALAPPDATA%\IntelligentWatchdog\Transcripts     meeting transcripts
param([switch]$CheckOnly, [switch]$NoPrompt, [string]$DataDir = (Join-Path $env:LOCALAPPDATA 'IntelligentWatchdog'))   # -DataDir D:\Watchdog puts the Chrome profile (Gemini Nano) and transcripts on another drive
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$home2 = $DataDir
$ok = { param($t) Write-Host "  OK    $t" -ForegroundColor Green }
$need = { param($t) Write-Host "  NEED  $t" -ForegroundColor Yellow }
$info = { param($t) Write-Host "        $t" -ForegroundColor DarkGray }
Write-Host "`nIntelligent Watchdog setup ($root)`n"

# 1. Requirements
Write-Host 'Requirements'
$problems = 0
if ($PSVersionTable.PSVersion.Major -ge 7) { & $ok "PowerShell $($PSVersionTable.PSVersion)" } else { & $need 'PowerShell 7: winget install Microsoft.PowerShell'; $problems++ }
if ([Environment]::OSVersion.Platform -eq 'Win32NT') { & $ok 'Windows' } else { & $need 'Windows 10 or 11 is required'; $problems++ }
$chrome = @("$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe", "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
if ($chrome) { & $ok "Google Chrome ($((Get-Item $chrome).VersionInfo.ProductVersion))" } else { & $need 'Google Chrome (desktop): https://www.google.com/chrome/'; $problems++ }
$dist = Join-Path $root 'companion\dist\companion.js'
if (Test-Path $dist) { & $ok 'Companion page is built' } else {
    if (Get-Command npm -ErrorAction SilentlyContinue) { & $info 'Building the companion page (npm ci, npm run build)...'; if (-not $CheckOnly) { Push-Location (Join-Path $root 'companion'); npm ci --no-audit --no-fund | Out-Null; npm run build | Out-Null; Pop-Location } }
    if (Test-Path $dist) { & $ok 'Companion page built' } else { & $need 'Companion page: install Node.js 20+, then run setup again'; $problems++ }
}
$drive = Split-Path -Qualifier ([IO.Path]::GetFullPath($home2))
$free = [math]::Round((Get-PSDrive ($drive.TrimEnd(':'))).Free / 1GB)
if ($free -ge 22) { & $ok "Disk space for Gemini Nano on ${drive} ($free GB free)" } else { & $need "About 22 GB free on $drive for Gemini Nano (now $free GB). Use another drive: Setup.cmd -DataDir D:\Watchdog"; $problems++ }

# 2. Firebase (needed for the real on-device AI; the rules fallback works without it)
Write-Host "`nFirebase AI Logic"
$fb = Join-Path $root 'companion\firebase-config.local.json'
if (-not (Test-Path $fb) -and -not $CheckOnly) { Copy-Item (Join-Path $root 'companion\firebase-config.example.json') $fb }
$fbOk = $false
if (Test-Path $fb) { try { $j = Get-Content $fb -Raw | ConvertFrom-Json; $c = if ($j.firebaseConfig) { $j.firebaseConfig } else { $j }; $fbOk = ($c.apiKey -and $c.apiKey -notmatch '^<' -and $c.appId -match '^1:\d+:web:') } catch { } }
if ($fbOk) { & $ok 'companion\firebase-config.local.json has a Firebase web app config' }
else {
    & $need 'Your Firebase web app config in companion\firebase-config.local.json (see INSTALL.md, "Firebase"). Without it, cards use the labelled rules fallback instead of Gemini Nano.'
    if (-not $CheckOnly -and -not $NoPrompt) { Start-Process notepad.exe $fb }
}

# 3. Optional: local speech recognition for real meetings (the synthetic demo does not need it)
Write-Host "`nLocal transcription (optional, for real meetings)"
$ff = Get-Command ffmpeg -ErrorAction SilentlyContinue
$whisperOk = $false
if ($ff) { $whisperOk = ((& $ff.Source -hide_banner -filters 2>$null) -join "`n") -match '\bwhisper\b' }
if ($whisperOk) { & $ok "FFmpeg with the whisper filter ($($ff.Source))" } else { & $info 'FFmpeg with the whisper filter not found (winget install Gyan.FFmpeg). Only needed for real meetings.' }
$model = Join-Path $home2 'models\ggml-base.en.bin'
if (Test-Path $model) { & $ok "Whisper model ($model)" }
elseif (-not $CheckOnly -and -not $NoPrompt -and $whisperOk -and (Read-Host 'Download the 142 MB whisper model ggml-base.en.bin from huggingface.co now? (y/N)') -eq 'y') {
    New-Item -ItemType Directory -Force (Split-Path $model) | Out-Null
    Invoke-WebRequest 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin' -OutFile $model
    if ((Get-FileHash $model).Hash -eq 'A03779C86DF3323075F5E796CB2CE5029F00EC8869EEE3FDFB897AFE36C6D002') { & $ok 'Whisper model downloaded and verified' } else { Remove-Item $model; & $need 'Whisper model hash mismatch; file removed' }
} else { & $info "Whisper model not installed (only needed for real meetings): $model" }

if ($CheckOnly) { Write-Host "`nCheck only: nothing was changed. $problems required item(s) missing."; exit ([int]($problems -gt 0)) }

# 4. Synthetic demo documents and settings for this folder
Write-Host "`nDemo and settings"
& pwsh -NoProfile -File (Join-Path $root 'demo\make-demo-files.ps1') -Target (Join-Path $root 'demo-files') | Out-Null
& $ok 'Synthetic documents in demo-files\'
New-Item -ItemType Directory -Force (Join-Path $home2 'chrome-profile'), (Join-Path $home2 'Transcripts') | Out-Null
$args2 = @('-NoProfile', '-File', (Join-Path $root 'trial.ps1'), '-Enable', '-Folder', (Join-Path $root 'demo-files'), '-ChromeProfile', (Join-Path $home2 'chrome-profile'),
           '-TranscriptDir', (Join-Path $home2 'Transcripts'), '-Transcriber', 'synthetic', '-Fixture', (Join-Path $root 'demo\demo-meeting.txt'), '-Model', $model)
& pwsh @args2 | Out-Null
& $ok 'Meeting Supporter enabled for the synthetic demo (switch to real meetings: see INSTALL.md)'
Write-Host "`nNext: double-click 'Launch Watchdog.cmd', press Ctrl+Alt+M, click Companion, enter the pairing code, then press Start Demo.`n"
if ($problems -gt 0) { Write-Host "$problems required item(s) are still missing (marked NEED above)." -ForegroundColor Yellow }
