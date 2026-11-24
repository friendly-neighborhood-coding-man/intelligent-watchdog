# Deterministic tests for the Trial V0.1 core: file index, intent policy, fallback classifier,
# transcript export, synthetic fixture parsing and the loopback bridge. No network beyond 127.0.0.1.
# Run: pwsh -NoProfile -File tests\trial-core.tests.ps1
. (Join-Path $PSScriptRoot '_core.ps1')

$work = Join-Path $PSScriptRoot ".work\core-$PID"
Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $work | Out-Null
$log = [TestSink]::Log
$logLines = [TestSink]::Lines

function New-Fixture([string]$path, [string]$text = 'x', [datetime]$when = (Get-Date)) {
    New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null
    Set-Content -LiteralPath $path -Value $text -NoNewline
    (Get-Item -LiteralPath $path).LastWriteTime = $when
}

# ------------------------------------------------------------------ C. file index
Write-Host 'C. Local file index'
$rootA = Join-Path $work 'A'; $rootB = Join-Path $work 'B'
$now = Get-Date
$lastFriday = $now.Date.AddDays(-((([int]$now.DayOfWeek) - 5 + 7) % 7)); if ($lastFriday -eq $now.Date) { $lastFriday = $lastFriday }
New-Fixture "$rootA\Finance\Q3 Budget Report.xlsx" 'q3' $now.AddDays(-20)
New-Fixture "$rootA\Finance\Q2 Budget Report.xlsx" 'q2' $now.AddDays(-90)
New-Fixture "$rootA\Finance\Q3_FinancialReport_final.pdf" 'q3fin' $now.AddDays(-10)
New-Fixture "$rootA\Decks\Client kickoff.pptx" 'deck' $lastFriday.AddHours(15)
New-Fixture "$rootA\Decks\Old roadmap.pptx" 'old' $now.AddDays(-60)
New-Fixture "$rootA\Notes\team-offsite-agenda.docx" 'agenda' $now.AddDays(-3)
New-Fixture "$rootA\Notes\~`$team-offsite-agenda.docx" 'lock' $now
New-Fixture "$rootA\node_modules\junk\budget.xlsx" 'junk' $now
New-Item -ItemType Directory -Force $rootB | Out-Null
$store = Join-Path $work 'index.json'

$ix = [Watchdog.FileIndex]::new($store, [string[]]@($rootA, $rootB)); $ix.Log = $log
$sw = [Diagnostics.Stopwatch]::StartNew(); $ix.Start($true); $initMs = $sw.ElapsedMilliseconds
Assert-That ($ix.Count -eq 6) 'initial discovery skips lock files and node_modules' "count=$($ix.Count)"
$q3 = $ix.Search('Q3 budget report', 3, $now)
Assert-That ($q3.Count -ge 1 -and $q3[0].File.Name -eq 'Q3 Budget Report.xlsx') 'search: "Q3 budget report" ranks the Q3 file first' ($q3 | % { $_.File.Name })
$fin = $ix.Search('Q3 financial report', 3, $now)
Assert-That ($fin.Count -ge 1 -and $fin[0].File.Name -eq 'Q3_FinancialReport_final.pdf') 'search: "Q3 financial report" matches snake/camel-case file name' ($fin | % { $_.File.Name })
$third = $ix.Search('third quarter budget', 3, $now)
Assert-That ($third.Count -ge 1 -and $third[0].File.Name -eq 'Q3 Budget Report.xlsx') 'search: "third quarter" maps to Q3'
$fri = $ix.Search('presentation from Friday', 3, $now)
Assert-That ($fri.Count -ge 1 -and $fri[0].File.Name -eq 'Client kickoff.pptx') 'search: "presentation from Friday" uses type synonym + weekday metadata' ($fri | % { "$($_.File.Name)=$($_.Score)" })
$sheet = $ix.Search('budget spreadsheet', 3, $now)
Assert-That ($sheet.Count -ge 2 -and $sheet[0].File.Name -like 'Q3 Budget*') 'search: "budget spreadsheet" prefers the newer budget sheet' ($sheet | % { $_.File.Name })
$none = $ix.Search('holiday photos', 3, $now)
Assert-That ($none.Count -eq 0) 'search: unrelated query returns nothing'
$ms = Measure-Command { 1..50 | % { [void]$ix.Search('Q3 budget report', 3, $now) } }
$searchMs = [math]::Round($ms.TotalMilliseconds / 50, 2)

