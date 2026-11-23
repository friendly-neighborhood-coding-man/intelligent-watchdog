# LIVE: real Gemini Nano classification through the companion while the helper plays the synthetic meeting.
# Needs: trial.ps1 -Enable -Transcriber synthetic -ChromeProfile D:\AI\chrome-companion, helper running,
# Gemini Nano already downloaded in that profile (first run: the page's Start click downloads it).
# State-aware (tests\_helper.ps1): 1) a short setup meeting only to read the pairing code from the popup;
# 2) companion pairs and must reach on_device_ready (else the run stops with the failing stage);
# 3) the synthetic meeting runs; 4) every decision is printed.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_helper.ps1')
$root = Split-Path $PSScriptRoot -Parent
$work = Join-Path $PSScriptRoot '.work\ondevice'; New-Item -ItemType Directory -Force $work | Out-Null
Remove-Item "$work\companion.*" -ErrorAction SilentlyContinue
$runMark = Get-LogMark; $job = $null
try {
    $null = Assert-HelperReady 'synthetic'
    Reset-Meeting
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ((Get-HelperState).companionConnected -and $sw.Elapsed.TotalSeconds -lt 60) { Start-Sleep 1 }
    $m = Start-Meeting
    $code = Get-PairCode $m
    Stop-Meeting
    $job = Start-Job -ScriptBlock { param($dir, $c, $w) Set-Location $dir; node test\acoustic-companion.mjs 47613 $c D:\AI\chrome-companion $w --no-teleprompter 2>&1 } -ArgumentList (Join-Path $root 'companion'), $code, $work
    $sw.Restart()
    while (-not (Test-Path "$work\companion.ready") -and -not (Test-Path "$work\companion.failed") -and $job.State -eq 'Running' -and $sw.Elapsed.TotalSeconds -lt 260) { Start-Sleep 1 }
    if (-not (Test-Path "$work\companion.ready")) {
        Receive-Job $job -ErrorAction SilentlyContinue | Out-Host
        if (Test-Path "$work\companion.failed") { Get-Content "$work\companion.failed" | Out-Host }
        throw 'HARNESS: companion did not reach on-device readiness.'
    }
    $null = Wait-OnDeviceReady 30
    Write-Host "companion on-device ready: $((Get-Content "$work\companion.ready" -Raw | ConvertFrom-Json).diag.stages | ForEach-Object { "$($_.stage) $($_.ms)ms" })"
    $m = Start-Meeting
    Start-Sleep 150
    Stop-Meeting
    '' | Set-Content "$work\companion.done"
    Wait-Job $job -Timeout 60 | Out-Null
    $c = Get-Content "$work\companion.json" -Raw | ConvertFrom-Json
    $c.log | Out-Host
    "latency: $($c.latency)"; "external hosts: $($c.externalHosts -join ', ')"
    (Read-LogSince $m.LogMark) -split "`n" | Where-Object { $_ -match 'companion event|file search|rules_fallback' } | Out-Host
}
finally {
    if (-not (Test-Path "$work\companion.done")) { '' | Set-Content "$work\companion.done" }
    try { Reset-Meeting } catch { Write-Warning $_ }
    if ($job) { Wait-Job $job -Timeout 30 | Out-Null; Remove-Job $job -Force }
    Remove-TestTranscripts (Read-LogSince $runMark)
}
