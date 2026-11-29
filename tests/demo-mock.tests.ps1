# Checks the demo MOCK Google server end to end over real HTTP (consent redirect, token, Drive, Docs, Sheets, Slides).
# Run: pwsh -NoProfile -File tests\demo-mock.tests.ps1   (starts and stops its own server on port 47998)
$ExtraTestSources = @(Join-Path $PSScriptRoot 'FakeGoogle.cs')
. (Join-Path $PSScriptRoot '_core.ps1')
$root = Split-Path $PSScriptRoot -Parent; $port = 47998
$work = Join-Path $PSScriptRoot ".work\demo-$PID"; New-Item -ItemType Directory -Force $work | Out-Null
$srv = Start-Process pwsh -ArgumentList '-NoProfile', '-File', (Join-Path $root 'demo\mock-google.ps1'), '-Serve', '-Port', $port, '-Minutes', 3 -PassThru -WindowStyle Hidden
$ok = Wait-Until { try { $c = [Net.Sockets.TcpClient]::new('127.0.0.1', $port); $c.Dispose(); $true } catch { $false } } 60000
Assert-That $ok 'demo server starts'
$cfgPath = Join-Path $work 'mock.json'
@{ clientId = 'mock-demo.apps.googleusercontent.com'; authEndpoint = "http://127.0.0.1:$port/auth"; tokenEndpoint = "http://127.0.0.1:$port/token"; revokeEndpoint = "http://127.0.0.1:$port/revoke"; driveBase = "http://127.0.0.1:$port/drive/v3/"; docsBase = "http://127.0.0.1:$port/docs/"; sheetsBase = "http://127.0.0.1:$port/sheets/"; slidesBase = "http://127.0.0.1:$port/slides/" } | ConvertTo-Json | Set-Content $cfgPath
$err = $null; $cfg = [Watchdog.GoogleConfig]::Load($cfgPath, [ref]$err)
$auth = [Watchdog.GoogleAuth]::new($cfg, [Watchdog.TokenStore]::new((Join-Path $work 't.bin')))
$x = $auth.ConnectAsync([FakeGoogle]::HttpBrowser, [TimeSpan]::FromSeconds(30), [Threading.CancellationToken]::None).GetAwaiter().GetResult()
Assert-That ($x.FileIds.Count -eq 3) 'consent redirect over real HTTP returns the 3 synthetic picks' ($x.FileIds -join ',')
$drive = [Watchdog.DriveIndex]::new((Join-Path $work 'p.json'), $auth, $cfg.DriveBase)
[void]$drive.AddPickedIds($x.FileIds); $n = $drive.RefreshAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
Assert-That ($n -eq 3 -and ($drive.ToIndexed() | % Name) -contains 'MOCK Q4 launch plan.gdoc') 'Drive metadata for the picks; every name says MOCK'
$ws = [Watchdog.WorkspaceReader]::new($cfg, $auth, $drive)
Assert-That (($ws.ReadDocAsync('1MockDocDemoAAAAA').GetAwaiter().GetResult()).Text -match '\[MOCK DATA\] Goal') 'Doc text, labelled MOCK DATA'
Assert-That (($ws.ReadRangeAsync('1MockSheetDemoBBBB', 'Summary!A1:C3').GetAwaiter().GetResult()).Rows.Count -eq 3) 'Sheet range'
Assert-That (($ws.ReadSlidesAsync('1MockDeckDemoCCCCC').GetAwaiter().GetResult()).Text -match 'pilot in January') 'Slides text'
Stop-Process -Id $srv.Id -Force -ErrorAction SilentlyContinue
Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
Complete-Tests 'demo-mock'
