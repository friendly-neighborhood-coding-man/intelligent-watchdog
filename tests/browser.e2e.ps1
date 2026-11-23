# Starts a throwaway companion bridge (own port, own pairing code) and runs companion\test\browser.e2e.mjs in real Chrome.
# Run: pwsh -NoProfile -File tests\browser.e2e.ps1 [-ShotDir <folder for screenshots>]
param([string]$ShotDir = '')
. (Join-Path $PSScriptRoot '_core.ps1')
$companion = Join-Path $script:Root 'companion'
if (-not (Test-Path "$companion\dist\teleprompter.js")) { throw 'Build the companion first: cd companion; npm ci; npm run build' }
$port = 47650
$br = [Watchdog.CompanionBridge]::new($port, $companion); $br.Log = [TestSink]::Log
$policy = [Watchdog.IntentPolicy]::new(); $br.OnClassification = [TestSink]::Classifier($policy)
$br.Start()
try {
    Push-Location $companion
    node test\browser.e2e.mjs $port $br.PairCode $ShotDir
    $code = $LASTEXITCODE
    Pop-Location
    $lines = @([TestSink]::Lines)
    Assert-That ($br.ClassifierState -eq 'ON_DEVICE_UNAVAILABLE') 'helper side recorded ON_DEVICE_UNAVAILABLE from the companion'
    Assert-That ($code -eq 0) 'browser checks passed'
} finally { $br.Dispose() }
Complete-Tests 'browser-e2e'
