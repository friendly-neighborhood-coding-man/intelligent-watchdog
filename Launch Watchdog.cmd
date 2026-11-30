@echo off
rem Intelligent Watchdog: starts the tray helper from this folder (stops a copy that is already running first).
where pwsh >nul 2>nul || (echo PowerShell 7 is required. Install it with:  winget install Microsoft.PowerShell & pause & exit /b 1)
pwsh -NoProfile -Command "Get-CimInstance Win32_Process -Filter \"Name='pwsh.exe'\" | Where-Object { $_.CommandLine -match 'clcx\.ps1' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }; Start-Sleep 2"
start "" /min pwsh -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0clcx.ps1"
echo Watchdog is starting (tray icon; the first start compiles the helper and can take a minute).
echo Press Ctrl+Alt+M to start a meeting. Log: %%LOCALAPPDATA%%\clcx\clcx.log
timeout /t 6 >nul
