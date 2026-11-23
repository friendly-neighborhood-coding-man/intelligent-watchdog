# Registers a Task Scheduler task that starts clcx.ps1 hidden at every logon,
# and removes the old shell:startup shortcut. Run once: pwsh -File D:\supporter\install-autostart.ps1
# Undo: Unregister-ScheduledTask -TaskName 'clcx helper' -Confirm:$false

$user = "$env:USERDOMAIN\$env:USERNAME"
$pwsh = "$env:LOCALAPPDATA\Microsoft\WindowsApps\pwsh.exe"
$script = Join-Path $PSScriptRoot 'clcx.ps1'

# conhost --headless keeps the console from flashing on screen at login.
$action = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\conhost.exe" `
    -Argument "--headless `"$pwsh`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`"" `
    -WorkingDirectory $PSScriptRoot
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
$trigger.Delay = 'PT10S'   # let Explorer and the tray come up first
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew `
    -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -StartWhenAvailable
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited

Register-ScheduledTask -TaskName 'clcx helper' -Description "cl/cx Ctrl+Alt+C tray helper ($script)" `
    -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null

$lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'clcx helper.lnk'
if (Test-Path $lnk) { Remove-Item $lnk }

Write-Host "Done. 'clcx helper' now starts at logon. Start it now with: Start-ScheduledTask 'clcx helper'"
