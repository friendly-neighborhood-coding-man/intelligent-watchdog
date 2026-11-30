# Creates a small synthetic document folder for the Watchdog demo (fictional content only, no real people or data).
# Default target: <repo>\demo-files (gitignored). Then: pwsh -File trial.ps1 -Enable -Folder D:\supporter\demo-files
# Decks are written as small, valid one-page PDFs so a file card can open them (file cards open only plain document and
# image types: pdf, docx, xlsx, pptx, txt, md, csv, tsv, png, jpg, gif, bmp, webp).
param([string]$Target = (Join-Path (Split-Path $PSScriptRoot -Parent) 'demo-files'), [switch]$Decoys)
$ErrorActionPreference = 'Stop'

# A minimal, valid PDF 1.4 with one page of Helvetica text (ASCII only).
function New-SimplePdf([string]$Path, [string]$Title, [string[]]$Lines) {
    $esc = { param($t) ($t -replace '\\', '\\\\' -replace '\(', '\(' -replace '\)', '\)') }
    $content = "BT /F1 22 Tf 60 760 Td (" + (& $esc $Title) + ") Tj ET`n"
    $y = 720
    foreach ($l in $Lines) { $content += "BT /F1 13 Tf 60 $y Td (" + (& $esc $l) + ") Tj ET`n"; $y -= 22 }
    $objs = @(
        '<< /Type /Catalog /Pages 2 0 R >>',
        '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>',
        "<< /Length $($content.Length) >>`nstream`n$content`nendstream",
        '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>'
    )
    $sb = [Text.StringBuilder]::new("%PDF-1.4`n")
    $offsets = @()
    for ($i = 0; $i -lt $objs.Count; $i++) { $offsets += $sb.Length; [void]$sb.Append("$($i + 1) 0 obj`n$($objs[$i])`nendobj`n") }
    $xref = $sb.Length
    [void]$sb.Append("xref`n0 $($objs.Count + 1)`n0000000000 65535 f `n")
    foreach ($o in $offsets) { [void]$sb.Append(("{0:D10} 00000 n `n" -f $o)) }
    [void]$sb.Append("trailer`n<< /Size $($objs.Count + 1) /Root 1 0 R /Info << /Title (" + (& $esc $Title) + ") >> >>`nstartxref`n$xref`n%%EOF`n")
    [IO.File]::WriteAllBytes($Path, [Text.Encoding]::ASCII.GetBytes($sb.ToString()))
}

$now = Get-Date
$friday = $now.Date.AddDays(-((([int]$now.DayOfWeek) - 5 + 7) % 7)).AddHours(16)
if ($friday -gt $now) { $friday = $friday.AddDays(-7) }
$files = @(
    @{ p = 'Finance\Q3 Budget Report.csv'; t = "Line,Plan,Actual`nRevenue,1200,1260`nCosts,800,795`nHeadcount,42,41`n"; d = $now.AddDays(-21) },
    @{ p = 'Finance\Q2 Budget Report.csv'; t = "Line,Plan,Actual`nRevenue,1100,1080`n"; d = $now.AddDays(-110) },
    @{ p = 'Finance\Energy cost assumptions.md'; t = "# Energy cost assumptions (demo)`n`nSynthetic planning numbers for the demo only.`n"; d = $now.AddDays(-9) },
    @{ p = 'Decks\Client kickoff presentation.pdf'; pdf = @('Client kickoff (synthetic demo deck)', 'Agenda: goals, timeline, owners, next steps.', 'Timeline: discovery in January, pilot in March.', 'All names and numbers are fictional.'); d = $friday },
    @{ p = 'Decks\Hiring plan 2027.pdf'; pdf = @('Hiring plan 2027 (synthetic demo deck)', 'Twelve engineers in the first half, platform team.', 'All names and numbers are fictional.'); d = $now.AddDays(-2) },
    @{ p = 'Notes\Team offsite agenda.md'; t = "# Team offsite agenda (demo)`n`n1. Welcome`n2. Roadmap review`n3. Retrospective`n"; d = $now.AddDays(-4) },
    @{ p = 'Notes\Vendor contract summary.md'; t = "# Vendor contract summary (demo)`n`nFictional vendor, fictional terms.`n"; d = $now.AddDays(-30) }
)
if ($Decoys) {
    # Near-miss titles used by the false-positive benchmarks (a folder index and public-forecast notes).
    $files += @{ p = 'Decks\Shared decks folder index.md'; t = "# Shared decks folder index (demo)`n"; d = $now.AddDays(-3) }
    $files += @{ p = 'Finance\IEA electricity forecast notes.md'; t = "# IEA electricity forecast notes (demo)`n"; d = $now.AddDays(-5) }
}
# Older demo folders had the decks as .html, which file cards no longer open; remove them so only the PDFs match.
foreach ($old in 'Decks\Client kickoff presentation.html', 'Decks\Hiring plan 2027.html') { Remove-Item -LiteralPath (Join-Path $Target $old) -ErrorAction SilentlyContinue }
foreach ($f in $files) {
    $path = Join-Path $Target $f.p
    New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null
    if ($f.pdf) { New-SimplePdf $path $f.pdf[0] ($f.pdf | Select-Object -Skip 1) }
    else { Set-Content -LiteralPath $path -Value $f.t -NoNewline }
    (Get-Item -LiteralPath $path).LastWriteTime = $f.d
}
Write-Host "Demo files in $Target"
