# Phase 2 milestone 1 (Google Drive, read-only discovery of picked files) against a local fake of Google's
# OAuth and Drive endpoints (tests\FakeGoogle.cs). No network beyond 127.0.0.1, no Google account, no real files.
# Run: pwsh -NoProfile -File tests\google-drive.tests.ps1
$ExtraTestSources = @(Join-Path $PSScriptRoot 'FakeGoogle.cs')
. (Join-Path $PSScriptRoot '_core.ps1')

$work = Join-Path $PSScriptRoot ".work\gdrive-$PID"
Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $work | Out-Null
$log = [TestSink]::Log
function Wait-Task($t) { try { [void]$t.GetAwaiter().GetResult(); $null } catch { $_.Exception.InnerException ?? $_.Exception } }

$fake = [FakeGoogle]::new()
$cfgJson = @{ clientId = 'desktop.apps.googleusercontent.com'; clientSecret = 'not-confidential'; webClientId = 'web.apps.googleusercontent.com'; apiKey = 'AIza-test'; projectNumber = '123456789012'
    authEndpoint = "$($fake.Base)/auth"; tokenEndpoint = "$($fake.Base)/token"; revokeEndpoint = "$($fake.Base)/revoke"; driveBase = "$($fake.Base)/drive/v3/" } | ConvertTo-Json
$cfgPath = Join-Path $work 'google-oauth.local.json'; Set-Content $cfgPath $cfgJson
$err = $null
$cfg = [Watchdog.GoogleConfig]::Load($cfgPath, [ref]$err)

Write-Host 'G1. Configuration'
Assert-That ($null -ne $cfg -and -not $err) 'config: complete google-oauth.local.json loads'
Set-Content (Join-Path $work 'partial.json') '{"clientId":"x"}'
$c2 = [Watchdog.GoogleConfig]::Load((Join-Path $work 'partial.json'), [ref]$err)
Assert-That ($null -eq $c2 -and $err -match 'webClientId' -and $err -match 'apiKey' -and $err -match 'projectNumber') 'config: missing values are named (Drive stays off)' $err
$c3 = [Watchdog.GoogleConfig]::Load((Join-Path $work 'nope.json'), [ref]$err)
Assert-That ($null -eq $c3 -and $err -match 'not found') 'config: no file, Drive stays off'

