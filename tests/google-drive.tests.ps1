# Phase 2 milestone 1 (Google Drive, read-only discovery of picked files), candidate: Google's desktop Picker flow
# with one Desktop OAuth client (consent + file selection in the browser, picked ids on the loopback redirect).
# Against a local fake of Google's OAuth and Drive endpoints (tests\FakeGoogle.cs). No network beyond 127.0.0.1,
# no Google account, no real files. Run: pwsh -NoProfile -File tests\google-drive.tests.ps1
$ExtraTestSources = @(Join-Path $PSScriptRoot 'FakeGoogle.cs')
. (Join-Path $PSScriptRoot '_core.ps1')

$work = Join-Path $PSScriptRoot ".work\gdrive-$PID"
Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $work | Out-Null
$log = [TestSink]::Log
function Wait-Task($t) { try { [void]$t.GetAwaiter().GetResult(); $null } catch { $_.Exception.InnerException ?? $_.Exception } }
function Invoke-Pick($a) { $t = $a.ConnectAsync($fake.Browser, [TimeSpan]::FromSeconds(20), [Threading.CancellationToken]::None); try { @{ R = $t.GetAwaiter().GetResult(); E = $null } } catch { @{ R = $null; E = ($_.Exception.InnerException ?? $_.Exception) } } }

$fake = [FakeGoogle]::new()
$cfgJson = @{ clientId = 'desktop.apps.googleusercontent.com'; clientSecret = 'not-confidential'
    authEndpoint = "$($fake.Base)/auth"; tokenEndpoint = "$($fake.Base)/token"; revokeEndpoint = "$($fake.Base)/revoke"; driveBase = "$($fake.Base)/drive/v3/" } | ConvertTo-Json
$cfgPath = Join-Path $work 'google-oauth.local.json'; Set-Content $cfgPath $cfgJson
$err = $null
$cfg = [Watchdog.GoogleConfig]::Load($cfgPath, [ref]$err)

Write-Host 'G1. Configuration: one Desktop client, nothing else'
Assert-That ($null -ne $cfg -and -not $err) 'config: a Desktop client id is all that is needed (no Web client, API key or project number)'
Set-Content (Join-Path $work 'partial.json') '{"clientSecret":"x"}'
$c2 = [Watchdog.GoogleConfig]::Load((Join-Path $work 'partial.json'), [ref]$err)
Assert-That ($null -eq $c2 -and $err -match 'clientId') 'config: no client id, Drive stays off' $err
$c3 = [Watchdog.GoogleConfig]::Load((Join-Path $work 'nope.json'), [ref]$err)
Assert-That ($null -eq $c3 -and $err -match 'not found') 'config: no file, Drive stays off'

