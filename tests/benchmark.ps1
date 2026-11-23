# Matched-load A/B benchmark: V0.1 (no Nano preflight) vs V0.2 (preflight), identical input and settings.
# Each trial = tests\acoustic-meeting.ps1 -NoTeleprompter -ReuseTts with the same TTS WAV (same voice, same text),
# local Whisper base.en, 15 s chunks, Gemini Nano via the companion in the D: profile. Variants alternate
# (A B A B ...) so slow drift in background load hits both equally. Before every trial a 15 s baseline records
# system CPU, free RAM and the biggest processes. Cold start = the companion's warm-up stage (first Nano prompt
# after Chrome launch); warm = Nano calls during the meeting.
# Audible: about 2 minutes of speech per trial. Results: tests\.work\bench\<stamp>\ (gitignored).
# Run: pwsh -NoProfile -File tests\benchmark.ps1 [-Trials 3]
param([int]$Trials = 3)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_helper.ps1')
$root = Split-Path $PSScriptRoot -Parent
$out = Join-Path $PSScriptRoot (".work\bench\" + (Get-Date -Format 'yyyyMMdd-HHmmss')); New-Item -ItemType Directory -Force $out | Out-Null
$companion = Join-Path $root 'companion'
function Build-Variant([string]$v) {
    Push-Location $companion
    if ($v -eq 'v01') { npx esbuild src/companion.js src/teleprompter.js --bundle --format=esm --target=chrome130 --outdir=dist --legal-comments=linked '--define:__WD_PREFLIGHT__=false' 2>&1 | Out-Null }
    else { npm run build 2>&1 | Out-Null }
    $line = (Select-String dist\companion.js -Pattern 'var PREFLIGHT =' | Select-Object -First 1).Line
    Pop-Location
    # Verify the bundle before using it (round 1 of this benchmark silently ran V0.2 for every "v01" trial).
    $isV01 = $line -match '= false \? true : false|= false;'
    if (($v -eq 'v01') -ne $isV01) { throw "HARNESS: companion build for $v is wrong: $line" }
}
function Get-Baseline {
    $cpu = @(); 1..15 | ForEach-Object { $cpu += (Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime; Start-Sleep -Milliseconds 700 }
    $os = Get-CimInstance Win32_OperatingSystem
    [ordered]@{
        at = (Get-Date).ToString('o'); systemCpuAvg = [math]::Round(($cpu | Measure-Object -Average).Average, 1)
        freeMB = [math]::Round($os.FreePhysicalMemory / 1KB); commitMB = [math]::Round(($os.TotalVirtualMemorySize - $os.FreeVirtualMemory) / 1KB)
        topProcesses = @(Get-Process | Group-Object ProcessName | ForEach-Object { [pscustomobject]@{ name = $_.Name; count = $_.Count; MB = [math]::Round(($_.Group | Measure-Object WorkingSet64 -Sum).Sum / 1MB) } } | Sort-Object MB -Descending | Select-Object -First 10)
    }
}
$null = Assert-HelperReady 'local'
$order = foreach ($i in 1..$Trials) { 'v01'; 'v02' }
$n = 0
try {
    foreach ($v in $order) {
        $n++
        $dir = Join-Path $out ("{0:00}-{1}" -f $n, $v); New-Item -ItemType Directory -Force $dir | Out-Null
        Write-Host "`n=== trial $n / $($order.Count): $v ===" -ForegroundColor Yellow
        Build-Variant $v
        Get-Baseline | ConvertTo-Json -Depth 4 | Set-Content "$dir\baseline.json"
        pwsh -NoProfile -File (Join-Path $PSScriptRoot 'acoustic-meeting.ps1') -NoTeleprompter -ReuseTts -WorkDir $dir *> "$dir\run.txt"
        if (Test-Path "$dir\results.json") {
            $r = Get-Content "$dir\results.json" -Raw | ConvertFrom-Json
            if (($v -eq 'v01') -eq [bool]$r.preflight) { Write-Warning "trial $n loaded the wrong variant (preflight=$($r.preflight)); excluded" ; Rename-Item "$dir\results.json" 'results.WRONG-VARIANT.json' }
            else { Write-Host ("cards: " + (($r.cards | ForEach-Object { "$($_.request) $($_.latencySec) s" }) -join '; ') + "; Nano calls " + $r.nanoCallsMs.Count + ", skips " + $r.nanoSkips + ", timeouts " + $r.nanoTimeouts) }
        } else { Write-Warning "trial $n produced no results (see $dir\run.txt)" }
    }
}
finally { Build-Variant 'v02'; Write-Host "normal (V0.2) companion build restored" }

# Summary.
function Stats($xs) {
    $a = @($xs | Where-Object { $_ -ne $null } | ForEach-Object { [double]$_ } | Sort-Object)
    if ($a.Count -eq 0) { return 'n/a' }
    $p95 = if ($a.Count -ge 10) { $a[[math]::Min($a.Count - 1, [math]::Ceiling(0.95 * $a.Count) - 1)] } else { 'n<10' }
    "n=$($a.Count) median=$($a[[math]::Floor(($a.Count - 1) / 2)]) p95=$p95 min=$($a[0]) max=$($a[-1])"
}
$rows = foreach ($d in Get-ChildItem $out -Directory) {
    $f = Join-Path $d.FullName 'results.json'; if (-not (Test-Path $f)) { continue }
    $r = Get-Content $f -Raw | ConvertFrom-Json; $b = Get-Content (Join-Path $d.FullName 'baseline.json') -Raw | ConvertFrom-Json
    [pscustomobject]@{ trial = $d.Name; variant = ($d.Name -split '-')[1]; r = $r; b = $b }
}
$summary = foreach ($v in 'v01', 'v02') {
    $t = @($rows | Where-Object variant -eq $v)
    [pscustomobject]@{
        variant = $v; trials = $t.Count
        baselineCpu = Stats ($t | ForEach-Object { $_.b.systemCpuAvg }); baselineFreeMB = Stats ($t | ForEach-Object { $_.b.freeMB })
        cardSec = Stats ($t | ForEach-Object { $_.r.cards | ForEach-Object { $_.latencySec } })
        cardQ3 = ($t | ForEach-Object { ($_.r.cards | Where-Object request -like 'Q3*').latencySec }) -join ', '
        cardFriday = ($t | ForEach-Object { ($_.r.cards | Where-Object request -like '*Friday').latencySec }) -join ', '
        coldStartMs = Stats ($t | ForEach-Object { $_.r.coldStartMs })
        warmNanoMs = Stats ($t | ForEach-Object { $_.r.nanoCallsMs })
        nanoCallsPerTrial = ($t | ForEach-Object { $_.r.nanoCallsMs.Count }) -join ', '
        skipsPerTrial = ($t | ForEach-Object { $_.r.nanoSkips }) -join ', '
        timeoutsPerTrial = ($t | ForEach-Object { $_.r.nanoTimeouts }) -join ', '
        whisperThemMs = Stats ($t | ForEach-Object { $_.r.whisperChunks | Where-Object who -eq 'Them' | ForEach-Object { $_.ms } })
        activeCpu = Stats ($t | ForEach-Object { $_.r.active.systemCpuAvg }); activeMinFreeMB = Stats ($t | ForEach-Object { $_.r.active.availMinMB })
        wav = ($t | ForEach-Object { $_.r.wav } | Sort-Object -Unique) -join ','
    }
}
$summary | ConvertTo-Json -Depth 4 | Set-Content "$out\summary.json"
$summary | Format-List | Out-Host
Write-Host "Results: $out"
