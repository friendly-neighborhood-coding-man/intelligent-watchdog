# Creates a small synthetic document folder for the Trial V0.1 demo (fictional content only).
# Default target: <repo>\demo-files (gitignored). Then: pwsh -File trial.ps1 -Enable -Folder D:\supporter\demo-files
# -Decoys adds two synthetic files that a wrongly accepted request could match (false-positive test, report section 13).
param([string]$Target = (Join-Path (Split-Path $PSScriptRoot -Parent) 'demo-files'), [switch]$Decoys)
$ErrorActionPreference = 'Stop'
$now = Get-Date
$friday = $now.Date.AddDays(-((([int]$now.DayOfWeek) - 5 + 7) % 7)).AddHours(16)
if ($friday -gt $now) { $friday = $friday.AddDays(-7) }
$files = @(
    @{ p = 'Finance\Q3 Budget Report.csv'; t = "Line,Plan,Actual`nRevenue,1200,1260`nCosts,800,795`n"; d = $now.AddDays(-21) },
    @{ p = 'Finance\Q2 Budget Report.csv'; t = "Line,Plan,Actual`nRevenue,1100,1080`n"; d = $now.AddDays(-110) },
    @{ p = 'Finance\Energy cost assumptions.md'; t = "# Energy cost assumptions (demo)`n"; d = $now.AddDays(-9) },
    @{ p = 'Decks\Client kickoff presentation.html'; t = '<!doctype html><title>Client kickoff (demo)</title><h1>Client kickoff</h1><p>Synthetic demo slide.</p>'; d = $friday },
    @{ p = 'Decks\Hiring plan 2027.html'; t = '<!doctype html><title>Hiring plan (demo)</title><h1>Hiring plan 2027</h1>'; d = $now.AddDays(-2) },
    @{ p = 'Notes\Team offsite agenda.md'; t = "# Team offsite agenda (demo)`n"; d = $now.AddDays(-4) },
    @{ p = 'Notes\Vendor contract summary.md'; t = "# Vendor contract summary (demo)`n"; d = $now.AddDays(-30) }
)
if ($Decoys) {
    $files += @{ p = 'Decks\Shared decks folder index.md'; t = "# Shared decks folder index (synthetic decoy)`n"; d = $now.AddDays(-1) }
    $files += @{ p = 'Finance\IEA electricity forecast notes.md'; t = "# IEA electricity forecast notes (synthetic decoy)`n"; d = $now.AddDays(-1) }
}
foreach ($f in $files) {
    $path = Join-Path $Target $f.p
    New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null
    Set-Content -LiteralPath $path -Value $f.t -NoNewline
    (Get-Item -LiteralPath $path).LastWriteTime = $f.d
}
Write-Host "Demo files in $Target"
