@echo off
rem Intelligent Watchdog: first-run setup (checks requirements, prepares the synthetic demo).
where pwsh >nul 2>nul || (echo PowerShell 7 is required. Install it with:  winget install Microsoft.PowerShell & pause & exit /b 1)
pwsh -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup.ps1" %*
pause