Write-Host 'G2. Sign-in (loopback + PKCE), token storage'
$v = [Watchdog.Pkce]::NewVerifier()
Assert-That ($v.Length -ge 43 -and $v.Length -le 128 -and $v -match '^[A-Za-z0-9_-]+$') 'PKCE: verifier is 43-128 URL-safe characters'
Assert-That ([Watchdog.Pkce]::Challenge('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk') -eq 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM') 'PKCE: S256 challenge matches the RFC 7636 test vector'
$store = [Watchdog.TokenStore]::new((Join-Path $work 'google-token.bin'))
$auth = [Watchdog.GoogleAuth]::new($cfg, $store); $auth.Log = $log
$e = Wait-Task ($auth.ConnectAsync($fake.Browser, [TimeSpan]::FromSeconds(20), [Threading.CancellationToken]::None))
Assert-That ($null -eq $e) 'sign-in: consent redirect handled, code exchanged with the PKCE verifier' "$e"
$u = [Uri]$fake.LastAuthUrl
$q = @{}; foreach ($kv in $u.Query.TrimStart('?').Split('&')) { $k, $val = $kv.Split('=', 2); $q[[Uri]::UnescapeDataString($k)] = [Uri]::UnescapeDataString($val) }
Assert-That ($q.scope -eq 'https://www.googleapis.com/auth/drive.file') 'sign-in: only the drive.file scope is requested' $q.scope
Assert-That ($q.code_challenge_method -eq 'S256' -and $q.code_challenge.Length -ge 43 -and $q.state.Length -ge 20) 'sign-in: S256 challenge and a random state are sent'
Assert-That ($q.redirect_uri -match '^http://127\.0\.0\.1:\d+$') 'sign-in: loopback redirect on 127.0.0.1 with a random port' $q.redirect_uri
Assert-That ($auth.Connected -and (Test-Path $store.Path)) 'sign-in: refresh token stored'
$raw = [IO.File]::ReadAllBytes($store.Path)
Assert-That (-not ([Text.Encoding]::UTF8.GetString($raw) -match 'rt-1')) 'storage: the refresh token is encrypted on disk (DPAPI), not plain text'
Assert-That ($store.Load() -eq 'rt-1') 'storage: the current Windows user can read it back'
Assert-That (-not ([TestSink]::Lines | Where-Object { $_ -match 'rt-1|at-1|good-code|not-confidential' })) 'logs: no token, code or client secret is logged'
$tok = $auth.AccessTokenAsync().GetAwaiter().GetResult()
Assert-That ($tok -eq 'at-1') 'access token from the sign-in is reused while valid'

$fake.BrowserState = 'tampered'
$auth2 = [Watchdog.GoogleAuth]::new($cfg, [Watchdog.TokenStore]::new((Join-Path $work 't2.bin')))
$e = Wait-Task ($auth2.ConnectAsync($fake.Browser, [TimeSpan]::FromSeconds(20), [Threading.CancellationToken]::None))
Assert-That ($e -and $e.Message -match 'state mismatch' -and -not $auth2.Connected) 'sign-in: a redirect with the wrong state is refused, nothing stored' "$e"
$fake.BrowserState = $null; $fake.BrowserError = 'access_denied'
$e = Wait-Task ($auth2.ConnectAsync($fake.Browser, [TimeSpan]::FromSeconds(20), [Threading.CancellationToken]::None))
Assert-That ($e -and $e.Message -match 'access_denied' -and -not $auth2.Connected) 'sign-in: the user declining consent is reported, nothing stored' "$e"
$fake.BrowserError = $null; $fake.GrantedScope = 'https://www.googleapis.com/auth/drive.file https://www.googleapis.com/auth/drive'
$e = Wait-Task ($auth2.ConnectAsync($fake.Browser, [TimeSpan]::FromSeconds(20), [Threading.CancellationToken]::None))
Assert-That ($e -and $e.Message -match 'more than drive.file' -and -not $auth2.Connected -and $fake.Revoked) 'sign-in: a grant broader than drive.file is refused and revoked' "$e"
$fake.GrantedScope = 'https://www.googleapis.com/auth/drive.file'; $fake.Revoked = $false
$e = Wait-Task ($auth2.ConnectAsync([Action[string]] { param($x) }, [TimeSpan]::FromSeconds(2), [Threading.CancellationToken]::None))
Assert-That ($e -and $e.Message -match 'timed out') 'sign-in: no redirect within the timeout fails cleanly'

Write-Host 'G3. Drive metadata for picked files only'
$fake.Files['1PickedDocAAAAAA'] = [Tuple[int, string]]::new(200, '{"id":"1PickedDocAAAAAA","name":"Watchdog test plan","mimeType":"application/vnd.google-apps.document","modifiedTime":"2026-11-20T10:00:00.000Z","webViewLink":"https://docs.google.com/document/d/1PickedDocAAAAAA/edit","trashed":false}')
$fake.Files['1PickedCsvBBBBBB'] = [Tuple[int, string]]::new(200, '{"id":"1PickedCsvBBBBBB","name":"Q4 synthetic budget.csv","mimeType":"text/csv","modifiedTime":"2026-11-21T10:00:00.000Z","webViewLink":"https://drive.google.com/file/d/1PickedCsvBBBBBB/view","trashed":false}')
$fake.Files['1TrashedCCCCCCCC'] = [Tuple[int, string]]::new(200, '{"id":"1TrashedCCCCCCCC","name":"Old draft","mimeType":"application/vnd.google-apps.document","webViewLink":"https://docs.google.com/document/d/1TrashedCCCCCCCC/edit","trashed":true}')
$fake.Files['1NotPickedDDDDDD'] = [Tuple[int, string]]::new(200, '{"id":"1NotPickedDDDDDD","name":"Not picked","mimeType":"text/plain","webViewLink":"https://drive.google.com/file/d/1NotPickedDDDDDD/view"}')
$drivePath = Join-Path $work 'drive-picked.json'
$drive = [Watchdog.DriveIndex]::new($drivePath, $auth, $cfg.DriveBase); $drive.Log = $log
function New-Pick($id, $name, $mime) { $p = [Watchdog.PickedFile]::new(); $p.Id = $id; $p.Name = $name; $p.MimeType = $mime; $p }
$picks = [Collections.Generic.List[Watchdog.PickedFile]]::new()
foreach ($x in @(@('1PickedDocAAAAAA', 'Watchdog test plan', 'application/vnd.google-apps.document'), @('1PickedCsvBBBBBB', 'Q4 synthetic budget.csv', 'text/csv'), @('1TrashedCCCCCCCC', 'Old draft', 'application/vnd.google-apps.document'), @('1GoneEEEEEEEEEEE', 'Unshared', 'text/plain'), @('1FolderFFFFFFFFF', 'A folder', 'application/vnd.google-apps.folder'), @('bad id', 'x', 'text/plain'))) { $picks.Add((New-Pick @x)) }
$added = $drive.AddPicked($picks)
Assert-That ($added -eq 4) 'picked: files accepted; folders and malformed ids refused' "added=$added"
$n = $drive.RefreshAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
Assert-That ($n -eq 2 -and $drive.Count -eq 2) 'refresh: picked files read; trashed and no-longer-accessible (404) ones drop out' "ok=$n count=$($drive.Count)"
$reqs = @($fake.Requests.ToArray() | Where-Object { $_ -match '^GET /drive/' })
Assert-That (-not ($reqs | Where-Object { $_ -match 'NotPicked' })) 'refresh: an unpicked file is never requested'
Assert-That (-not ($reqs | Where-Object { $_ -notmatch '^GET /drive/v3/files/[A-Za-z0-9_-]+\?fields=' })) 'refresh: only files.get by id, no listing or search of Drive' ($reqs -join ' / ')
Assert-That (-not ($reqs | Where-Object { $_ -match 'alt=media|export' })) 'refresh: no file content is downloaded'
$fake.FailNextDriveWith401 = 1
$n = $drive.RefreshAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
Assert-That ($n -eq 2) 'refresh: an expired access token is renewed once and the call retried'
$ix = $drive.ToIndexed()
$doc = $ix | Where-Object { $_.Name -eq 'Watchdog test plan.gdoc' }
Assert-That ($doc -and $doc.Path -eq 'https://docs.google.com/document/d/1PickedDocAAAAAA/edit' -and $doc.Source -eq 'drive') 'index entry: Google Doc named "<title>.gdoc", opens its https link'
$drive2 = [Watchdog.DriveIndex]::new($drivePath, $auth, $cfg.DriveBase)
Assert-That ($drive2.Count -eq 2) 'picked list survives a restart (ids and names only)'
Assert-That (-not ((Get-Content $drivePath -Raw) -match 'at-|rt-|token')) 'picked list holds no tokens'

Write-Host 'G4. File cards and search'
$root = Join-Path $work 'local'; New-Item -ItemType Directory -Force $root | Out-Null
Set-Content "$root\Local notes.md" 'x'
$fi = [Watchdog.FileIndex]::new((Join-Path $work 'index.json'), [string[]]@($root)); $fi.Log = $log; $fi.Start($false)
$fi.SetExternal('drive', $drive.ToIndexed())
$hits = $fi.Search('Watchdog test plan', 3, (Get-Date))
Assert-That ($hits.Count -ge 1 -and $hits[0].File.Source -eq 'drive' -and $hits[0].File.Path.StartsWith('https://')) 'search: "Watchdog test plan" finds the picked Drive doc (not checked on disk)'
$hits = $fi.Search('Q4 synthetic budget', 3, (Get-Date))
Assert-That ($hits.Count -ge 1 -and $hits[0].File.Name -eq 'Q4 synthetic budget.csv') 'search: a picked non-Google file keeps its own name and extension'
$hits = $fi.Search('docs google com document edit', 3, (Get-Date))
Assert-That (-not ($hits | Where-Object { $_.File.Source -eq 'drive' })) 'search: the link itself is not searchable text'
$det = [Watchdog.ImplicitFileRefs]::new()
$r = @($det.Detect("Let's go through the Watchdog test plan first.", $fi.Snapshot(), $null))
Assert-That ($r.Count -eq 1 -and $r[0].Status -eq 'match' -and $r[0].Files[0].Source -eq 'drive') 'implicit references (when on): an exact Drive title is offered too'
Assert-That ($fi.Count -eq 1) 'the local index count is unchanged (Drive entries are separate)'
$fi.SetExternal('drive', [Watchdog.IndexedFile[]]@())
Assert-That (-not ($fi.Search('Watchdog test plan', 3, (Get-Date)) | Where-Object { $_.File.Source -eq 'drive' })) 'disconnect: Drive entries leave the index'
$fi.Dispose()

Write-Host 'G5. Bridge endpoints'
$static = Join-Path $work 'static'; New-Item -ItemType Directory -Force $static | Out-Null; Set-Content "$static\index.html" '<!doctype html><title>t</title>'
$port = Get-Random -Minimum 47900 -Maximum 48100
$br = [Watchdog.CompanionBridge]::new($port, $static); $br.Log = $log
$br.OnDrivePicked = [TestSink]::DrivePicked($drive)
$br.Start()
$base = "http://127.0.0.1:$port"; $origin = "http://localhost:$port"
$r = Invoke-WebRequest "$base/" -SkipHttpErrorCheck
Assert-That ("$($r.Headers['Content-Security-Policy'])" -notmatch 'apis.google.com' -and "$($r.Headers['Cross-Origin-Opener-Policy'])" -eq 'same-origin') 'bridge: with Drive off, the page policy is unchanged (no Google hosts)'
$pr = Invoke-WebRequest "$base/api/pair" -Method POST -Headers @{ Origin = $origin } -ContentType 'application/json' -Body (@{ code = $br.PairCode } | ConvertTo-Json) -SkipHttpErrorCheck
$auth_h = @{ Authorization = 'Bearer ' + ($pr.Content | ConvertFrom-Json).token; Origin = $origin }
$r = Invoke-WebRequest "$base/api/drive-config" -Headers $auth_h -SkipHttpErrorCheck
Assert-That ((($r.Content | ConvertFrom-Json).enabled) -eq $false) 'bridge: Drive config says disabled while off'
$r = Invoke-WebRequest "$base/api/drive-picked" -Method POST -Headers $auth_h -ContentType 'application/json' -Body '{"files":[]}' -SkipHttpErrorCheck
Assert-That ($r.StatusCode -eq 404) 'bridge: picked files are refused while Drive is off'
$br.DriveConfig = [TestSink]::Const($cfg)
$r = Invoke-WebRequest "$base/" -SkipHttpErrorCheck
Assert-That ("$($r.Headers['Content-Security-Policy'])" -match 'https://apis.google.com' -and "$($r.Headers['Cross-Origin-Opener-Policy'])" -eq 'same-origin-allow-popups') 'bridge: with Drive on, the page may load the Picker and its sign-in popup'
$r = Invoke-WebRequest "$base/api/drive-config" -Headers @{ Origin = $origin } -SkipHttpErrorCheck
Assert-That ($r.StatusCode -eq 401) 'bridge: Drive config needs pairing'
$r = Invoke-WebRequest "$base/api/drive-config" -Headers $auth_h -SkipHttpErrorCheck
$dc = $r.Content | ConvertFrom-Json
Assert-That ($dc.enabled -and $dc.webClientId -eq 'web.apps.googleusercontent.com' -and $dc.appId -eq '123456789012' -and $dc.scope -eq 'https://www.googleapis.com/auth/drive.file') 'bridge: the page gets the Picker settings (web client, API key, project number)'
Assert-That ($r.Content -notmatch 'not-confidential|desktop\.apps|rt-1|at-') 'bridge: never the Desktop client secret or any token'
$body = @{ files = @(@{ id = '1NewPickGGGGGGGG'; name = 'Synthetic agenda'; mimeType = 'application/vnd.google-apps.document' }, @{ id = '1FolderHHHHHHHHH'; name = 'F'; mimeType = 'application/vnd.google-apps.folder' }) } | ConvertTo-Json -Depth 4
$r = Invoke-WebRequest "$base/api/drive-picked" -Method POST -Headers $auth_h -ContentType 'application/json' -Body $body -SkipHttpErrorCheck
Assert-That ($r.StatusCode -eq 200 -and ($r.Content | ConvertFrom-Json).added -eq 1) 'bridge: picked files reach the Drive list (folders dropped)' $r.Content
$br.Dispose()

Write-Host 'G6. Disconnect and expired sign-in'
$e = Wait-Task ($auth.DisconnectAsync())
Assert-That ($null -eq $e -and $fake.Revoked -and -not $auth.Connected -and -not (Test-Path $store.Path)) 'disconnect: revoked at Google and the local token deleted'
$e = Wait-Task ($auth.AccessTokenAsync())
Assert-That ($e -and $e.NeedsReconnect) 'after disconnect: Drive calls ask for a reconnect'
$store3 = [Watchdog.TokenStore]::new((Join-Path $work 't3.bin')); $store3.Save('rt-1')
$auth3 = [Watchdog.GoogleAuth]::new($cfg, $store3)
$e = Wait-Task ($auth3.AccessTokenAsync())
Assert-That ($e -and $e.NeedsReconnect -and -not (Test-Path $store3.Path)) 'revoked or expired grant (invalid_grant, e.g. the 7-day Testing limit): token deleted, reconnect asked'

$fake.Dispose()
Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
Complete-Tests 'google-drive'
