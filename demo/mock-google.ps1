# MOCK Google for the hackathon demo: a local test server (127.0.0.1) that stands in for Google's sign-in,
# Picker, Drive, Docs, Sheets and Slides with SYNTHETIC data. Nothing here talks to Google. Everything the helper
# shows from it is labelled MOCK. Usage:
#   pwsh -NoProfile -File demo\mock-google.ps1 -Start      (starts the server, points the helper at it, restarts the helper)
#   pwsh -NoProfile -File demo\mock-google.ps1 -Stop       (turns Drive off again and restores the normal config)
param([switch]$Start, [switch]$Stop, [int]$Port = 47999, [int]$Minutes = 120)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$cfgPath = Join-Path $PSScriptRoot 'google-mock.local.json'
if ($Stop) {
    Get-CimInstance Win32_Process -Filter "Name='pwsh.exe'" | Where-Object { $_.CommandLine -match 'mock-google\.ps1.*-Serve' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    pwsh -NoProfile -File (Join-Path $root 'trial.ps1') -GoogleDrive off -GoogleConfig default -Restart | Out-Null
    Remove-Item (Join-Path $env:LOCALAPPDATA 'clcx\mock-google') -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host 'MOCK Google stopped; Drive off; mock token and picked list removed.'
    return
}
if ($Start) {
    @{ _comment = 'MOCK Google test server (synthetic). Not a real Google client.'; clientId = 'mock-demo.apps.googleusercontent.com'
       authEndpoint = "http://127.0.0.1:$Port/auth"; tokenEndpoint = "http://127.0.0.1:$Port/token"; revokeEndpoint = "http://127.0.0.1:$Port/revoke"
       driveBase = "http://127.0.0.1:$Port/drive/v3/"; docsBase = "http://127.0.0.1:$Port/docs/"; sheetsBase = "http://127.0.0.1:$Port/sheets/"; slidesBase = "http://127.0.0.1:$Port/slides/" } | ConvertTo-Json | Set-Content $cfgPath
    Start-Process pwsh -ArgumentList '-NoProfile', '-File', $PSCommandPath, '-Serve', '-Port', $Port, '-Minutes', $Minutes -WindowStyle Minimized
    Start-Sleep 8
    pwsh -NoProfile -File (Join-Path $root 'trial.ps1') -GoogleDrive on -GoogleConfig $cfgPath -Restart
    Write-Host "MOCK Google running on 127.0.0.1:$Port for $Minutes min. Tray > 'Choose Google Drive files...' picks the 3 synthetic files."
    return
}
# -Serve (internal): run the fake until the time is up.
$ExtraTestSources = @(Join-Path $root 'tests\FakeGoogle.cs')
. (Join-Path $root 'tests\_core.ps1')
$fake = [FakeGoogle]::new($Port)
$doc = '1MockDocDemoAAAAA'; $sheet = '1MockSheetDemoBBBB'; $deck = '1MockDeckDemoCCCCC'
$fake.PickedIds = "$doc,$sheet,$deck"
$fake.AccountId = 'mock-demo-account'
$fake.Files[$doc] = [Tuple[int, string]]::new(200, '{"id":"' + $doc + '","name":"MOCK Q4 launch plan","mimeType":"application/vnd.google-apps.document","modifiedTime":"2026-11-27T09:00:00Z","webViewLink":"https://docs.google.com/document/d/' + $doc + '/edit"}')
$fake.Files[$sheet] = [Tuple[int, string]]::new(200, '{"id":"' + $sheet + '","name":"MOCK Q4 budget","mimeType":"application/vnd.google-apps.spreadsheet","modifiedTime":"2026-11-28T09:00:00Z","webViewLink":"https://docs.google.com/spreadsheets/d/' + $sheet + '/edit"}')
$fake.Files[$deck] = [Tuple[int, string]]::new(200, '{"id":"' + $deck + '","name":"MOCK customer kickoff","mimeType":"application/vnd.google-apps.presentation","modifiedTime":"2026-11-26T09:00:00Z","webViewLink":"https://docs.google.com/presentation/d/' + $deck + '/edit"}')
$fake.Api["/docs/v1/documents/$doc"] = [Tuple[int, string]]::new(200, (@{ title = 'MOCK Q4 launch plan'; body = @{ content = @(
    @{ paragraph = @{ elements = @(@{ textRun = @{ content = "[MOCK DATA] Goal: launch the synthetic product on 15 December.`n" } }) } },
    @{ paragraph = @{ elements = @(@{ textRun = @{ content = "Owners: Product (Ana), Marketing (Ben). Risks: supplier delay.`n" } }) } }) } } | ConvertTo-Json -Depth 20))
$fake.Api["/sheets/v4/spreadsheets/$sheet"] = [Tuple[int, string]]::new(200, '{"properties":{"title":"MOCK Q4 budget"},"sheets":[{"properties":{"title":"Summary","gridProperties":{"rowCount":20,"columnCount":4}}}]}')
$fake.Api["/sheets/v4/spreadsheets/$sheet/values/Summary!A1:C3"] = [Tuple[int, string]]::new(200, '{"range":"Summary!A1:C3","values":[["[MOCK] Item","Q3","Q4"],["Travel","1,200","950"],["Software","4,000","4,300"]]}')
$fake.Api["/slides/v1/presentations/$deck"] = [Tuple[int, string]]::new(200, (@{ title = 'MOCK customer kickoff'; slides = @(@{ pageElements = @(@{ shape = @{ text = @{ textElements = @(@{ textRun = @{ content = "[MOCK DATA] Welcome, synthetic customer`n" } }) } } }) }, @{ pageElements = @(@{ shape = @{ text = @{ textElements = @(@{ textRun = @{ content = "Timeline: pilot in January`n" } }) } } }) }) } | ConvertTo-Json -Depth 20))
Write-Host "MOCK Google on $($fake.Base) (synthetic data only). Ctrl+C or demo\mock-google.ps1 -Stop to end."
$end = (Get-Date).AddMinutes($Minutes)
while ((Get-Date) -lt $end) { Start-Sleep 5 }
$fake.Dispose()