Write-Host 'G2. Consent + Picker in one browser flow (loopback + PKCE)'
$v = [Watchdog.Pkce]::NewVerifier()
Assert-That ($v.Length -ge 43 -and $v.Length -le 128 -and $v -match '^[A-Za-z0-9_-]+$') 'PKCE: verifier is 43-128 URL-safe characters'
Assert-That ([Watchdog.Pkce]::Challenge('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk') -eq 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM') 'PKCE: S256 challenge matches the RFC 7636 test vector'
$store = [Watchdog.TokenStore]::new((Join-Path $work 'google-token.bin'))
$auth = [Watchdog.GoogleAuth]::new($cfg, $store); $auth.Log = $log
$fake.PickedIds = '1PickedDocAAAAAA,1PickedCsvBBBBBB,1TrashedCCCCCCCC,1GoneEEEEEEEEEEE,bad id!,,1PickedDocAAAAAA'
$x = Invoke-Pick $auth
Assert-That ($null -eq $x.E) 'pick: consent + selection redirect handled, code exchanged with the PKCE verifier' "$($x.E)"
Assert-That ($x.R.FileIds.Count -eq 4 -and ($x.R.FileIds -join ',') -eq '1PickedDocAAAAAA,1PickedCsvBBBBBB,1TrashedCCCCCCCC,1GoneEEEEEEEEEEE') 'pick: several files come back from picked_file_ids, in order, de-duplicated' ($x.R.FileIds -join ',')
Assert-That ($x.R.Malformed -eq 1) 'pick: a malformed id is ignored and counted; empty entries are skipped' "malformed=$($x.R.Malformed)"
$u = [Uri]$fake.LastAuthUrl
$q = @{}; foreach ($kv in $u.Query.TrimStart('?').Split('&')) { $k, $val = $kv.Split('=', 2); $q[[Uri]::UnescapeDataString($k)] = [Uri]::UnescapeDataString($val) }
Assert-That ($q.trigger_onepick -eq 'true' -and $q.prompt -eq 'consent') 'auth URL: Google desktop Picker parameters (trigger_onepick=true, prompt=consent)'
Assert-That ($q.allow_multiple -eq 'true' -and -not $q.ContainsKey('allow_folder_selection')) 'auth URL: multiple files allowed, folder selection not offered'
Assert-That ($q.scope -eq 'https://www.googleapis.com/auth/drive.file' -and -not $q.ContainsKey('include_granted_scopes')) 'auth URL: only drive.file, nothing combined with it' $q.scope
Assert-That ($q.code_challenge_method -eq 'S256' -and $q.code_challenge.Length -ge 43 -and $q.state.Length -ge 20 -and $q.access_type -eq 'offline') 'auth URL: S256 challenge, random state, offline access'
Assert-That ($q.redirect_uri -match '^http://127\.0\.0\.1:\d+$') 'auth URL: loopback redirect on 127.0.0.1 with a random port' $q.redirect_uri
Assert-That ($auth.Connected -and $store.Load() -eq 'rt-1') 'pick: refresh token stored'
$raw = [IO.File]::ReadAllBytes($store.Path)
Assert-That (-not ([Text.Encoding]::UTF8.GetString($raw) -match 'rt-1')) 'storage: the refresh token is encrypted on disk (DPAPI), not plain text'
Assert-That (-not ([TestSink]::Lines | Where-Object { $_ -match 'rt-1|at-1|good-code|not-confidential|1PickedDoc' })) 'logs: no token, code, client secret or file id is logged'
$tok = $auth.AccessTokenAsync().GetAwaiter().GetResult()
Assert-That ($tok -eq 'at-1') 'access token from the exchange is reused while valid'

$auth2 = [Watchdog.GoogleAuth]::new($cfg, [Watchdog.TokenStore]::new((Join-Path $work 't2.bin')))
$fake.BrowserState = 'tampered'
$x = Invoke-Pick $auth2
Assert-That ($x.E -and $x.E.Message -match 'state mismatch' -and -not $auth2.Connected) 'invalid state: refused, nothing stored, picked ids not used' "$($x.E)"
$fake.BrowserState = $null; $fake.BrowserError = 'access_denied'
$x = Invoke-Pick $auth2
Assert-That ($x.E -and $x.E.Message -match 'cancelled' -and -not $auth2.Connected) 'cancel (consent or Picker): reported as cancelled, nothing stored' "$($x.E)"
$fake.BrowserError = $null; $fake.PickedIds = $null
$x = Invoke-Pick $auth2
Assert-That ($null -eq $x.E -and $x.R.FileIds.Count -eq 0 -and $auth2.Connected) 'no files picked: connected, nothing added'
$auth2.DisconnectAsync().GetAwaiter().GetResult() | Out-Null; $fake.Revoked = $false
$fake.GrantedScope = 'https://www.googleapis.com/auth/drive.file https://www.googleapis.com/auth/drive'; $fake.PickedIds = '1PickedDocAAAAAA'
$x = Invoke-Pick $auth2
Assert-That ($x.E -and $x.E.Message -match 'more than drive.file' -and -not $auth2.Connected -and $fake.Revoked) 'unexpected scopes: a grant broader than drive.file is refused and revoked' "$($x.E)"
$fake.GrantedScope = 'https://www.googleapis.com/auth/drive.file'; $fake.Revoked = $false
$e = Wait-Task ($auth2.ConnectAsync([Action[string]] { param($x) }, [TimeSpan]::FromSeconds(2), [Threading.CancellationToken]::None))
Assert-That ($e -and $e.Message -match 'timed out') 'no redirect within the timeout (browser closed): fails cleanly'
Write-Host 'G3. Drive metadata for picked files only'
$fake.Files['1PickedDocAAAAAA'] = [Tuple[int, string]]::new(200, '{"id":"1PickedDocAAAAAA","name":"Watchdog test plan","mimeType":"application/vnd.google-apps.document","modifiedTime":"2026-11-20T10:00:00.000Z","webViewLink":"https://docs.google.com/document/d/1PickedDocAAAAAA/edit","trashed":false}')
$fake.Files['1PickedCsvBBBBBB'] = [Tuple[int, string]]::new(200, '{"id":"1PickedCsvBBBBBB","name":"Q4 synthetic budget.csv","mimeType":"text/csv","modifiedTime":"2026-11-21T10:00:00.000Z","webViewLink":"https://drive.google.com/file/d/1PickedCsvBBBBBB/view","trashed":false}')
$fake.Files['1TrashedCCCCCCCC'] = [Tuple[int, string]]::new(200, '{"id":"1TrashedCCCCCCCC","name":"Old draft","mimeType":"application/vnd.google-apps.document","webViewLink":"https://docs.google.com/document/d/1TrashedCCCCCCCC/edit","trashed":true}')
$fake.Files['1NotPickedDDDDDD'] = [Tuple[int, string]]::new(200, '{"id":"1NotPickedDDDDDD","name":"Not picked","mimeType":"text/plain","webViewLink":"https://drive.google.com/file/d/1NotPickedDDDDDD/view"}')
$fake.Files['1FolderFFFFFFFFF'] = [Tuple[int, string]]::new(200, '{"id":"1FolderFFFFFFFFF","name":"A folder","mimeType":"application/vnd.google-apps.folder","webViewLink":"https://drive.google.com/drive/folders/1FolderFFFFFFFFF"}')
$fake.Files['1LaterGGGGGGGGGG'] = [Tuple[int, string]]::new(200, '{"id":"1LaterGGGGGGGGGG","name":"Synthetic agenda","mimeType":"application/vnd.google-apps.document","webViewLink":"https://docs.google.com/document/d/1LaterGGGGGGGGGG/edit"}')
$drivePath = Join-Path $work 'drive-picked.json'
$drive = [Watchdog.DriveIndex]::new($drivePath, $auth, $cfg.DriveBase); $drive.Log = $log
$added = $drive.AddPickedIds([string[]]@('1PickedDocAAAAAA', '1PickedCsvBBBBBB', '1TrashedCCCCCCCC', '1GoneEEEEEEEEEEE', '1FolderFFFFFFFFF'))
Assert-That ($added -eq 5) 'picked ids from the redirect are kept (names and types come with the refresh)' "added=$added"
$n = $drive.RefreshAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
Assert-That ($n -eq 2 -and $drive.Count -eq 2) 'refresh: picked files read; trashed, folder and no-longer-accessible (404) ones drop out' "ok=$n count=$($drive.Count)"
$reqs = @($fake.Requests.ToArray() | Where-Object { $_ -match '^GET /drive/' })
Assert-That (-not ($reqs | Where-Object { $_ -match 'NotPicked' })) 'refresh: an unpicked file is never requested'
Assert-That (-not ($reqs | Where-Object { $_ -notmatch '^GET /drive/v3/files/[A-Za-z0-9_-]+\?fields=' -and $_ -notmatch '^GET /drive/v3/about\?fields=user%28permissionId%29 ' })) 'refresh: only files.get by id (plus the account check), no listing or search of Drive' ($reqs -join ' / ')
Assert-That (-not ($reqs | Where-Object { $_ -match 'alt=media|export' })) 'refresh: no file content is downloaded'
$fake.FailNextDriveWith401 = 1
$n = $drive.RefreshAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
Assert-That ($n -eq 2) 'token refresh: an expired access token is renewed with the refresh token and the call retried'
$ix = $drive.ToIndexed()
$doc = $ix | Where-Object { $_.Name -eq 'Watchdog test plan.gdoc' }
Assert-That ($doc -and $doc.Path -eq 'https://docs.google.com/document/d/1PickedDocAAAAAA/edit' -and $doc.Source -eq 'drive') 'index entry: Google Doc named "<title>.gdoc", opens its https link'

# Repeated authorization: "Choose Google Drive files..." again adds more files; the new refresh token replaces the old.
$fake.PickedIds = '1LaterGGGGGGGGGG'
$x = Invoke-Pick $auth
Assert-That ($null -eq $x.E -and $store.Load() -ne 'rt-1' -and $store.Load() -match '^rt-\d+$') 'repeat: a second pick stores the newly issued refresh token' "$($x.E)"
[void]$drive.AddPickedIds($x.R.FileIds)
$n = $drive.RefreshAsync([Threading.CancellationToken]::None).GetAwaiter().GetResult()
Assert-That ($drive.Count -eq 3 -and $n -eq 3) 'repeat: earlier picks are kept and the new file is added' "count=$($drive.Count) ok=$n"
$drive2 = [Watchdog.DriveIndex]::new($drivePath, $auth, $cfg.DriveBase)
Assert-That ($drive2.Count -eq 3) 'picked list survives a restart (ids and names only)'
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

Write-Host 'G5. No browser-side Google pieces'
$static = Join-Path $work 'static'; New-Item -ItemType Directory -Force $static | Out-Null; Set-Content "$static\index.html" '<!doctype html><title>t</title>'
$port = Get-Random -Minimum 47900 -Maximum 48100
$br = [Watchdog.CompanionBridge]::new($port, $static); $br.Log = $log; $br.Start()
$base = "http://127.0.0.1:$port"; $origin = "http://localhost:$port"
$r = Invoke-WebRequest "$base/" -SkipHttpErrorCheck
Assert-That ("$($r.Headers['Content-Security-Policy'])" -notmatch 'apis.google.com|accounts.google.com|docs.google.com' -and "$($r.Headers['Cross-Origin-Opener-Policy'])" -eq 'same-origin') 'companion page: no Picker, Identity Services or Google frame exceptions; COOP unchanged'
$pr = Invoke-WebRequest "$base/api/pair" -Method POST -Headers @{ Origin = $origin } -ContentType 'application/json' -Body (@{ code = $br.PairCode } | ConvertTo-Json) -SkipHttpErrorCheck
$auth_h = @{ Authorization = 'Bearer ' + ($pr.Content | ConvertFrom-Json).token; Origin = $origin }
$dc = Invoke-WebRequest "$base/api/drive-config" -Headers $auth_h -SkipHttpErrorCheck
Assert-That ($dc.StatusCode -ne 200 -and $dc.Content -notmatch 'clientId|apiKey|apps.googleusercontent') 'bridge: no Drive config endpoint (nothing for a browser to fetch)' "$($dc.StatusCode) $($dc.Content)"
Assert-That ((Invoke-WebRequest "$base/api/drive-picked" -Method POST -Headers $auth_h -ContentType 'application/json' -Body '{"files":[]}' -SkipHttpErrorCheck).StatusCode -eq 404) 'bridge: no way for a page to add Drive files'
$br.Dispose()
$companionSrc = (Get-ChildItem (Join-Path (Split-Path $PSScriptRoot -Parent) 'companion\src') -Filter *.js | ForEach-Object { Get-Content $_.FullName -Raw }) -join "`n"
Assert-That (-not ($companionSrc -match 'gsi/client|google\.picker|apis\.google\.com/js/api|drive\.file')) 'companion source: no Google Identity Services, Picker script or Drive scope'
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
