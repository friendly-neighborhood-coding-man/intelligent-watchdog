# Builds the portable Windows ZIP from COMMITTED files only (git archive), plus the built companion bundle.
# Local configs, tokens, transcripts, demo-files, browser profiles and caches are never included: they are either
# gitignored (so not in the archive) or outside the repository. A final scan refuses the ZIP if one slips in.
# Usage: pwsh -File tools\make-release.ps1 [-Version 1.0.0-hackathon]
param([string]$Version = '1.0.0-hackathon')
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$out = Join-Path $root 'release'; New-Item -ItemType Directory -Force $out | Out-Null
$name = "IntelligentWatchdog-$Version"
$stage = Join-Path ([IO.Path]::GetTempPath()) "$name-$PID"; Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue
$dirty = git -C $root status --porcelain --untracked-files=no
if ($dirty) { Write-Host "Uncommitted changes are NOT in the package:`n$dirty" -ForegroundColor Yellow }

# 1. Committed files
$tar = Join-Path $out "$name.tar"
git -C $root archive --format=tar --prefix="$name/" -o $tar HEAD
New-Item -ItemType Directory -Force $stage | Out-Null
tar -xf $tar -C $stage; Remove-Item $tar
$pkg = Join-Path $stage $name

# 2. Built companion bundle (so users do not need Node.js), rebuilt from the committed sources
Push-Location (Join-Path $root 'companion'); npm run build | Out-Null; Pop-Location
Copy-Item (Join-Path $root 'companion\dist') (Join-Path $pkg 'companion\dist') -Recurse

# 3. Leave out developer-only material that users do not need
foreach ($p in 'clcx-backup.ps1', 'OPTIMIZATION_V0.2_NOTES.md') { Remove-Item (Join-Path $pkg $p) -ErrorAction SilentlyContinue }

# 4. Refuse the package if anything private or secret is inside
$bad = Get-ChildItem $pkg -Recurse -File | Where-Object {
    $_.Name -match '(?i)\.local\.json$|^google-token|google-account\.json|drive-picked\.json|\.env|\.(wav|f32|mp3|key|pem|pfx)$|client_secret' -or $_.FullName -match '(?i)\\(node_modules|\.work|demo-files|chrome-profile|Transcripts)\\' }
$secret = Select-String -Path (Get-ChildItem $pkg -Recurse -File -Include *.json, *.js, *.ps1, *.cs, *.md, *.txt, *.cmd, *.html).FullName -Pattern 'AIza[0-9A-Za-z_-]{35}|GOCSPX-|ya29\.|1//0[0-9A-Za-z_-]{20}|-----BEGIN [A-Z ]*PRIVATE KEY' -List -ErrorAction SilentlyContinue |
          Where-Object { $_.Path -notmatch 'RELEASE_AUDIT\.md$|make-release\.ps1$' }   # these two only name the patterns
if ($bad -or $secret) { Write-Host 'REFUSED: private or secret files in the package:' -ForegroundColor Red; $bad | ForEach-Object FullName; $secret | ForEach-Object { $_.Path }; exit 1 }

# 5. Zip
$zip = Join-Path $out "$name.zip"; Remove-Item $zip -ErrorAction SilentlyContinue
Compress-Archive -Path $pkg -DestinationPath $zip
Remove-Item $stage -Recurse -Force
$h = (Get-FileHash $zip -Algorithm SHA256).Hash
Write-Host "Package: $zip  ($([math]::Round((Get-Item $zip).Length / 1MB, 2)) MB)  SHA-256 $h"
