# Meeting Supporter Trial V0.1: report

Branch `feature/meeting-supporter-trial-v0.1`, based on `dbd2f4a`. All work is in local commits; nothing has been pushed.
Machine: Intel Core i5-1335U (10 cores, 12 threads), Intel Iris Xe, 15.7 GB RAM, Windows 11, Chrome 157, PowerShell 7.7, Node 24, FFmpeg 9.1.
Date: 2026-11-23.

## 1. Baseline (WP0)

What the original helper (`clcx.ps1`, commit `dbd2f4a`) does, checked in the source:

| Topic | Finding |
|---|---|
| Start/stop | `ClcxHelper` registers Ctrl+Alt+C and Ctrl+Alt+M (`RegisterHotKey`), tray menu item, single instance via the `Global\clcx-helper` mutex. `ToggleMeeting()` creates or stops a `MeetingAssist`. |
| Audio | `AudioSource`: WASAPI shared-mode capture, system audio by loopback ("Them") and default mic ("Me"), resampled to 16 kHz mono float32, written to chunk files rotated every `MeetingChunkSec` (30 s), padded with silence to wall-clock length. |
| Network calls | Groq transcription (`https://api.groq.com/openai/v1/audio/transcriptions`, audio upload). Claude CLI calls (`RunClaude`, `RunMeetingClaude`) with WebSearch/WebFetch. Codex CLI (`RunCodex`) with live web search. |
| Screenshots | `TakeShot()` every 60 s, full monitor via `CopyFromScreen`, saved to the meeting folder, offered to Claude to read. |
| Transcript | In memory plus `%LOCALAPPDATA%\clcx\meetings\<stamp>\transcript.txt`. At stop, `WriteNotes()` asks Claude for SUMMARY/DECISIONS/ACTION ITEMS/OPEN QUESTIONS and writes notes plus transcript to `Documents\Meeting notes`. The meeting folder is then deleted. |
| Needs Claude | Ctrl+Alt+C (cl), meeting assist start (`ClaudeExe` check), `RunAssist`, `Ask`, `WriteNotes`. |
| Needs Groq | Meeting transcription when `$Transcriber = 'groq'` (the default). |
| Local path | `$Transcriber = 'local'` uses FFmpeg's `whisper` filter with a GGML model. **It was not working on this machine**: no model on disk, and (found during WP1) it fails whenever the model and the meeting folder are on different drives. Fixed, see WP1. |
| Tests | `tests\e2e.ps1` only (Ctrl+Alt+C round trip through a test text box). No tests for meetings, audio, transcript or startup. |