$id = $ix.ByPath("$rootA\Finance\Q3 Budget Report.xlsx").Id
# new file
New-Fixture "$rootA\Finance\Vendor contract 2026.docx" 'c'
Assert-That (Wait-Until { $ix.ByPath("$rootA\Finance\Vendor contract 2026.docx") -ne $null }) 'watcher: new file is indexed'
# rename
Rename-Item "$rootA\Finance\Q3 Budget Report.xlsx" 'Q3 Budget Report v2.xlsx'
Assert-That (Wait-Until { $f = $ix.ByPath("$rootA\Finance\Q3 Budget Report v2.xlsx"); $f -ne $null -and $f.Id -eq $id }) 'watcher: rename keeps the id'
Assert-That ($ix.ByPath("$rootA\Finance\Q3 Budget Report.xlsx") -eq $null) 'watcher: old name is gone after rename'
# move within the same root
New-Item -ItemType Directory -Force "$rootA\Archive" | Out-Null
Move-Item "$rootA\Finance\Q3 Budget Report v2.xlsx" "$rootA\Archive\"
Assert-That (Wait-Until { $f = $ix.ByPath("$rootA\Archive\Q3 Budget Report v2.xlsx"); $f -ne $null -and $f.Id -eq $id }) 'watcher: move between folders keeps the id'
# move to the other watched root
Move-Item "$rootA\Archive\Q3 Budget Report v2.xlsx" "$rootB\"
Assert-That (Wait-Until { $f = $ix.ByPath("$rootB\Q3 Budget Report v2.xlsx"); $f -ne $null -and $f.Id -eq $id }) 'watcher: move to another watched root keeps the id'
$found = $ix.Search('Q3 budget report', 1, $now)
Assert-That ($found.Count -eq 1 -and $found[0].File.Path -eq "$rootB\Q3 Budget Report v2.xlsx") 'search finds the moved file at its new location without a rebuild'
# folder rename
Rename-Item "$rootA\Decks" 'Presentations'
Assert-That (Wait-Until { $ix.ByPath("$rootA\Presentations\Client kickoff.pptx") -ne $null }) 'watcher: folder rename updates contained paths'
# delete + recreate
$agendaId = $ix.ByPath("$rootA\Notes\team-offsite-agenda.docx").Id
Remove-Item "$rootA\Notes\team-offsite-agenda.docx"
Assert-That (Wait-Until { $ix.ByPath("$rootA\Notes\team-offsite-agenda.docx") -eq $null }) 'watcher: delete removes the file'
New-Fixture "$rootA\Notes\team-offsite-agenda.docx" 'agenda, new content' $now
Assert-That (Wait-Until { $ix.ByPath("$rootA\Notes\team-offsite-agenda.docx") -ne $null }) 'watcher: recreated file is indexed again'
# duplicate events are harmless
$before = $ix.Count
1..5 | % { (Get-Item "$rootA\Finance\Vendor contract 2026.docx").LastWriteTime = (Get-Date) }
Start-Sleep -Milliseconds 400
Assert-That ($ix.Count -eq $before) 'watcher: repeated change events do not duplicate entries'
# missing target: delete behind the watcher's back (no event processing) -> search must not show it
$ix.Dispose()
Remove-Item "$rootA\Presentations\Old roadmap.pptx"
$ix2 = [Watchdog.FileIndex]::new($store, [string[]]@($rootA, $rootB)); $ix2.Log = $log
# Search before reconcile: load only (Start would reconcile). Use reflection-free path: Start(false) reconciles, so test the stale guard first.
$ix2.Start($false)
Assert-That ($ix2.ByPath("$rootB\Q3 Budget Report v2.xlsx").Id -eq $id) 'restart: persisted index reloads with the same ids'
Assert-That ($ix2.ByPath("$rootA\Presentations\Old roadmap.pptx") -eq $null) 'restart: reconciliation drops files deleted while not running'
# moved while not running: reconciliation keeps the id
Move-Item "$rootB\Q3 Budget Report v2.xlsx" "$rootA\Finance\"
$ix2.Reconcile()
Assert-That ($ix2.ByPath("$rootA\Finance\Q3 Budget Report v2.xlsx").Id -eq $id) 'reconcile: file moved while offline keeps its id'
# stale guard: file vanishes, search skips it
Remove-Item "$rootA\Finance\Q2 Budget Report.xlsx"
$r = $ix2.Search('Q2 budget report', 3, $now)
Assert-That (-not ($r | ? { $_.File.Name -eq 'Q2 Budget Report.xlsx' })) 'search: missing target file is never returned'
$ix2.Dispose()
$err = $null
Assert-That ([Watchdog.FileIndex]::ValidateRoot('C:\', [ref]$err) -eq $null) 'scope: a drive root is refused'
Assert-That ([Watchdog.FileIndex]::ValidateRoot($env:WINDIR, [ref]$err) -eq $null) 'scope: the Windows folder is refused'
Assert-That ([Watchdog.FileIndex]::ValidateRoot($env:LOCALAPPDATA, [ref]$err) -eq $null) 'scope: AppData is refused'
$json = Get-Content $store -Raw
Assert-That ($json -notmatch 'agenda, new content' -and $json -notmatch '"q3"') 'index stores metadata only, never file contents'

# ------------------------------------------------------------------ B. intents (policy + fallback + parser)
Write-Host 'B. Intent classification policy'
$cases = @(
    @{ t = 'Good morning, everyone.'; a = 'NO_ACTION' },
    @{ t = "Let's review last quarter's performance."; a = 'NO_ACTION' },
    @{ t = 'Could you pull up the Q3 budget report?'; a = 'LOCAL_FILE_SEARCH'; q = 'q3 budget report' },
    @{ t = 'Where did I save the presentation from Friday?'; a = 'LOCAL_FILE_SEARCH'; q = 'presentation from friday' },
    @{ t = 'Can we find the latest IEA electricity forecast?'; a = 'WEB_SEARCH'; q = 'iea electricity forecast' },
    @{ t = "Thank you, let's move to the next slide."; a = 'NO_ACTION' },
    @{ t = 'The report was really well received by the board.'; a = 'NO_ACTION' },
    @{ t = 'I think the budget looks fine overall.'; a = 'NO_ACTION' },
    @{ t = 'Thanks. While you do that, where did I save the presentation from Friday?'; a = 'LOCAL_FILE_SEARCH'; q = 'presentation from friday' },
    @{ t = 'We should open a new office next year.'; a = 'NO_ACTION' }
)
foreach ($c in $cases) {
    $i = [Watchdog.RuleClassifier]::Classify($c.t)
    $ok = $i.Action -eq $c.a
    if ($ok -and $c.q) { $ok = ($i.Query.ToLower() -replace '[^a-z0-9 ]', '') -like "*$($c.q.Split(' ')[0])*" }
    Assert-That $ok "fallback: '$($c.t)' -> $($c.a)" "got $($i.Action) '$($i.Query)'"
    Assert-That ($i.Source -eq 'rules_fallback') "fallback result is labelled rules_fallback ($($c.a))"
}

$p = [Watchdog.IntentPolicy]::new()
$t0 = Get-Date
function New-Intent($a, $q, $id, $src = 'on_device') { $i = [Watchdog.Intent]::new(); $i.Action = $a; $i.Query = $q; $i.EventId = $id; $i.Source = $src; $i }
$d = $p.Evaluate((New-Intent 'LOCAL_FILE_SEARCH' 'Q3 budget report' 1), 'Could you pull up the Q3 budget report?', $t0)
Assert-That ($d.Allowed) 'policy: explicit file request is allowed' $d.ToString()
$d = $p.Evaluate((New-Intent 'LOCAL_FILE_SEARCH' 'Q3 budget report' 1), 'Could you pull up the Q3 budget report?', $t0.AddSeconds(1))
Assert-That (-not $d.Allowed -and $d.Reason -eq 'duplicate_event') 'policy: the same transcript event is processed once'
$d = $p.Evaluate((New-Intent 'LOCAL_FILE_SEARCH' 'Q3 budget report' 2), 'Can you pull up the Q3 budget report again?', $t0.AddSeconds(30))
Assert-That (-not $d.Allowed -and $d.Reason -eq 'duplicate_query') 'policy: a repeated request within 3 minutes is suppressed'
$d = $p.Evaluate((New-Intent 'LOCAL_FILE_SEARCH' 'vendor contract' 3), 'And can you open the vendor contract?', $t0.AddSeconds(5))
Assert-That (-not $d.Allowed -and $d.Reason -eq 'cooldown') 'policy: cooldown between file lookups'
$d = $p.Evaluate((New-Intent 'LOCAL_FILE_SEARCH' 'board report' 4), 'The board report was well received.', $t0.AddSeconds(60))
Assert-That (-not $d.Allowed -and $d.Reason -eq 'no_request_cue') 'policy: a passing mention of a report is not a request (model said file, policy says no)'
$d = $p.Evaluate((New-Intent 'LOCAL_FILE_SEARCH' 'salary spreadsheet' 5), 'Could you pull up the Q3 budget report?', $t0.AddSeconds(90))
Assert-That (-not $d.Allowed -and $d.Reason -eq 'query_not_in_transcript') 'policy: a query that was not said is rejected'
$d = $p.Evaluate((New-Intent 'LOCAL_FILE_SEARCH' 'IEA electricity forecast' 51), 'Can we find the latest IEA electricity forecast?', $t0.AddSeconds(95))
Assert-That (-not $d.Allowed -and $d.Reason -eq 'not_a_document') 'policy: a public-information request labelled as a file search is refused (seen live with Gemini Nano)'
$d = $p.Evaluate((New-Intent 'WEB_SEARCH' 'IEA electricity forecast' 6), 'Can we find the latest IEA electricity forecast?', $t0.AddSeconds(120))
Assert-That (-not $d.Allowed -and $d.Reason -eq 'cloud_disabled') 'policy: web search is refused while cloud is disabled (default)'
$p.CloudEnabled = $true
$d = $p.Evaluate((New-Intent 'WEB_SEARCH' 'IEA electricity forecast' 7), 'Can we find the latest IEA electricity forecast?', $t0.AddSeconds(150))
Assert-That ($d.Allowed) 'policy: web search allowed after explicit opt-in'
$p.MaxWebPerSession = 1
$d = $p.Evaluate((New-Intent 'WEB_SEARCH' 'oil price today' 8), "What's the current oil price today?", $t0.AddSeconds(400))
Assert-That (-not $d.Allowed -and $d.Reason -eq 'web_limit') 'policy: per-session web search limit'
$d = $p.Evaluate((New-Intent 'NO_ACTION' '' 9), 'Good morning, everyone.', $t0.AddSeconds(500))
Assert-That (-not $d.Allowed -and $d.Reason -eq 'no_action') 'policy: NO_ACTION does nothing'
$d = $p.Evaluate((New-Intent 'LOCAL_FILE_SEARCH' '   ...  ' 10), 'Could you open it?', $t0.AddSeconds(600))
Assert-That (-not $d.Allowed -and $d.Reason -eq 'empty_query') 'policy: empty query is refused'
$d = $p.Evaluate((New-Intent 'DELETE_FILE' 'x' 11), 'delete x', $t0.AddSeconds(700))
Assert-That (-not $d.Allowed) 'policy: unknown action is refused'

$intent = $null; $perr = $null
foreach ($bad in @('', 'not json', '[1,2]', '{"action":"SEND_EMAIL","query":"x"}', '{"query":"x"}', '{"action":"LOCAL_FILE_SEARCH","query":5}', ('{"action":"NO_ACTION","query":"' + ('x' * 3000) + '"}'))) {
    Assert-That (-not [Watchdog.IntentParser]::TryParse($bad, [ref]$intent, [ref]$perr)) "parser: malformed output rejected: $($bad.Substring(0, [Math]::Min(30, $bad.Length)))"
}
Assert-That ([Watchdog.IntentParser]::TryParse('```json' + "`n" + '{"action":"LOCAL_FILE_SEARCH","query":"Q3 report"}' + "`n" + '```', [ref]$intent, [ref]$perr) -and $intent.Query -eq 'Q3 report') 'parser: fenced JSON accepted'

# ------------------------------------------------------------------ transcript export + fixture
Write-Host 'A. Transcript export'
$fixture = Join-Path $script:Root 'tests\fixtures\synthetic-meeting.txt'
$lines = [Watchdog.SyntheticScript]::Parse((Get-Content $fixture -Raw))
Assert-That ($lines.Count -ge 10) "fixture: synthetic meeting parses ($($lines.Count) lines)"
$start = Get-Date '2026-01-05 10:00'
$tw = [Watchdog.TranscriptWriter]::new((Join-Path $work 'notes'), $start, 'synthetic')
foreach ($l in $lines) { $l.Wall = $start.AddSeconds($l.OffsetSec) }
$tw.Add([Watchdog.TranscriptLine[]]$lines[3..($lines.Count - 1)])
$tw.Add([Watchdog.TranscriptLine[]]$lines[0..2])   # out of order on purpose
$partial = Get-Content $tw.TxtPath -Raw
Assert-That ($partial -match [regex]::Escape($lines[5].Text)) 'transcript: lines are on disk before the meeting stops'
$tw.Finish($start.AddMinutes(3))
$txt = Get-Content $tw.TxtPath -Raw; $md = Get-Content $tw.MdPath -Raw
Assert-That (($txt -split "`n" | ? { $_ -match '^\[\d\d:\d\d:\d\d \| \d\d:\d\d:\d\d\] (Me|Them): ' }).Count -eq $lines.Count) 'transcript: TXT has every line with offset, clock time and speaker'
$firstIdx = $txt.IndexOf($lines[0].Text); $lastIdx = $txt.IndexOf($lines[$lines.Count - 1].Text)
Assert-That ($firstIdx -ge 0 -and $firstIdx -lt $lastIdx) 'transcript: final TXT is in time order'
Assert-That ($md -match '\| Time \| Clock \| Speaker \| Text \|' -and $md -match [regex]::Escape($lines[2].Text)) 'transcript: Markdown export'
Assert-That ($txt -notmatch '(?i)summary|action items|decisions') 'transcript: no AI summary sections in Trial export'
Assert-That ($txt -match 'recognition errors') 'transcript: header notes ASR may contain errors'

# ------------------------------------------------------------------ bridge
Write-Host 'E. Loopback bridge'
$static = Join-Path $work 'static'; New-Item -ItemType Directory -Force "$static\dist" | Out-Null
Set-Content "$static\index.html" '<!doctype html><title>t</title>'
$port = Get-Random -Minimum 47700 -Maximum 47900
$br = [Watchdog.CompanionBridge]::new($port, $static); $br.Log = $log
$policy = [Watchdog.IntentPolicy]::new()
$br.OnClassification = [TestSink]::Classifier($policy)
$br.Start()
$base = "http://127.0.0.1:$port"
$origin = @{ Origin = "http://localhost:$port" }
function Invoke-Bridge($method, $path, $body = $null, $headers = @{}) {
    $h = @{} + $origin; foreach ($k in $headers.Keys) { $h[$k] = $headers[$k] }
    try {
        $r = Invoke-WebRequest -Uri "$base$path" -Method $method -Headers $h -Body ($body | ConvertTo-Json -Compress -Depth 5) -ContentType 'application/json' -SkipHttpErrorCheck -TimeoutSec 30
        [pscustomobject]@{ Code = [int]$r.StatusCode; Body = $r.Content; Headers = $r.Headers }
    } catch { [pscustomobject]@{ Code = -1; Body = $_.Exception.Message } }
}
$r = Invoke-WebRequest "$base/" -SkipHttpErrorCheck
Assert-That ($r.StatusCode -eq 200 -and "$($r.Headers['Content-Security-Policy'])" -match "default-src 'self'") 'bridge: serves the companion page with a CSP'
$r = Invoke-WebRequest "$base/../clcx.ps1" -SkipHttpErrorCheck
Assert-That ($r.StatusCode -eq 404) 'bridge: no general file access'
$r = Invoke-WebRequest "$base/" -Headers @{ Host = "evil.example:$port" } -SkipHttpErrorCheck
Assert-That ($r.StatusCode -eq 403) 'bridge: foreign Host header refused (DNS rebinding)'
$r = Invoke-Bridge POST '/api/pair' @{ code = $br.PairCode } @{ Origin = 'https://evil.example' }
Assert-That ($r.Code -eq 403) 'bridge: foreign Origin refused'
$r = Invoke-Bridge GET '/api/events'
Assert-That ($r.Code -eq 401) 'bridge: API needs pairing'
$r = Invoke-Bridge POST '/api/pair' @{ code = '000000x' }
Assert-That ($r.Code -eq 401) 'bridge: wrong pairing code refused'
$code = $br.PairCode
$r = Invoke-Bridge POST '/api/pair' @{ code = $code }
$token = ($r.Body | ConvertFrom-Json).token
Assert-That ($r.Code -eq 200 -and $token.Length -ge 40) 'bridge: pairing returns a session token in the body (not the URL)'
$r = Invoke-Bridge POST '/api/pair' @{ code = $code }
Assert-That ($r.Code -eq 401) 'bridge: pairing code is single use'
$auth = @{ Authorization = "Bearer $token" }
$id1 = $br.Enqueue('Them', 'Could you pull up the Q3 budget report?', 'Good morning everyone.')
[void]$br.Enqueue('Me', 'ok', '')   # too short: never sent
$r = Invoke-Bridge GET '/api/events?after=0' $null $auth
$ev = ($r.Body | ConvertFrom-Json).events
Assert-That ($r.Code -eq 200 -and $ev.Count -eq 1 -and $ev[0].id -eq $id1) 'bridge: transcript events delivered, trivial lines dropped'
Assert-That ($ev[0].text.Length -le 400 -and -not ($ev[0].PSObject.Properties.Name -contains 'transcript')) 'bridge: only a short window is sent, never the full transcript'
$r = Invoke-Bridge POST '/api/classification' @{ eventId = $id1; source = 'on_device'; latencyMs = 321; result = '{"action":"LOCAL_FILE_SEARCH","query":"Q3 budget report"}' } $auth
$dec = $r.Body | ConvertFrom-Json
Assert-That ($dec.allowed -and $dec.action -eq 'LOCAL_FILE_SEARCH') 'bridge: valid on-device classification reaches the policy and is allowed'
$r = Invoke-Bridge POST '/api/classification' @{ eventId = $id1; source = 'on_device'; result = '{"action":"LOCAL_FILE_SEARCH","query":"Q3 budget report"}' } $auth
Assert-That (-not ($r.Body | ConvertFrom-Json).allowed) 'bridge: duplicate classification of the same segment is ignored'
$id2 = $br.Enqueue('Them', 'Could you open the vendor contract for us?', '')
$r = Invoke-Bridge POST '/api/classification' @{ eventId = $id2; source = 'on_device'; result = 'Sure! Here is the JSON: {action: file}' } $auth
Assert-That ($r.Code -eq 200 -and -not ($r.Body | ConvertFrom-Json).allowed) 'bridge: malformed model output becomes NO_ACTION'
$id3 = $br.Enqueue('Them', 'Could you open the vendor contract for us?', '')
$r = Invoke-Bridge POST '/api/classification' @{ eventId = $id3; source = 'cloud'; result = '{"action":"NO_ACTION"}' } $auth
Assert-That ($r.Code -eq 400) 'bridge: only on_device or rules_fallback sources are accepted'
$r = Invoke-Bridge POST '/api/classification' @{ eventId = 99999; source = 'on_device'; result = '{"action":"NO_ACTION"}' } $auth
Assert-That ($r.Code -eq 409) 'bridge: unknown event id refused'
$r = Invoke-Bridge POST '/api/status' @{ classifier = 'ON_DEVICE_UNAVAILABLE'; detail = 'LanguageModel missing' } $auth
Assert-That ($r.Code -eq 200 -and $br.ClassifierState -eq 'ON_DEVICE_UNAVAILABLE') 'bridge: companion reports ON_DEVICE_UNAVAILABLE'
$big = @{ classifier = 'x' * 40000 }
$r = Invoke-Bridge POST '/api/status' $big $auth
Assert-That ($r.Code -ne 200) 'bridge: oversized body refused'
$sw = [Diagnostics.Stopwatch]::StartNew()
$job = Start-ThreadJob { param($u, $t, $o) Invoke-WebRequest "$u/api/events?after=1000" -Headers @{ Authorization = "Bearer $t"; Origin = $o } -TimeoutSec 40 } -ArgumentList $base, $token, $origin.Origin
Start-Sleep -Milliseconds 300
$br.Dispose()
$null = Wait-Job $job -Timeout 25; Remove-Job $job -Force
Assert-That ($sw.ElapsedMilliseconds -lt 25000) 'bridge: shutting down releases waiting long-polls'
$r = try { Invoke-WebRequest "$base/api/health" -TimeoutSec 3 } catch { $null }
Assert-That ($r -eq $null) 'bridge: closed bridge stops answering (companion disconnect path)'
$ext = (Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue)
Assert-That (-not $ext) 'bridge: port released after dispose'
Assert-That (-not ($logLines | ? { $_ -match 'Q3 budget report' })) 'bridge: raw meeting text is not logged by default'

# ------------------------------------------------------------------ pause-aware chunking (experiment)
Write-Host 'F. Pause-aware chunking'
function Feed([Watchdog.LevelTracker]$lt, [double]$amp, [double]$sec, [int]$seed = 1) {
    $rnd = [Random]::new($seed); $loud = 0; $n = [int]($sec * 16000)
    for ($i = 0; $i -lt $n; $i++) { $v = if ($amp -gt 0) { [float]($amp * [Math]::Sin($i * 0.18) * (0.6 + 0.4 * $rnd.NextDouble())) } else { 0 }; if ($lt.Add($v) -and $lt.LastLoud) { $loud++ } }
    $loud
}
function Feed-Noise([Watchdog.LevelTracker]$lt, [double]$amp, [double]$sec, [int]$seed = 2) {
    $rnd = [Random]::new($seed); $loud = 0; $n = [int]($sec * 16000)
    for ($i = 0; $i -lt $n; $i++) { if ($lt.Add([float]($amp * (2 * $rnd.NextDouble() - 1))) -and $lt.LastLoud) { $loud++ } }
    $loud
}
$lt = [Watchdog.LevelTracker]::new()
Assert-That ((Feed $lt 0.1 1.0) -eq 10) 'level: 1 s of speech-level audio = 10 loud windows'
Assert-That ((Feed $lt 0 1.0) -eq 0) 'level: digital silence = no loud windows'
$lt = [Watchdog.LevelTracker]::new()
$null = Feed-Noise $lt 0.02 9.0     # steady room/line noise above the absolute threshold; the floor window is 8 s
$noiseLoud = Feed-Noise $lt 0.02 2.0 7
Assert-That ($noiseLoud -le 2) "level: steady noise is learned as the floor and stops counting as speech ($noiseLoud loud of 20)"
Assert-That ((Feed $lt 0.15 1.0) -ge 9) 'level: speech over the noise floor is still detected'
$d = [Watchdog.PauseChunker]
Assert-That ($d::Decide(15.0, 3, 15, 0, 0, 700) -eq 'max') 'cut: the 15 s cap always cuts (continuous speech, no pause)'
Assert-That ($d::Decide(4.0, 3, 15, 2000, 800, 700) -eq 'pause') 'cut: pause of 800 ms after 2 s speech, 4 s chunk -> cut at the pause'
Assert-That ($d::Decide(4.0, 3, 15, 2000, 500, 700) -eq '') 'cut: a 500 ms pause inside a sentence does not cut'
Assert-That ($d::Decide(2.0, 3, 15, 1500, 900, 700) -eq '') 'cut: never before the minimum chunk length (3 s)'
Assert-That ($d::Decide(2.0, 1.5, 15, 1500, 900, 700) -eq 'pause') 'cut: minimum 1.5 s allows an earlier cut'
Assert-That ($d::Decide(6.0, 5, 15, 3000, 900, 700) -eq 'pause' -and $d::Decide(4.9, 5, 15, 3000, 900, 700) -eq '') 'cut: minimum 5 s respected'
Assert-That ($d::Decide(9.0, 3, 15, 100, 5000, 700) -eq '') 'cut: silence/noise alone (100 ms "speech") does not cut; waits for the cap'
Assert-That ($d::Decide(5.0, 3, 15, 2000, 900, 700) -eq 'pause' -and $d::Decide(5.0, 3, 15, 2000, 650, 700) -eq '') 'cut: needs every source silent (the quieter-silence of the two decides)'
# ------------------------------------------------------------------ cooldown A/B (experiment)
Write-Host 'G. File-action cooldown: A = global 8 s, B = same-query only'
function Test-Seq([string]$scope, [object[]]$steps) {
    $pol = [Watchdog.IntentPolicy]::new(); $pol.CooldownScope = $scope; $t0 = [datetime]'2026-01-01 10:00:00'; $id = 1000
    foreach ($s in $steps) { $i = [Watchdog.Intent]::new(); $i.Action = $s.a; $i.Query = $s.q; $i.Source = 'on_device'; $i.EventId = $(if ($s.id) { $s.id } else { $id++ }); $pol.Evaluate($i, $s.t, $t0.AddSeconds($s.sec)) }
}
$rapid = @(
    @{ a = 'LOCAL_FILE_SEARCH'; q = 'Q3 budget report'; t = 'Could you pull up the Q3 budget report?'; sec = 0 },
    @{ a = 'LOCAL_FILE_SEARCH'; q = 'vendor contract'; t = 'And can you also open the vendor contract?'; sec = 3 })
$A = @(Test-Seq 'global' $rapid); $B = @(Test-Seq 'same-query' $rapid)
Assert-That ($A[1].Reason -eq 'cooldown') 'A: second distinct request 3 s later is blocked by the 8 s cooldown (current behaviour)'
Assert-That ($B[0].Allowed -and $B[1].Allowed) 'B: two distinct requests 3 s apart are both eligible'
$rep = @(
    @{ a = 'LOCAL_FILE_SEARCH'; q = 'Q3 budget report'; t = 'Could you pull up the Q3 budget report?'; sec = 0 },
    @{ a = 'LOCAL_FILE_SEARCH'; q = 'Q3 budget report'; t = 'Could you pull up the Q3 budget report?'; sec = 1 })
$B = @(Test-Seq 'same-query' $rep)
Assert-That ($B[1].Reason -eq 'duplicate_query') 'B: the same ASR segment arriving twice is suppressed'
$B = @(Test-Seq 'same-query' @(@{ a = 'LOCAL_FILE_SEARCH'; q = 'Q3 budget report'; t = 'Could you pull up the Q3 budget report?'; sec = 0; id = 7 }, @{ a = 'LOCAL_FILE_SEARCH'; q = 'Q3 budget report'; t = 'Could you pull up the Q3 budget report?'; sec = 0.2; id = 7 }))
Assert-That ($B[1].Reason -eq 'duplicate_event') 'B: the same transcript event classified twice is processed once'
foreach ($nd in @(@('budget report for Q3', 'Could you pull up the budget report for Q3?'), @('Q3 budget', 'Can you show the Q3 budget?'), @('the Q3 budget report please', 'Could you open the Q3 budget report please?'))) {
    $B = @(Test-Seq 'same-query' @(@{ a = 'LOCAL_FILE_SEARCH'; q = 'Q3 budget report'; t = 'Could you pull up the Q3 budget report?'; sec = 0 }, @{ a = 'LOCAL_FILE_SEARCH'; q = $nd[0]; t = $nd[1]; sec = 20 }))
    Assert-That (-not $B[1].Allowed -and $B[1].Reason -in 'near_duplicate', 'duplicate_query') "B: near-duplicate '$($nd[0])' 20 s later is suppressed ($($B[1].Reason))"
}
$B = @(Test-Seq 'same-query' @(@{ a = 'LOCAL_FILE_SEARCH'; q = 'Q3 budget report'; t = 'Could you pull up the Q3 budget report?'; sec = 0 }, @{ a = 'LOCAL_FILE_SEARCH'; q = 'Q2 budget report'; t = 'And can you pull up the Q2 budget report too?'; sec = 4 }))
Assert-That ($B[1].Allowed) "B: Q2 budget report 4 s after Q3 budget report is a distinct request and stays eligible ($($B[1].Reason))"
$B = @(Test-Seq 'same-query' @(@{ a = 'LOCAL_FILE_SEARCH'; q = 'agenda'; t = 'We might need the agenda at some point.'; sec = 0 }))
Assert-That (-not $B[0].Allowed -and $B[0].Reason -eq 'no_request_cue') 'B: ambiguous mention without a request cue is still refused'
$B = @(Test-Seq 'same-query' @(@{ a = 'LOCAL_FILE_SEARCH'; q = 'vendor contract'; t = 'The vendor contract was signed last week.'; sec = 0 }))
Assert-That (-not $B[0].Allowed) "B: false-positive statement is still refused ($($B[0].Reason))"
$B = @(Test-Seq 'same-query' @(@{ a = 'LOCAL_FILE_SEARCH'; q = 'salary spreadsheet'; t = 'Could you pull up the Q3 budget report?'; sec = 0 }))
Assert-That ($B[0].Reason -eq 'query_not_in_transcript') 'B: transcript grounding is unchanged'
$B = @(Test-Seq 'same-query' @(@{ a = 'LOCAL_FILE_SEARCH'; q = 'IEA electricity forecast'; t = 'Can we find the latest IEA electricity forecast?'; sec = 0 }))
Assert-That ($B[0].Reason -eq 'not_a_document') 'B: not_a_document rule is unchanged'
$B = @(Test-Seq 'same-query' @(@{ a = 'WEB_SEARCH'; q = 'IEA electricity forecast'; t = 'Can we find the latest IEA electricity forecast?'; sec = 0 }))
Assert-That ($B[0].Reason -eq 'cloud_disabled') 'B: web search still refused while cloud is disabled'
$pol = [Watchdog.IntentPolicy]::new(); $pol.CooldownScope = 'same-query'; $pol.CloudEnabled = $true; $t0 = Get-Date
$w = foreach ($k in 0..1) { $i = [Watchdog.Intent]::new(); $i.Action = 'WEB_SEARCH'; $i.Query = @('oil price today', 'euro exchange rate today')[$k]; $i.Source = 'on_device'; $i.EventId = 50 + $k; $pol.Evaluate($i, @("What's the current oil price today?", "What's the euro exchange rate today?")[$k], $t0.AddSeconds(3 * $k)) }
Assert-That ($w[0].Allowed -and $w[1].Reason -eq 'cooldown') 'B: web search keeps its cooldown (only file lookups changed)'
$intent = $null; $perr = $null
Assert-That (-not [Watchdog.IntentParser]::TryParse('{"action":"LOCAL_FILE_SEARCH","query":5}', [ref]$intent, [ref]$perr)) 'B: malformed output rejection is unchanged (parser is shared)'
# ------------------------------------------------------------------ same-clause rule (experiment, off by default)
Write-Host 'H. Same-clause rule for file requests'
function Test-Clause([bool]$on, [string]$q, [string]$text) { $pol = [Watchdog.IntentPolicy]::new(); $pol.SameClauseRule = $on; $i = [Watchdog.Intent]::new(); $i.Action = 'LOCAL_FILE_SEARCH'; $i.Query = $q; $i.Source = 'on_device'; $i.EventId = 1; $pol.Evaluate($i, $text, (Get-Date)) }
$merged = "I think it's in the shared decks folder. Can we find the latest IEA electricity forecast?"
Assert-That ((Test-Clause $false 'IEA electricity forecast' $merged).Allowed) 'off (current): the merged decks/IEA segment is allowed (reproduces the defect)'
Assert-That ((Test-Clause $true 'IEA electricity forecast' $merged).Reason -eq 'cue_and_document_in_different_clauses') 'on: merged decks/IEA segment refused (cue and document word in different sentences)'
Assert-That ((Test-Clause $true 'shared decks folder' $merged).Reason -eq 'cue_and_document_in_different_clauses') 'on: refused whichever query the model picks'
Assert-That ((Test-Clause $true 'IEA electricity forecast' "I think it's in the shared decks folder, can we find the latest IEA electricity forecast?").Reason -eq 'cue_and_document_in_different_clauses') 'on: comma-joined variant refused too'
Assert-That (-not (Test-Clause $true 'agenda' 'Where is the conference this year? The agenda said Lisbon.').Allowed) 'on: "where is the conference? the agenda said ..." refused'
foreach ($ok in @(@('Q3 budget report', 'Could you pull up the Q3 budget report?'), @('presentation from Friday', 'Thanks. While you do that, where did I save the presentation from Friday?'), @('vendor contract', 'Also open the vendor contract.'), @('hiring plan', 'And show me the hiring plan.'), @('team offsite agenda', 'Can you open the team offsite agenda?'), @('Q3 budget report', 'Give me a second. Could you pull up the Q3 budget report again?'))) {
    Assert-That ((Test-Clause $true $ok[0] $ok[1]).Allowed) "on: real request still allowed: '$($ok[1])'"
}
Write-Host ("measurements: index {0} files in {1} ms at start; search {2} ms average" -f 6, $initMs, $searchMs)
Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
Complete-Tests 'trial-core'