New regression protection: `tests\build.tests.ps1` (the helper's C# and the trial classes compile together; classic methods are present), `tests\e2e.ps1` run in both modes, `tests\trial-e2e.ps1`, and the rollback check in section 5.

## 2. What was built

```
clcx.ps1 (existing helper, unchanged in classic mode)
 |- Trial mode when %LOCALAPPDATA%\clcx\trial.json has "enabled": true  (trial.ps1 manages it)
 |   |- AudioSource (unchanged) -> local whisper.cpp in FFmpeg, 15 s chunks, English
 |   |- TranscriptWriter: every line to Documents\Meeting notes\... transcript.txt as it arrives; .txt + .md at stop
 |   |- FileIndex: FileSystemWatcher + JSON index + reconcile; ranked name/path/date search
 |   |- IntentPolicy: deterministic gate (cue words, grounding in what was said, dedup, cooldown, cloud opt-in, rate limit)
 |   |- RuleClassifier: deterministic fallback, labelled rules_fallback
 |   |- TrialPanel: quiet popup (REC timer, status, file/web cards, find box, Teleprompter, Cloud search, Stop)
 |   +- CompanionBridge: HTTP on 127.0.0.1/[::1]:47613 only (TcpListener), pairing code -> bearer token
 |            |
 |            v
 +- Chrome companion (companion/, served by the bridge, opened in its own Chrome profile on D:)
     |- index.html: firebase/ai getGenerativeModel(ONLY_ON_DEVICE, responseConstraint) -> Gemini Nano
     |    one short line (+ one line of context) per event -> {action, query} -> bridge -> policy -> file search
     |    optional: ONLY_IN_CLOUD + googleSearch tool for an approved web query (off by default)
     +- teleprompter.html: Chrome on-device speech recognition (processLocally) -> ScriptTracker (adapted promptme-ai)
```

Files: `src/TrialCore.cs`, `src/TrialUi.cs`, changes in `clcx.ps1`, `trial.ps1`, `companion/` (page, `src/*.js`, tests), `demo/make-demo-files.ps1`, `tests/*`, `THIRD_PARTY_NOTICES.md`, `licenses/`.

Design choices:
- **Classic stays the default.** Trial code is compiled in but idle without `trial.json`. Rollback: `trial.ps1 -Disable -Restart`.
- **Bridge on a raw `TcpListener`**, not `HttpListener`, so it binds to loopback only. It checks the Host header (DNS rebinding), the Origin (only its own), requires JSON and an Origin on POST, caps bodies at 32 KB, times out reads at 10 s, and long-polls for at most 20 s. It serves a fixed list of files, never arbitrary paths. The pairing code is 6 digits, single use, and reissued after 5 wrong tries. The token is 256 bits, kept in page memory only, and never in a URL, storage or log.
- **The classifier only proposes.** Every `{action, query}` goes through `IntentPolicy`. The utterance must contain a request cue. At least half the query words must appear in what was said. A segment is processed once. The same query is suppressed for 3 minutes. Actions of one kind are spaced 8 s apart. Web search needs the per-meeting Cloud tick box and is capped at 5 per meeting. Unknown or malformed output becomes `NO_ACTION`.
- **Privacy guard found in the SDK.** In `@firebase/ai` 3.1.0, if the browser has no `LanguageModel` global, `ONLY_ON_DEVICE` requests go to the cloud (`callCloudOrDevice`: no Chrome adapter means `inCloudCall`). The companion therefore checks `LanguageModel` availability before creating the model. It also refuses any response whose `inferenceSource` is not `on_device`, and reports `ON_DEVICE_UNAVAILABLE`.
- **Only a short window goes to the classifier**: the new line plus the previous line, at most 400 + 300 characters. Lines under 3 words are dropped.
- **No raw meeting text in the log** by default (`logPrivateText` false): it records actions, word counts and timings only.

## 3. Verified working (actually executed)

Every item below was run on this laptop on 2026-11-23. "Synthetic" means the input was generated (the fixture `tests/fixtures/synthetic-meeting.txt`, or Windows TTS speech of it), never a real meeting.

| # | What | How it was verified | Result |
|---|---|---|---|
| 1 | **Firebase on-device classification (Gemini Nano)** through `firebase/ai` 13.4.0, `InferenceMode.ONLY_ON_DEVICE`, `responseConstraint` JSON schema, `initializeDeviceModel()` from a click, `generateContent()`, `response.text()` | `tests/live-ondevice.ps1`: real Chrome 157, dedicated profile on D:, helper playing the synthetic meeting | 16 transcript lines classified on device. Every response had `inferenceSource === "on_device"` (the companion refuses anything else). **Zero requests left the machine** during classification. |
| 2 | **Milestone: transcription, then on-device classification, then local file retrieval, then a quiet card** | same run | "Could you pull up the Q3 budget report?" gave a `Q3 Budget Report.csv` card. "...where did I save the presentation from Friday?" gave `Client kickoff presentation.html`, found by type synonym plus Friday modification date. The repeated request was suppressed (`duplicate_query`). The IEA forecast request was classified `WEB_SEARCH` and held back (`cloud_disabled`). Everything else stayed silent. |
| 3 | Policy catches model mistakes | same run, plus an earlier run before the prompt fix | Model errors in the final run: "The report was really well received by the board" labelled WEB, "I think it's in the shared decks folder" labelled FILE, and "Good idea, that would help with the energy cost line" labelled WEB. **All three were refused** by the policy (`no_request_cue`, `query_not_in_transcript`), so 0 wrong actions reached the user. In the first run, before the prompt fix, the model labelled the IEA request as a file search and the policy let it through, which produced a "no match" card. Both are now fixed: a `not_a_document` rule (with a test), and no card when nothing matches. |
| 4 | Local transcription (WP1) | `tests/live-local-asr.ps1`: TTS speech played through the speakers, captured by WASAPI loopback, transcribed by FFmpeg's whisper filter with `ggml-base.en.bin` | 22 "Them" lines, essentially verbatim (one word split across a chunk boundary: "Rev." / "Avenue"). File cards from the rules fallback. No mic echo lines leaked. |
| 5 | Local transcription bug fixed | same | The existing local path failed with `Error opening output files` whenever the model and the meeting folder were on different drives (the drive colon broke the filter graph). It is now escaped and quoted. Trial also forces `language=en`. |
| 6 | Transcript export, no summary | `tests/trial-e2e.ps1` (helper running, synthetic transcriber, Ctrl+Alt+M twice) and `tests/trial-core.tests.ps1` | `.txt` and `.md` in `Documents\Meeting notes`, with offset, clock time, speaker and text. Lines are written as they arrive, and the file is rewritten in time order at stop. No Claude call, no summary sections, no screenshots. |
| 7 | Persistent file map (WP3) | `tests/trial-core.tests.ps1` (94 checks overall) | Initial discovery; new file; rename (id kept); move between folders and between two watched roots (id kept); folder rename; delete and recreate; duplicate events; restart reload; reconcile after an offline move (id kept); missing target never returned; scope refusals (drive root, Windows, AppData); index holds metadata only. |
| 8 | Intent policy and fallback | same suite | The six example sentences from the spec, plus ambiguous mentions, are handled correctly by the rules fallback, which is labelled `rules_fallback`. Policy covers duplicate events, duplicate queries, cooldown, no request cue, query not in the transcript, not a document, cloud disabled by default, web limit, empty or unknown actions, and malformed or fenced JSON. |
| 9 | Loopback bridge | same suite + `tests/browser.e2e.ps1` | Listens on 127.0.0.1/[::1] only. Refuses foreign Host and Origin headers, unpaired API calls, wrong and reused pairing codes, oversized bodies, unknown event ids and sources other than on_device/rules_fallback. Malformed model output becomes NO_ACTION. Long-polls are released on shutdown. Raw meeting text is not logged. |
| 10 | Companion page in real Chrome | `tests/browser.e2e.ps1` | Loads with its CSP and no console errors. Pairing puts nothing in the URL or storage. `ON_DEVICE_UNAVAILABLE` is reported and recorded by the helper when Chrome cannot run Nano. No external requests while cloud search is off. |
| 11 | Teleprompter (WP4) | `npm test` (aligner tests) + `tests/browser.e2e.ps1` (real Chrome, **simulated speaker**) | Follows sequential speech, holds through silence, ignores an off-script remark, reacquires after a skipped paragraph, scrolls, supports click-to-jump and Up/Down by paragraph, and keeps tracking after a manual jump. ASR-style errors and homophones still match. |
| 12 | Non-regression | `tests/e2e.ps1` with trial on and with trial off; `tests/build.tests.ps1` | Ctrl+Alt+C returned "pineapple" with trial on and "mango" with trial off. With `trial.ps1 -Disable -Restart` the helper logs "Ctrl+Alt+M starts meeting assist" and the bridge port is closed. The classic methods (`TranscribeChunk`, `TranscribeGroq`, `RunAssist`, `Ask`, `WriteNotes`) still compile. |
| 13 | Startup | Task Scheduler task `clcx helper`, restarted many times through `trial.ps1 -Restart` | Starts hidden in both modes. `-Restart` now waits for "Ready" because one restart lost the race for the single-instance mutex. |

## 4. Mock-only, unavailable, blocked or partial

| Item | Status | Why / what is missing |
|---|---|---|
| **Cloud web search (WP5)** with Google Search grounding | **Code written, never executed** | Needs App Check (reCAPTCHA Enterprise site key in `firebase-config.local.json`, plus a registered debug token) and a live call. The UI tick box, policy limits, query-only request, source extraction and Search-suggestions rendering in a shadow root are implemented. The grounding parser is unit-tested on a hand-written response only. The default web model `gemini-3.6-flash` comes from the SDK's own docs, and support for grounding is unverified. Off by default. |
| Teleprompter with **live speech** | Partial | The page uses Chrome's on-device speech recognition (`processLocally = true`) and refuses cloud recognition. Its English model is not installed in the companion profile (status "downloadable"). Installing it is one click on the page, plus a download. Speech following is verified only with the simulated speaker. The speech-to-highlight delay was not measured. |
| Teleprompter fed by the meeting transcript | Not done, by design | 15 s Whisper chunks are too slow for scrolling. Using Chrome's on-device recognizer for the teleprompter avoids loading a second ASR model in the helper. |
| Gemini Nano in your **normal Chrome profile** | Unavailable | Chrome needs 20 GB free on the profile's drive. C: has about 19.8 GB, hence the dedicated profile on D:. |
| Rules fallback | Working, **not** Firebase inference | Used when the companion is closed or unpaired, or when Nano is unavailable. Cards say "rules fallback". |
| Real meetings / real microphone speech | Not tested | Only synthetic fixtures and TTS played through the speakers were used, as the spec requires. Mic-only speech ("Me") was not exercised with real voice. |
| Groq path in Trial mode | Not re-tested | It is unchanged code, and is used only if `-Transcriber groq` is chosen explicitly. |
| Indexing your real folders | Not done | Only `D:\supporter\demo-files` until you approve specific folders. |

## 5. Measurements (actual)

| Measurement | Value | How |
|---|---|---|
| Helper idle (trial on, index of 7 files) | 131 to 214 MB working set, about 0% CPU | `tests/trial-e2e.ps1`, process counters |
| Helper during a synthetic meeting | 151 to 233 MB, 0.1 to 0.3% of all cores | same |
| Local Whisper `base.en`, 15 s chunks | 2.2 s per chunk, real-time factor 0.15, 0.12 CPU-seconds per audio second, about 540 MB peak per FFmpeg run, WER 0.00 on clean TTS speech | `tests/whisper-bench.ps1` (58 s of synthetic speech) |
| Local Whisper `base.en`, 30 s chunks | 1.5 s per chunk, real-time factor 0.05, WER 0.01 | same |
| Live capture plus local Whisper | about 1 s per 15 s chunk per speaker; helper plus FFmpeg peak 740 MB | `tests/live-local-asr.ps1` (CPU of short-lived FFmpeg runs is not captured by that sampler; use the benchmark CPU figure) |
| Speech to file card, end to end | at most one chunk (15 s) + ~1 s Whisper + ~3 s on-device classification + under 10 ms search | logs of the live runs |
| Gemini Nano first download | 43.7 min (`initializeDeviceModel` to "available"), Chrome-managed, into `D:\AI\chrome-companion` | `companion/test/live-ondevice.mjs` |
| Gemini Nano cold start after Chrome launch | 23.0 s (first prompt loads the model) | same, second run |
| On-device classification latency | median 3.2 s (17 calls, 2.9 to 7.0 s), rising during the run; first run median 3.4 s (2.8 to 11.3 s) | companion page counters. The SDK creates a new Prompt API session per call, which re-reads the system prompt each time. |
| File retrieval after indexing | 0.38 ms average search (7 files); 0 to 8 ms in live runs; full reconcile of 7 files in 39 to 49 ms | core tests and helper log |
| Teleprompter alignment | under 1 ms per update (shown on the page) | page counter, simulated speaker |
| Script-following delay with live speech | **not measured** | the on-device speech model is not installed |

With `base.en`, local Whisper is faster than real time and accurate on clean speech, so `small.en` was not downloaded. Real meetings with accents and noise may change that.

## 6. Operator steps still needed

1. **Cloud search (optional, stays off by default):** register the web app in App Check with **reCAPTCHA Enterprise** for real deployments, but **do not add `localhost` to the reCAPTCHA allowed domains** (Firebase warns against it). For this localhost companion, use the **App Check debug provider**. Add `"recaptchaEnterpriseSiteKey": "<site key>"` and `"appCheckDebug": true` to `companion\firebase-config.local.json`; the companion refuses to start App Check on localhost without the debug setting. Tick Cloud search once in a meeting, copy the debug token from the companion tab's DevTools console, register it under App Check > Apps > Manage debug tokens, and keep it private. Don't disable enforcement, and don't enable billing or upgrade to Blaze without approval. Confirm in AI Logic that the Gemini Developer API is enabled and that your plan allows Google Search grounding for the chosen model. Then ask me to run the live cited-search test.
2. **Teleprompter live speech (optional):** open the teleprompter from the companion profile and click **Install on-device English speech model** once.
3. **Pick real folders** for the file index when you're ready: `pwsh -File trial.ps1 -Folder <folder1>,<folder2> -Restart`.
4. **Daily use:** Ctrl+Alt+M, then Companion, type the code, click **Pair and start on-device model**, and leave the tab open. Rollback any time: `trial.ps1 -Disable -Restart`.
5. Before making the repository public: commit history and tree were scanned for API keys and private keys (none found). The commit author email is in Git metadata. `firebase-config.local.json`, `.env.local`, the index, transcripts, audio and `demo-files/` are gitignored.

## 7. Changed files and commits

Local commits on `feature/meeting-supporter-trial-v0.1` (not pushed):

```
62f8236 Trial V0.1: README for classic vs trial, third-party notices, cross-drive whisper fix, quieter progress logging
dc05b05 Trial V0.1: teleprompter (adapted promptme-ai alignment), browser e2e, optional dedicated Chrome profile
e66e7ae Trial V0.1: companion page, rules fallback routing, local Whisper defaults, e2e and benchmark tests
4af20ba Trial V0.1: core file index, intent policy, transcript export, loopback bridge, trial popup
(plus the final commit that adds this report and the live on-device test script)
```

New: `src/TrialCore.cs`, `src/TrialUi.cs`, `trial.ps1`, `companion/` (`index.html`, `teleprompter.html`, `style.css`, `src/{companion,classifier,web,align,teleprompter}.js`, `test/*.mjs`, `package.json`, `package-lock.json`), `demo/make-demo-files.ps1`, `tests/{_core.ps1,TestSink.cs,trial-core.tests.ps1,build.tests.ps1,trial-e2e.ps1,whisper-bench.ps1,live-local-asr.ps1,live-ondevice.ps1,browser.e2e.ps1}`, `tests/fixtures/synthetic-meeting.txt`, `THIRD_PARTY_NOTICES.md`, `licenses/Apache-2.0-promptme-ai.txt`, this report.
Changed: `clcx.ps1` (trial hooks; classic behaviour unchanged except the cross-drive local-Whisper fix and `$WhisperModel` now pointing to `D:\AI\models\whisper\ggml-base.en.bin`), `README.md`, `.gitignore`.
Outside the repo: `D:\AI\models\whisper\ggml-base.en.bin`, `D:\AI\chrome-companion\` (Chrome profile with Gemini Nano), `%LOCALAPPDATA%\clcx\trial.json`, `%LOCALAPPDATA%\clcx\trial\file-index.json`.

## 8. Real-world validation, round 1 (2026-11-23 evening)

Three kinds of test are kept apart here:
- **SYNTHETIC**: generated text or audio fed straight into the software (sections 3 and 5).
- **ACOUSTIC**: Windows text-to-speech played through the laptop speakers and picked up by the **real microphone** (teleprompter) or the real system-audio capture (meeting). This exercises the real hardware path, but the voice is not human.
- **LIVE HUMAN VOICE**: you speaking into the microphone. **Not run yet**; `tests/live-voice.ps1` is ready for that session.

### 8.1 Chrome on-device speech recognition

Installed in the companion profile through the page's **Install on-device English speech model** button, a real click. It took **95 s**, and `SpeechRecognition.available({langs:['en-US'], processLocally:true})` went from `downloadable` to `available`. Recognition then ran with `processLocally = true`, and **0 external requests** were seen.

### 8.2 Teleprompter, ACOUSTIC (`companion/test/tp-acoustic.mjs`, analysed with `tp-analyze.mjs`)

The speech was 6 utterances, 44.5 s of audio: paragraph 1, a 6 s pause, paragraph 2, an off-script remark, then paragraphs 4 to 6 with paragraph 3 skipped.

| Check | Result |
|---|---|
| Follows sequential speech | Yes. Interim results move the highlight word by word. |
| Holds during silence | Yes. It never advanced past the last spoken word. The 5 moves during the pause were catch-up to words already said (overshoot 0). |
| Off-script remark | **Moved 6 words.** "...for a second" matched "the second quarter" in the skipped paragraph. It's a small drift, but not zero. |
| Skipped paragraph | Reacquired immediately at "We plan..." (paragraph 4). It was a local match, not the global search. |
| Reaches the end | Yes (86 of 86 words). |
| **Speech-to-scroll lag** | Paragraphs 1 and 2: **3.0 s** from speech start to the first highlighted word, and 3.0 to 4.2 s from speech end to the paragraph's last word. Paragraphs 4 to 6: **5.4 to 8.5 s**. The lag **grew during the 45 s run**. Interim results kept arriving word by word, but further behind, so Chrome's on-device recognizer fell behind real time on this laptop. These figures are upper bounds that include the unmeasured start delay of the audio player. |
| Alignment cost | Under 1 ms per update. |

Text-to-speech timing note: SAPI's `AudioPosition` overstated the WAV's length (60.1 s reported vs 44.5 s actual), so all timings above come from the WAV's own energy envelope.

### 8.3 Meeting helper with everything running, ACOUSTIC (`tests/acoustic-meeting.ps1`)

Running together: helper in Trial mode with local Whisper `base.en` (15 s chunks), companion with Gemini Nano, and the teleprompter tab listening, all in the same Chrome profile. The 16 fixture lines were played as speech through the speakers (104.6 s by SAPI; real audio about 75 s).

| Measurement | Result |
|---|---|
| **Speech-to-file-card**, "Could you pull up the Q3 budget report?" | **18.6 s** (end of the spoken sentence to the card) |
| **Speech-to-file-card**, "...where did I save the presentation from Friday?" | **20.7 s** |
| Where the time goes | Waiting for the 15 s chunk to close, then **4 to 13 s Whisper per chunk** (1 s when it ran alone earlier), then 3 to 5 s Nano classification, then under 15 ms search. |
| On-device decisions | 16 lines: 2 correct file cards; repeated request suppressed; IEA request classified WEB and held back (`cloud_disabled`); 2 model mistakes refused by the policy; 0 wrong cards. |
| Nano latency under load | median **4.6 s** (17 calls; 3.1 s for the first calls rising to 5.5 s), vs 3.2 s with nothing else running. Cold start 29.5 s. |
| Teleprompter during the meeting | The tab ended with `speech error: no-speech` and gave no usable measurement while the meeting ran. Not diagnosed; recorded as a failure. |
| Network | 0 external requests from the companion profile. |

**CPU and RAM in the same run**, sampled about every 0.7 to 1.7 s. Percentages are of all 12 logical cores.

| Process group | Idle (all loaded, before the meeting) | During the meeting, average | During the meeting, max |
|---|---|---|---|
| Helper (pwsh + C#) | 0.0% CPU, 145 MB | 0.4%, 106 to 163 MB | 2.2% |
| FFmpeg / whisper.cpp (per chunk) | none | 1.1% avg | 6.8%, 528 MB |
| Companion Chrome (13 processes: Nano + speech + 2 tabs) | 3.4 GB | 12.0%, 3.5 GB | 29.9%, 3.6 GB |
| Whole system | 49% CPU, **278 MB free RAM** | 50% CPU, 736 MB free | **100% CPU** peaks |

**Finding: the 16 GB laptop is at its memory limit.** The companion's Chrome holds about 3.4 to 3.6 GB once Gemini Nano and the speech model are loaded. The rest of the machine was already heavily used: Claude desktop processes about 1.7 GB, Edge 1.2 GB, your normal Chrome 0.8 GB, plus WSL and Docker. Free RAM dropped to 278 MB, and Whisper chunk times rose 4 to 13x. With the companion closed, free RAM was 5.1 GB. No component crashed, and the transcript was complete (21 lines). But latency targets in the single-digit seconds are not reachable on this machine with all of this open.

### 8.4 Not done yet in this round

- **Live human voice**: teleprompter and meeting. Run `pwsh -NoProfile -File tests\live-voice.ps1` (about 6 minutes, you at the laptop).
- The **microphone ("Me") path** with a real voice. In acoustic tests the laptop mic picked up the speakers too quietly to produce "Me" lines; all lines came from system audio.
- No architecture changes were made, as you asked. Candidate fixes to discuss after the human-voice baseline: shorter Whisper chunks; one Prompt API session reused instead of one per call (this needs a Firebase SDK option or a change upstream); running the teleprompter and the meeting at different times; closing other heavy apps.

## 9. Round 2: harness and startup fixes (2026-11-23 night, branch `optimization/meeting-supporter-v0.2-preflight`)

### 9.1 Root causes of the failed V0.2 runs

| Symptom | Root cause (from the helper log and a reproduction) | Fix |
|---|---|---|
| `Start failed: signal is aborted without reason`, and `classifier initializing` never appeared | The companion's `api()` aborted every bridge call after 10 s with `abort()` and no reason. The pairing request reached the helper late: the helper finished it at 20:00:11, after the page had already given up (the log shows `IOException: ... aborted by software` when the helper tried to answer). The page then reported a bridge timeout as a startup failure, and labelled it `ON_DEVICE_UNAVAILABLE`. | Startup now runs in named, timed stages: pair, report-start, config, firebase, availability, create-model, initialize, download, warm-up, report-ready. Every bridge error is labelled `bridge_timeout`, `bridge_unreachable` or `bridge_http_NNN`, together with the request that failed. Only model-side failures become `ON_DEVICE_UNAVAILABLE`. Pairing waits 45 s, because the code is single use, and other calls wait 15 s. **Reproduced and verified** with a stalled stub helper in `companion/test/bridge-timeout.e2e.mjs`: it now fails at stage `pair`, kind `bridge_timeout`, after 45 s, and runs no model stage. |
| Stopping a meeting at 19:59:02 finished at 20:03:03 (4 min), and the next Ctrl+Alt+M did nothing | `FinishTrial` opened the transcript with `Process.Start` **on the UI thread**, and shell activation blocked that thread for 4 minutes. `meeting` stayed non-null, so the harness's next blind Ctrl+Alt+M just called `Stop()` on the stopping meeting, which did nothing. | The meeting is marked finished first, and the transcript opens on a background task. A toggle during a stop is now refused with a log line and a notification. `trial-e2e.ps1` verifies stop-to-idle in 4.9 s, plus two back-to-back cycles. |
| `live-voice.ps1` line 39: null `$panel` | The meeting started at 20:07:36, but audio capture only began at 20:07:48 and the popup wasn't up within the script's fixed 3 s wait. Under memory pressure the helper's UI thread was slow. | New `tests/_helper.ps1`. It checks the helper process, Trial mode, a fresh state file, the meeting state (idle, running or stopping), popup discovery with a timeout, and the pairing code with an explicit error. `Start-Meeting` and `Stop-Meeting` wait for confirmed state, and every script ends with `Reset-Meeting` in a `finally` block. All five live scripts use it. |
| `companion.ready` written after `Start failed` | `acoustic-companion.mjs` treated "finished" as "ready". | It now waits for either `ready` or `failed`. Only `ready` together with `paired` writes `companion.ready`. A failure writes `companion.failed` (stage, kind, message, stage timings, page log; no code or token) and exits with code 2. The PowerShell side then also requires the helper's own `on_device_ready` before measuring. |
| 20:07 meeting: zero transcript lines | No speech was captured. Live-voice part 2 had crashed at line 39 before prompting you, so the meeting recorded about 100 s of silence until it was stopped manually at 20:09:27. The old helper logged nothing for silent chunks. | The helper now logs each chunk separately: duration, RMS level, number of loud 100 ms windows, then "transcribe" or "silent, skipped", and then Whisper's result. The round-2 run shows all three stages per chunk (9.3). |
| Trial transcripts in OneDrive | `MyDocuments` is redirected to a OneDrive folder on this machine. | Trial now writes to `transcriptDir`, default `D:\AI\WatchdogPrivate\Transcripts`, configurable with `trial.ps1 -TranscriptDir`. `trial.ps1 -Status` warns if the path looks synced. Classic mode still uses `Documents\Meeting notes`. **Three empty leftover Trial files** (headers only, no speech) from the failed runs remain in the OneDrive `Meeting notes` folder, left for the operator to delete. |

Also added:
- The bridge logs per-request timings for slow or aborted requests: read, handle, total, and thread-pool size. Idle pre-connections are no longer logged as errors.
- A new pairing resets the classifier state, so a fresh companion never inherits the previous one's `on_device_ready`.
- The helper writes `%LOCALAPPDATA%\clcx\trial\state.json` every 2 s, off the UI thread. It contains no codes, tokens or text.
- A UI-thread stall over 6 s is logged.
- `trial.ps1 -OpenTranscript off` is available for test sessions.

### 9.2 Regression results (this round)

| Suite | Result |
|---|---|
| `tests/trial-core.tests.ps1` | 94/94 |
| `tests/build.tests.ps1` | PASS |
| `npm test` (aligner, classifier, grounding, V0.2 preflight) | 15/15 |
| `tests/browser.e2e.ps1` (real Chrome) | 20/20, including the new staged-diagnostics checks |
| `companion/test/bridge-timeout.e2e.mjs` (real Chrome) | 6/6 |
| `tests/trial-e2e.ps1` (running helper, synthetic transcriber) | 19/19, including private transcript folder, quick stop and back-to-back cycles |
| Classic rollback | `trial.ps1 -Disable -Restart`: helper reports "Ctrl+Alt+M starts meeting assist", bridge port closed; re-enabled afterwards |
| `trial.ps1 -Restart` | fixed: it could silently start nothing when the new copy lost the race for the old instance's single-instance mutex. It now waits for the mutex and the task to clear, and retries once. Two consecutive restarts verified (23 s each with no recompile; the first start after a code change compiles for about 2 minutes). |

### 9.3 Acoustic rerun after confirmed `on_device_ready`, **load NOT matched**

The rerun started only after the companion reported `ready` and the helper saw `on_device_ready`. Companion startup: pair 22 ms, config 7 ms, firebase 3 ms, availability, create-model, initialize and download about 1 ms each (the model was already installed), **warm-up 32.0 s**. The V0.2 preflight was active.

The machine was **much busier than in round 1**: 1.2 GB free RAM before the run and 59% system CPU while idle. Background processes included Claude about 2.5 GB, WSL 1.4 GB, a Python process 1.2 GB and ChatGPT 1.0 GB. These numbers are **not comparable** to section 8.3. I'm recording them as a load-sensitivity data point, not a new baseline.

| Measurement | Round 2 (heavier load) | Round 1, section 8.3 |
|---|---|---|
| Speech-to-file-card, Q3 budget report | **34.6 s** | 18.6 s |
| Speech-to-file-card, presentation from Friday | **42.4 s** | 20.7 s |
| Gemini Nano per call | 15.6 s and 19.3 s; the IEA line **timed out at 20 s** (no web decision) | median 4.6 s |
| Nano calls avoided by V0.2 preflight | 11 of 14 lines answered locally as NO_ACTION | n/a |
| Whisper per 15 s chunk | 2 to 9 s | 4 to 13 s |
| Chunk diagnostics | "Them" chunks rms 0.06 to 0.11, transcribed. "Me" chunks mostly rms ≤ 0.0002, skipped. One "Me" chunk at 0.015 was transcribed (speaker bleed). | n/a |
| Companion Chrome | about 3.0 GB idle; helper 207 to 226 MB | 3.4 to 3.6 GB |
| Network | 0 external requests | 0 |
| Teleprompter in the same Chrome | listening; heard the speech (classified off-script, as expected for meeting audio) | no reading |

**Conclusion:** the harness now produces valid runs, or fails with a named stage. Latency on this laptop depends heavily on everything else running. A matched-load baseline needs a quieter machine: close WSL/Docker, ChatGPT, extra Claude windows and stray Python, then rerun `tests/acoustic-meeting.ps1` back to back for V0.1 (`git stash` the preflight, or check out `e730186` for the companion) and V0.2.

### 9.4 Human-voice teleprompter run (`tests/.work/voice/teleprompter.json`, your session at 20:06), re-analysed

The old analysis counted a paragraph as "reached" when the highlight passed its end, so 86/86 meant "crossed", not "followed". With the corrected analysis (`followed` = share of the paragraph's words the highlight actually stood on):

| Paragraph | Words | Positions inside | Verdict |
|---|---|---|---|
| 1 "Good morning..." | 11 | 0 | jumped over |
| 2 "Revenue..." | 18 | 1 | crossed, barely followed |
| 3 "Operating costs..." (the one to skip) | 18 | 16 | **followed: it was read aloud**, so the skip was **not exercised** |
| 4 "We plan to hire..." | 17 | 10 | followed |
| 5 "Finally..." | 13 | 5 | followed |
| 6 "Thank you..." | 9 | 3 | followed |

- One 28-word jump at 11.5 s took the highlight from the start to the end of paragraph 2 in a single step. Recognition was late: the first final result was "What to review" at 4.7 s, and nothing usable came until 11.5 s. That is where the reported 14.2 s start delay comes from.
- A second jump, 71 to 81, skipped the end of paragraph 5.
- Final results arrived up to about 10 s after the words were spoken.

So the skip/reacquire behaviour is **verified only acoustically** (section 8.2), not with a human voice. Please redo part 1 and skip paragraph 3 entirely.

## 10. Matched-load benchmark: V0.1 vs V0.2 (2026-11-24, 02:49 to 03:10 KST)

**Setup.**
- Machine quieted by you: WSL/Docker, ChatGPT and extra browsers closed.
- Every trial: identical TTS WAV (sha256 prefix `BAE48CE245EE`, same voice and text: the 16-line fixture, about 75 s of audio). Local Whisper `base.en` with 15 s chunks. Companion in the D: profile, teleprompter off. Same helper process and settings.
- V0.1 = the V0.2 companion built with `--define:__WD_PREFLIGHT__=false` (no Nano preflight). The harness checks the bundle before each trial.
- Order V0.1, V0.2, V0.1, V0.2, V0.1, V0.2, so background drift hits both variants equally. Each trial records a 15 s baseline first.
- Script: `tests/benchmark.ps1`. Raw data: `tests/.work/bench/20261124-024925/`.
- A first run (02:27) was invalid for V0.1: the build flag was not applied, so all 6 trials ran V0.2. Its 3 V0.2-labelled trials agree with the table below (Q3 7.1/7.8/8.1 s, Friday 10.6/12.0/10.1 s). The harness bug is fixed.

**Baseline before each trial:**

| | V0.1 trials | V0.2 trials |
|---|---|---|
| System CPU, 15 s average | 5.9 / 7.0 / 8.8 % | 6.8 / 7.7 / 11.2 % |
| Free RAM | 6200 to 6419 MB | 6273 to 6637 MB |

**Results.** Each value is from one trial. Medians are over 3 trials; P95 is shown only where there are 10 or more samples.

| Measurement | V0.1 (no preflight) | V0.2 (preflight) |
|---|---|---|
| Speech-to-file-card, "Q3 budget report" | 14.2, 14.0, 13.8 s (median 14.0) | **7.7, 7.5, 7.9 s (median 7.7)** |
| Speech-to-file-card, "presentation from Friday" | 13.3, 14.2, **no card** (median 13.8 of 2) | **11.0, 10.3, 10.9 s (median 10.9)** |
| All cards | n=5, median 14.0 s | n=6, median 7.9 s |
| Nano calls per meeting (16 lines) | 16, 16, 12 | 5, 5, 5 |
| Preflight skips | 0 | 11, 11, 11 |
| Nano timeouts (20 s) | 0, 0, **1** (trial 5: the Friday line timed out, so no card) | 0, 0, 0 |
| Warm Nano call | n=44, median 3290 ms, P95 3719 ms, max 4753 ms | n=15, median 3432 ms, P95 3629 ms |
| Cold start (first Nano prompt after Chrome launch) | 21.5, 27.7, 38.0 s | 23.6, 24.5, 28.3 s |
| Whisper "Them" per 15 s chunk | n=18, median 3206 ms, P95 3638 ms | n=18, median 3093 ms, P95 3834 ms |
| System CPU during the meeting (average) | 15.7 / 17.6 / 18.6 % | 14.4 / 14.6 / 14.7 % |
| Lowest free RAM during the meeting | 2441 to 2708 MB | 2416 to 2788 MB |
| Network | 0 external requests | 0 external requests |

**Where the time goes (V0.2).** Per request, from the helper log:
- Wait for the 15 s chunk to close: about 0 s for Q3 and about 4 s for Friday, because of where this WAV's sentences fall.
- Whisper on that chunk: 2.7 to 3.6 s.
- One Nano call: about 3.4 s.
- Bridge plus search: under 0.1 s.

V0.1 is slower because it classifies every line, **one at a time**. The request line waits behind the 2 or 3 lines before it from the same chunk, about 3.2 s each, which is +6.3 s for Q3.

**Conclusions, limited to what the data shows:**
- On this fixed input and quiet machine, V0.2 roughly halves Q3 card latency (14.0 to 7.7 s) and cuts Friday by about 3 s.
- V0.2 also avoided 11 of 16 Nano calls per meeting, and had no timeouts in 3 trials (V0.1 had 1 in 3).
- CPU during the meeting was about 3 percentage points lower. RAM was unchanged.
- Cold start is about 21 to 38 s in both variants. Warm Nano latency per call is the same (about 3.3 to 3.4 s); the preflight saves calls, not time per call.
- **Caveat:** in this WAV the Q3 sentence happens to end right at a chunk boundary. With real speech, the chunk-boundary wait averages about 7.5 s (anywhere from 0 to 15 s), so real requests should expect roughly 11 to 22 s on V0.2 until the chunking changes.

### 10.1 Proposed smallest change to cut speech-to-file-card latency (not implemented)

The largest remaining and most variable cost is **waiting for the fixed 15 s chunk to close** (0 to 15 s). Whisper (about 3 s) and Nano (about 3.4 s) are each smaller and roughly fixed.

**Proposal: cut chunks at speech pauses.** Close the current chunk when the audio has been quiet for about 700 ms after at least 1.5 s of speech, and still at the 15 s maximum. This is one change in `AudioSource`/`Rotate` in the helper: the level is already computed per 100 ms window, and the same single Whisper process stays. **No concurrent Whisper instances.**

Supporting measurements: `tests/whisper-bench.ps1` on the quiet machine, same 58 s synthetic speech.

| Chunk length | Average per chunk | Word error rate |
|---|---|---|
| 2 s | 1.69 s | 0.21 |
| 3 s | 1.47 s | 0.07 |
| 5 s | 1.48 s | 0.03 |
| 15 s | 1.86 s | 0.00 |

- Each Whisper run has a fixed cost of about 1.4 to 1.5 s (mostly model load). Shorter chunks cost about the same per run, so total CPU rises with the number of chunks.
- Cutting by **time** at 2 to 3 s raises WER sharply, because words get split. Cutting at **pauses** avoids mid-word cuts.
- Expected effect, an estimate to verify: boundary wait drops from 0 to 15 s to about 0.7 s, giving about 0.7 + 3 + 3.4 ≈ **7 to 8 s for any sentence position**. The cost is about one extra Whisper run (about 1.5 s of CPU) per utterance.
- Verification before adopting: the same A/B harness with the current helper vs pause-cut. Add WER on the transcript and Whisper CPU-seconds per audio-second, and test a continuous talker who never pauses (falls back to the 15 s cap).

Not proposed now:
- Concurrent Whisper (CPU and RAM feasibility not benchmarked; you asked not to).
- A reused Nano session (needs an SDK option).
- A smaller Whisper model (base.en is already the smallest English model with low WER here).

## 11. Same-clause rule promoted to V0.2 (2026-11-25)

Approved by the operator on 2026-11-25. The cooldown, pause-aware chunking and harness experiments stay on their own branches; only the rule itself was brought here. The evidence (decoy reproduction of the false positive, and an independent A/B of the rule in quiet and video-call load conditions) is in sections 13 and 14 of the report on `experiment/cooldown-policy`.

**Change:**
- `IntentPolicy.SameClauseRule` is now **on by default**. A file request proposed from speech is allowed only if one clause (split at `. ? ! ;` and commas) holds the request cue, the document word and at least half of the query words. Otherwise the request is refused with `cue_and_document_in_different_clauses`.
- **Scope:** only the explicit, classifier-proposed `LOCAL_FILE_SEARCH` pathway. Manual lookups and web search are not affected. Future implicit file-reference detection (for example an exact file name said in passing) must be a separate pathway and must not go through this rule.
- **Rollback:** `trial.ps1 -SameClause off -Restart` writes `"sameClauseRule": false` to `trial.json`. `trial.ps1 -Status` shows the state. At meeting start the helper logs "same-clause rule for file requests: on" (or "off (rollback)").
- **Unchanged:** global 8 s cooldown, fixed 15 s chunks, Classic mode.

**Verification on this branch:**
- `tests\trial-core.tests.ps1`: 108 passed, 0 failed. This includes 15 new checks:
  - the rule is on by default
  - with the rule on, the merged and comma-joined decoy segments and the "where is the conference … agenda" pair are refused
  - six real requests from the fixtures are still allowed
  - rollback restores the old behaviour
  - manual and web lookups are out of scope
- `tests\build.tests.ps1`: PASS. Companion `npm run build`: OK.
- Live helper restart check: a short meeting with the default config logged "on". After `-SameClause off -Restart` it logged "off (rollback)". The helper was then restored to the default (on). The test transcripts were removed.
- No acoustic benchmark was rerun here, as the operator instructed.

## 12. Implicit file references (Phase 1 completion sprint, WP2; off by default)

This is a new pathway, separate from the explicit request pathway (classifier, `IntentPolicy`, same-clause rule). It offers a file card when a meeting line names an indexed file exactly, without a request.

**How it works.** `Watchdog.ImplicitFileRefs` in `src/TrialCore.cs` runs on each transcript line, on the meeting worker thread, before classification. Matching is deterministic and local:
- **Normalisation:**
  - Spoken extensions ("dot csv", "dot x l s x") are turned into ".csv" and ".xlsx".
  - The text is split into sentences at `? ! ;` and at "." followed by a space. A dot inside a file name does not split.
  - Text is tokenised like file names: case, spacing, `_ - .` and camelCase are ignored.
- **Match rule:**
  - The file's whole title (its name without the extension) must appear as consecutive words.
  - Without the extension spoken, the title must be distinctive: 3 or more words, a number, or a word that is not generic. "Meeting notes" alone is not enough; "Meeting notes.md" is.
  - There is no semantic or partial matching.
- **Overlapping titles:** a longer title wins over one it contains ("Q3 Budget Report v2" over "Q3 Budget Report").
- **Same title in several files:**
  - A spoken extension can narrow the candidates down.
  - If two or more files are still left, an "N files named …" card lets the user choose. Nothing is picked or opened.
- **Suppressed, logged with the reason:**
  - `repeat`: the same unchanged file (path, modified time and size) was already offered, by either pathway. The explicit card marks its file as shown.
  - `context_unavailable`: the mention's sentence says deleted, missing, unavailable, not relevant, ignore, and similar.
  - `extension_mismatch`: ".pdf" was said and only a ".csv" has that title.
  - `explicit_request`: the sentence has a request cue and a document word. The explicit pathway owns it, so there is no double card.
- **Scope and privacy:**
  - It only uses the `FileIndex` snapshot, which only holds the user's chosen folders.
  - A file missing on disk is never offered.
  - No file content is read.
  - The log records status, reason and file id, never meeting text.
  - The UI reuses the file card, labelled "mentioned"; opening still needs a click.
- **Config:** `trial.json` key `implicitFileRefs` (default false). `trial.ps1 -ImplicitFiles on|off`, and `-Status` shows it. At meeting start the helper logs "implicit file references on/off".

**Tests:** 22 checks in `tests\trial-core.tests.ps1`, section I. All files are synthetic, in a temporary folder. They cover:
- exact title with extension
- normalisation of case, punctuation and spoken extension
- longest title wins
- extension mismatch
- an ambiguous title (two folders), its non-repetition, and resolution by extension
- repeated mention, and a new offer after the file changed
- five non-file or partial references, including a file outside the indexed folders
- a generic title only with its extension
- "deleted" and "not relevant" context
- a missing file
- explicit-request compatibility: the implicit pathway steps aside, the explicit policy still allows the request, and a later mention after the explicit card is a repeat
- no open, share, write or delete operation on the class

Full suite: 130 passed, 0 failed. `tests\build.tests.ps1`: PASS.

**Live check (synthetic transcriber, `tests\fixtures\implicit-meeting.txt`, demo-files index, companion not paired so the explicit path used the rules fallback).** The helper log showed one result per line:

| Line | Result |
|---|---|
| "Let's review the Q3 Budget Report.csv first." | match, card |
| The same file again | suppressed (repeat) |
| "The Hiring plan 2027 still needs sign-off." | match, card |
| "The Q2 Budget Report.csv was deleted, so ignore it." | suppressed (context_unavailable) |
| "Could you pull up the team offsite agenda?" | suppressed (explicit_request); the explicit path showed its card |
| "We need a better hiring process anyway." | nothing |

The helper was restored to defaults afterwards (implicit off, local transcriber) and the test transcript was removed.

**Not verified:**
- I did not visually inspect the new "mentioned" and ambiguous cards on screen. Taking a desktop screenshot needs a permission prompt, and the operator was away.
- Behaviour on real Whisper output from human speech is untested. Whisper may write "Q3 budget report dot CSV" or drop the extension; the spoken-extension rule covers the first case.
- The feature stays off by default until the operator has tried it.

## 13. Teleprompter functional review (Phase 1 completion sprint, WP3)

I worked from saved evidence and deterministic tests only. **There was no new live human-voice run, so nothing here is verified with a live human voice.**

### What the saved human-voice run actually shows

I rebuilt the run's recognition events from `tests/.work/voice/teleprompter.json`. The page logs only the last 120 characters of each result; `rebuildResults` stitches the overlapping tails back together. I then replayed the events through the tracker.

- **The 28-word jump at 9.4 s (section 9.4) was not caused by speech recognition.** The page's recognition text did not change at that moment. The previous result was the final "What to review" at 2.6 s, and the next was "Revenue" at 12.4 s. The tracker cannot move without a recognition result, so this was a position change from outside the tracker. A click on the script or a keypress is most likely: a click that only meant to focus the window also moves the position.
- I cannot confirm what happened, because the old harness did not record manual navigation. The page and the live harness now log clicks and arrow keys, tag every move with its cause (`local`, `reacquired` or `manual`), and leave manual moves out of the verdicts.
- **After that, recognition, not alignment, limited following.**
  - Paragraph 1 was recognised as "What to review", so no tracker can follow it.
  - The words "policy, which takes effect in January. Thank you, and" were never returned by Chrome's recognizer. The highlight then lands correctly at "let's", which is a jump over words with no recognition, not a misalignment.
- **Replay of the same events from the top of the script (no manual move):**

| Paragraph | Old tracker | Fixed tracker |
|---|---|---|
| 1 | crossed without following | the same (misrecognised) |
| 2 | followed 0.76 | followed 0.71 |
| 3 | followed 0.94 | followed 0.94 |
| 4 | followed 0.69 | followed 0.63 |
| 5 | followed 0.42 | followed 0.42 |
| 6 | followed 0.38 | crossed, barely followed 0.25 |

- **Jumps over 8 words:**
  - Old tracker: 0→12 and 71→81, each on a single word.
  - Fixed tracker: 0→14 and 71→83, each one recognition result later, on at least two words.
- On this run the fixes change little; they matter in the cases below.

### Defects found and fixed (`companion/src/align.js`, `companion/src/teleprompter.js`)

1. **Recent-speech buffer filled with copies.** Chrome's interim results are cumulative, and the page passed each one to `feed()`, which appended it again. After one sentence, the 12-word buffer held repeated copies of the same words (10 distinct words out of 12).
   - Fix: a new `hear(text, isFinal)` replaces the interim of the same utterance instead of appending it, and commits it on the final result. A result with no new words never moves the highlight.
   - `feed()` keeps its meaning (one complete utterance) for the simulated speaker.
2. **One recognised word could jump the highlight ahead.** At "Finally…", the first interim "we" of a repeated earlier sentence moved the highlight 15 words forward, to the wrong place.
   - Fix: a move of more than 4 words ahead needs at least two spoken words (`SHORT_MOVE`). Small moves on one word are unchanged.
3. **Going back more than 8 words was never reacquired.** The local search looks back 8 words. The global search only accepted targets more than 15 words away. A passage repeated 9 to 15 words back fell between the two.
   - Before fix 2, this was hidden by the wrong forward jump.
   - Fix: "far" now means outside the local search, in either direction. It still needs the two-step confirmation.
4. **Final results ignored after the recognizer restarts.** This was found by reading the code, not observed in the saved run, which never restarted.
   - Chrome ends a session after silence, and the page starts a new one. Result indexes restart at 0, but `lastFinalIdx` kept the old value, so every later final was dropped.
   - Fix: reset it, and drop the unfinished interim, in `onstart`.

**Preserved:** click-to-position, Up/Down paragraph navigation, holding during silence, off-script rejection, and the confirm-twice rule for far jumps. These are all checked by the existing tests and the real-Chrome e2e.

### Evaluation now keeps three things apart (`companion/test/tp-metrics.mjs`, used by tests and `voice-teleprompter.mjs`)

- **crossed:** the highlight got past the paragraph's last word.
- **followed:** the share of the paragraph's word positions the highlight actually stood on.
- **reacquired:** the highlight arrived by a jump of more than 8 words. **Correctly reacquired** is only set when the paragraphs actually read are given. For the live harness, set `SPOKEN=0,1,3,4,5` when the reader skipped paragraph 3 as instructed.

### Tests

- `companion npm test`: 22 passed, 0 failed. 7 are new:
  - interims enter the buffer once, and a re-sent result does not move
  - one word cannot jump ahead
  - a repeated passage further back is reacquired
  - a recognizer restart is handled
  - a late start with ASR errors is followed word by word, with no jump over 15 words
  - the crossed, followed and correctly-reacquired verdicts are kept apart
  - truncated logs are rebuilt
- `tests\browser.e2e.ps1` (real Chrome, simulated speaker): 2 of 2 passed. The page checks inside it, including click and arrow navigation and tracking after a manual jump, all passed.

### Known limits, not fixed here (would need tuning or redesign)

- When the reader skips a paragraph, the first 2 to 3 words of the next one can creep up to 4 words into the skipped paragraph before the reacquire. The test accepts "crossed, barely followed" there, never "followed".
- Words the recognizer never returns cannot be followed. The highlight then catches up in one move. Recognition delay on this laptop (3 to 10 s) is a speed issue and is out of scope while optimisation is frozen.
- **Still open: a human-voice run with paragraph 3 actually skipped.** Run `pwsh -NoProfile -File tests\live-voice.ps1` with `SPOKEN=0,1,3,4,5`. Until then, skip and reacquire is verified only with the simulated speaker, the acoustic TTS run and the replays.

## 14. Cloud search readiness audit (Phase 1 completion sprint, WP4; no live or paid calls)

I checked the source and ran mocked tests. No Firebase cloud call was made, and no credentials, billing or App Check settings were touched.

| Requirement | Finding | Evidence |
|---|---|---|
| Cloud search off by default | **Yes.** The popup's "Cloud search" box starts unticked in every meeting (`TrialUi.cs`). `IntentPolicy.CloudEnabled` defaults to false and is set from that box at each decision. The bridge reports `cloudEnabled` from the same box. | new test "web search is off by default in the policy" |
| Only explicitly approved queries go to the cloud | **Yes, with one gap fixed.** The companion calls the cloud only for a decision the helper returned as `allowed` for `WEB_SEARCH`. That decision requires consent, a web request cue, a query grounded in the line, the 8 s cooldown, deduplication and at most 5 per meeting. **Gap:** the bridge accepted `/api/web-result` for any event, so the popup could show a WEB card for a search the policy never approved. **Fixed:** the bridge now records approved web searches with their query. A result is accepted only for an approved event with exactly that query, and once. | 4 new bridge tests: unapproved refused, different query refused, approved accepted once |
| No raw transcript or file contents uploaded | **Yes.** The cloud prompt is one fixed sentence plus the approved query (at most 80 characters). The companion receives a short line window over loopback, never the transcript. File contents are never read. Classification stays `ONLY_ON_DEVICE`. App Check and reCAPTCHA load lazily, on the first cloud search only. | test "only the short approved query is sent" checks the exact prompt; existing bridge tests |
| App Check problems reported clearly | **Yes in the companion; now also in the popup.** Missing site key: "App Check is not configured…". Localhost without the debug provider: a message pointing to the debug provider and not to reCAPTCHA. An invalid or unregistered token comes back as an API error. **Fixed:** before, a failure only appeared in the companion tab's log and the popup stayed silent. Now the companion reports it, and the popup shows "Cloud search failed: <reason>". | test "App Check misconfiguration is reported clearly"; bridge test "failed approved search can be reported" |
| Model and grounding not assumed valid | **Partly.** The model name is a free-text field defaulting to `gemini-3.6-flash`. Nothing checks it, and the code does not claim it exists or supports the `googleSearch` tool: an invalid model or unsupported tool surfaces as "Web search failed". **That default has never been verified against a live API.** | test "missing model, API errors and offline fail as errors" |
| Source links come from grounding metadata only | **Yes.** Sources come only from `groundingMetadata.groundingChunks[].web.uri`, and only https. Links in the answer text are shown as plain text, never as sources. "Grounded" needs sources and grounding supports; otherwise the card says "NOT verified". | tests "no grounding metadata means no citations…", existing grounding test |
| Offline, consent refused, service unavailable | **Safe.** Without consent the policy returns `cloud_disabled`: no query is handed out, and the popup suggests ticking the box (rate-limited to one note a minute). Offline or API errors are caught and reported, with no card and no fabricated answer. If the box is unticked before a result arrives, the helper ignores the result. | bridge test "without consent… no query is handed out"; mocked failure tests |

**Changed files:**
- `src/TrialCore.cs`: approved-web-search check on `/api/web-result`
- `companion/src/companion.js`: reports failures to the helper
- `companion/src/web.js`: injectable model factory, for tests only
- `clcx.ps1`: popup note on failure

**Tests:**
- `trial-core`: 137 passed, 0 failed, including 7 new cloud checks.
- companion `npm test`: 26 passed, 0 failed, including 4 new mocked cloud tests.
- `build.tests`: PASS.

**Manual steps still needed for one real cloud-search test.** Each step is the operator's; none were done here.
1. **Firebase console, project `intelligent-watchdog` (Spark plan):**
   - Enable the Firebase AI Logic **Gemini Developer API**, which needs no billing.
   - Confirm a current model that supports Google Search grounding, and type it into the companion's model field. The default `gemini-3.6-flash` is unverified.
2. **App Check:**
   - Create a **reCAPTCHA Enterprise** key for the web app, and put `recaptchaEnterpriseSiteKey` in `companion/firebase-config.local.json` (gitignored).
   - For localhost, add `"appCheckDebug": true` there. Do **not** add localhost to the reCAPTCHA domains.
3. Open the companion and pair it. On the first cloud search, the SDK prints a debug token in the companion tab's DevTools console. Register it under App Check > Apps > Manage debug tokens, and keep it private.
4. Leave App Check enforcement for the AI Logic API in "monitor" until the first call succeeds, then enforce.
5. **Run the test:**
   - Start a meeting and tick **Cloud search**.
   - Say "Can we find the latest IEA electricity forecast?" (synthetic wording, no private data).
   - Expect a WEB card with a source link, or "Cloud search failed: <reason>" in the popup.
6. Check the Firebase usage page afterwards. The Spark plan quota applies; Blaze is not needed and was not enabled.

## 15. Phase 1 completion sprint summary (2026-11-25)

All work is on `optimization/meeting-supporter-v0.2-preflight`, in **local commits, not pushed**: `fd488ff`, `d1433a5`, `ddb853e`, `254e1d0` and the design-doc commit. The only push was the approved one: `experiment/cooldown-policy` = `3a8e73a`. No merge to main, Classic mode unchanged, no performance work.

**Flags and rollback (`trial.ps1`, then `-Restart`):**

| Flag | Default | Rollback |
|---|---|---|
| `-SameClause on\|off` | on | `-SameClause off` |
| `-ImplicitFiles on\|off` | off | `-ImplicitFiles off` |
| Cloud search | off; per-meeting box | unchanged |

The whole trial still rolls back with `-Disable -Restart`.

**Phase 2 design:** `docs/PHASE2_WORKSPACE_DESIGN.md`. It covers Drive via `drive.file` and the Picker, then Docs, Sheets and Slides on the same grant, then read-only Calendar; writes only behind approval cards. Workspace retrieval is kept separate from Gemini inference, and the console steps are listed.

**Remaining Phase 1 items that need the operator:**
1. Human-voice teleprompter run with paragraph 3 actually skipped (`tests\live-voice.ps1`, `SPOKEN=0,1,3,4,5`).
2. One real cloud-search test (section 14 steps). The default model name is unverified.
3. Try implicit file references on real speech and look at the new cards. Then decide whether to turn them on by default.
4. Approve real folders to index; it is still the demo folder only.
5. Approve pushing the sprint commits.

**Known functional limits, not addressed (out of this sprint's scope):**
- Explicit requests missed by `query_not_in_transcript`, where Nano's query is not grounded in the spoken line.
- Requests split by the 15 s chunk boundary.
- Teleprompter creep of up to 4 words into a skipped paragraph.