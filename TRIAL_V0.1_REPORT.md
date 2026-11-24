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

## 11. Pause-aware chunking experiment (branch `experiment/pause-aware-chunking`, 2026-11-24 03:30 to 06:20 KST)

**What was built (opt-in; fixed 15 s stays the default and the rollback):**
- `trial.ps1 -ChunkMode pause -PauseMs 700 -MinChunkSec 3`.
- Each capture source tracks speech per 100 ms window (`Watchdog.LevelTracker`). The noise floor uses minimum statistics: the quietest window of the last 8 s.
- A 100 ms timer cuts the chunk when every source has been quiet for `PauseMs`, the chunk is at least `MinChunkSec` long, and it holds at least 300 ms of speech; it always cuts at the 15 s cap (`Watchdog.PauseChunker`).
- Cuts land only inside silence, except at the cap. Wall-clock timestamps, Me/Them separation, transcript order, the single Whisper worker (no concurrency) and local-only processing are unchanged.
- The log now records each rotation's length, reason and queue depth, and each chunk's wait before transcription.

**How it was tested.** Same TTS voice and the same files in every configuration:
- Fixtures in `tests/fixtures/chunking`: ordinary conversation, short utterances, pauses of 400 to 900 ms inside sentences, continuous speech, and "noisy" (conversation under pink noise, with 10 s of noise first).
- **Offline:** `tests/chunk-sim.ps1` replays the helper's exact decision code on recorded audio and runs the helper's own Whisper command chunk by chunk. It measures WER, lost and duplicated words, whether each request stayed in one segment, transcript-ready time with a single-worker queue, and CPU.
- **Live:** `tests/chunk-bench.ps1` plays the audio through the speakers into a real Trial meeting with Gemini Nano, alternating configurations, with a 15 s baseline before each.
- 106/106 core tests, including 11 new chunking unit tests. Build, JS 15/15 and browser e2e all pass. Classic and fixed modes are unchanged.

### 11.1 Offline (no playback; transcript-ready latency, which excludes Nano and the card)

| Fixture | fixed 15 s | pause, min 1.5 s | pause, min 3 s | pause, min 5 s |
|---|---|---|---|---|
| conversation: ready median / max | 7.4 / 15.4 s | 1.9 / 2.6 s | 1.9 / 2.8 s | 2.8 / 6.8 s |
| conversation: WER (lost, duplicated) | 0.008 (0, 1) | 0 | 0 | 0 |
| noisy: WER (lost, duplicated) | 0.023 (1, 2) | 0 | 0 | 0 |
| mid-sentence pauses: requests kept in one segment | 2/3 | 1/3 | 1/3 | 2/3 |
| continuous speech: ready | 17.1 s | 16.6 s | 17.5 s | 17.7 s (the cap decides; no pause to cut at) |
| Whisper CPU-seconds per audio-second (conversation) | 0.063 | 0.21 | 0.17 | 0.13 |

- No lost, duplicated or truncated words at pause cuts. Fixed cuts inside speech caused the only errors.
- With a 700 ms threshold, a pause of 800 ms inside "Can you open … the team offsite agenda" splits the request. With 1000 ms, all 3 requests stayed intact offline.
- Each Whisper run costs about 1.5 s whatever its length, so pause cutting raises Whisper CPU 2 to 3.5x.

### 11.2 Live, quiet machine (5.4 to 6.2 GB free, 8 to 17% baseline CPU)

| Config (2 rounds) | Card latency median / P95 | Requests found | False cards | Whisper queue wait P95 | Nano P95 | Avg system CPU |
|---|---|---|---|---|---|---|
| fixed 15 s (run A) | 15.3 / 21.2 s | **18/20** | 0 | 0 s | 4.1 s | 15.2% |
| pause 700 ms, min 1.5 s | **7.8** / 10.6 s | 15/20 | 0 | 4.8 s | 8.5 s | 16.8% |
| pause 700 ms, min 3 s | 8.5 / 15.7 s | 16/20 | 0 | 5.1 s | 8.8 s | 16.8% |
| pause 700 ms, min 5 s | 9.3 / 17.0 s | 15/20 | 0 | 0 s | 8.4 s | 15.7% |
| fixed 15 s (run B) | 12.3 / 22.2 s | 14/18 | 0 | 0 s | 8.6 s | 20.3% |
| pause 1000 ms, min 3 s | 8.6 / 27.1 s | **16/18** | 0 | 15.7 s | 9.1 s | 26.9% |
| pause 1000 ms, min 1.5 s | 11.3 / 20.0 s | 14/18 | 0 | 14.1 s | 9.3 s | 22.8% |

- Run B had more background load: ChatGPT was open again, with 7.5 to 16.7% baseline CPU.
- Excluded from the table: continuous speech. Its request timing estimate inside one long run-on utterance proved unreliable (all configurations showed about 37 to 48 s); the offline result above stands.
- Why requests were missed:
  - Split requests at mid-sentence pauses ("Can you open?" + "the team offsite agenda.") became `empty_query`.
  - The policy's **8 s cooldown between any two file lookups** blocked a distinct second request when chunks delivered both within 8 s ("where did I save the presentation from Friday" in conversation and noisy). That is a policy interaction, not a chunking defect.
- Them-line WER stayed between 0 and 0.054 in every configuration. RAM was unchanged (helper plus FFmpeg about 660 MB peak, companion Chrome about 3.24 GB).

### 11.3 Live under realistic load (Phase 4)

Load: `companion/test/meeting-load.mjs` runs a two-party WebRTC call in Chrome, with a 720p camera stream (Chrome's synthetic test camera, real VP8 encode and decode) and a real screen share at 15 fps. The usual background apps were also open (ChatGPT, Claude, Edge, Chrome).

| Config (2 rounds) | Card median / P95 | Requests found | Whisper per chunk median / P95 | Whisper queue wait median / P95 / max | Nano median | Avg system CPU | Them WER median (max) |
|---|---|---|---|---|---|---|---|
| fixed 15 s | **15.0 / 34.4 s** | 12/18 | 3.3 / 25.4 s | 0 / 11.1 / 11.8 s | 4.0 s | **31%** | 0.043 (0.231) |
| pause 1000 ms, min 3 s | 28.5 / 41.6 s | 17/18 | 5.2 / 14.5 s | **10.9 / 49.0 / 54.9 s** | 8.7 s | **43.5%** | 0.062 (0.138) |

- Under load, Whisper on this i5 runs close to, and sometimes slower than, real time. One 15 s chunk took 25 s.
- Pause cutting multiplies Whisper runs (about 1.5 s fixed cost each), so a **backlog builds up**: chunks waited up to 55 s before transcription. That nearly doubles card latency and adds 12 CPU points.
- Pause cutting found more requests (17/18 vs 12/18), because its cuts fall in silence while fixed cuts fall mid-sentence under a slow UI thread. But cards arrived too late to be useful mid-conversation.
- Both configurations showed helper UI-thread stalls under load (up to 8 s; 2 logged in this run), which stretched fixed chunks to 17 to 22 s.
- WER rose for both under load, up to 0.23 for fixed 15 s and 0.14 for pause.
- The first Phase 4 attempt was aborted: a stop hotkey was lost during a UI stall. The harness now re-sends it once, still checking state first.

### 11.4 Recommendation

**Do not promote pause-aware chunking.** On a quiet machine it roughly halves the median card latency (7.8 to 9.3 s vs 12 to 15 s). But:
- Under realistic meeting load it makes latency worse (28.5 vs 15.0 s median) and uses more CPU, because the single Whisper worker can't keep up with the extra runs.
- With a 700 ms threshold it also misses more requests that contain a pause.

Keep **fixed 15 s as the default**. Leave pause-aware chunking as an opt-in, documented experiment (`-ChunkMode pause -PauseMs 1000 -MinChunkSec 3` was the best variant) for machines with CPU headroom.

Smaller next steps the data points to (not implemented):
1. Make the policy cooldown apply only to the same query (duplicates are already suppressed). This caused misses in every configuration, including fixed.
2. Guard against backlog: if a chunk is waiting more than one chunk length, merge pending chunks before transcribing, or fall back to fixed cuts.
3. Run Whisper at below-normal priority, so the UI thread (hotkeys, popup) and Nano stay responsive under load.

Each would need the same A/B before adoption.

## 12. File-action cooldown A/B (branch `experiment/cooldown-policy`, 2026-11-24)

**Variants.** Both run with fixed 15 s chunks (the V0.2 baseline path) and switch with `trial.ps1 -Cooldown`.
- **A (default, unchanged):** 8 s cooldown between any two file lookups.
- **B (`same-query`):** no cross-query cooldown for file lookups. Kept from A:
  - exact repeats are suppressed (`duplicate_query`)
  - the same transcript event is processed once
  - request cue, transcript grounding, `not_a_document`, file-search scope and malformed-output rejection are unchanged
  - web search keeps its cooldown, session limit and cloud-disabled refusal

  Added in B:
  - **near-duplicate suppression:** a request that shares most of its words with a recent one is suppressed. Words containing digits (Q2 vs Q3, 2026 vs 2027) mark a different document, so those are never merged.
  - **same-file suppression:** the same file is not offered twice within 3 minutes.

**Unit tests:** 121/121. 15 new, covering:
- two distinct requests 3 s apart (A blocks the second, B allows both)
- the same ASR segment twice, and the same event twice
- three reworded repeats ("budget report for Q3", "Q3 budget", "... please"), all suppressed
- Q2 after Q3, allowed
- an ambiguous mention and a false-positive statement, both refused
- grounding, `not_a_document`, cloud-disabled, web cooldown and malformed output, all unchanged

**Live A/B.**
- Fixtures: `rapid-requests` (four distinct requests 3 to 4 s apart, a reworded repeat, an ambiguous mention and a false-positive statement), plus conversation, mid-sentence pauses, noisy and short utterances.
- Same TTS audio throughout. A and B alternate, 2 rounds each, under two conditions:
  - **quiet:** you closed the other apps; baseline 3.9 to 11.3% CPU, 6.5 to 6.7 GB free
  - **load:** simulated video call with screen share (`meeting-load.mjs`); baseline 7.7 to 19.5% CPU, 5.3 to 5.7 GB free
- Every miss is traced from transcript line to event, Nano decision, policy decision, file search and card.

| | Quiet A | Quiet B | Load A | Load B |
|---|---|---|---|---|
| Distinct requests served (all fixtures) | 17/26 | **19/26** | 18/26 | **20/26** |
| Rapid-requests fixture only | 3/8 | **5/8** | 4/8 | **5/8** |
| Reworded repeat correctly suppressed | 6/6 | 6/6 | 6/6 | 6/6 |
| False cards on screen | 0 | 0 | 0 | 0 |
| Card latency median / P95 | 13.1 / 22.9 s | 13.1 / 18.9 s | 14.4 / 21.8 s | 15.1 / 19.2 s (max 31.2) |
| Avg system CPU during meetings | 16.6% | 21.2% (baseline differed) | 25.0% | 24.8% |

**Why requests were missed, by cause:**

| Cause | Quiet A | Quiet B | Load A | Load B |
|---|---|---|---|---|
| ASR: request split across a fixed chunk boundary | 3 | 2 | 3 | 2 |
| Classification: preflight said NO_ACTION | 1 | 2 | 1 | 1 |
| Policy: `query_not_in_transcript` | 4 | 3 | 3 | 3 |
| Policy: `cooldown` | 0 | n/a | 1 | n/a |
| Retrieval: wrong file offered | 1 | 0 | 0 | 0 |

Attribution caveat: the trace maps transcript lines to classification events by order. When Whisper merges two sentences into one segment, or splits one, the mapping can shift by one line in a few runs. Chunk-boundary splits are measured from the transcript alone and are reliable.

**Latent false positive B exposes.** "I think it's in the shared decks folder. Can we find the latest IEA …" (two sentences Whisper merged into one segment) was classified as a file request and allowed in 3 of 4 B runs. The cue came from "find" and the document word from "folder". The search found no matching file, so **no card appeared**. In A, the 8 s cooldown usually hid it because a real request had just been served; once (quiet round 1) it put a presentation card on screen. With a richer folder index this could surface a wrong card in B. It is a classification and policy issue, not a cooldown one.

**Recommendation.** B improves distinct-request recall without adding on-screen false cards or resource use:
- +2 of 26 requests in both conditions
- 0 false cards on screen
- repeats still suppressed 6/6
- CPU the same under load

The sample is small (2 rounds each), so I'd call it a **modest, consistent improvement**, not a large one. I recommend promoting B into V0.2, still behind `trial.ps1 -Cooldown` with B as the new default and A one switch away, after one longer run (4 or more rounds) to confirm. The bigger remaining causes are not the cooldown: `query_not_in_transcript` (3 to 4 per run) and fixed-chunk boundary splits (2 to 3 per run).

### 12.1 Remaining load failures (Phase 3, fixed 15 s chunks)

| Component | Quiet | Video-call load |
|---|---|---|
| Requests lost to a fixed-chunk boundary split | 5 of 52 (both variants) | 5 of 52 |
| Whisper time per chunk, median / P95 / max | 1.3 to 1.5 s / 2.6 to 4.6 s / 5.9 s | 2.3 to 2.5 s / 9.0 to 10.9 s / 13.0 s |
| Whisper queue wait before transcription | always 0 s | median 0, P95 0.03 to 0.47 s, max 5.9 s |
| Chunks stretched beyond 16 s by a late timer | 0 of 107 | 0 of 107 |
| Helper UI-thread stalls of 6 s or more | 0 | 1 (4.8 s, during load A) |
| Gemini Nano per call, median / P95 / max | 3.15 / 7.2 to 7.8 / 8.2 s | 3.6 to 3.7 / 9.2 to 9.5 / 10.6 s |

- With this load and fixed chunks, Whisper keeps up and the queue stays near empty. Last night's 55 s backlogs came from pause-aware chunking under a heavier machine state.
- Under load, the latency tail comes mainly from slower Whisper runs (P95 about 10 s) and slower Nano calls (P95 about 9.4 s).
- The largest recall loss that is unrelated to policy is a request cut by a 15 s boundary.

## 13. Longer cooldown A/B with synthetic decoys (2026-11-24)

**Setup.**
- Fixed 15 s chunks, the 8 s cooldown (A) vs same-query only (B). Everything else unchanged.
- Six fixtures: rapid-requests, conversation, a new false-positive fixture, mid-sentence pauses, noisy, short utterances.
- Two synthetic decoy files, added to the demo folder only, that a wrongly accepted request could match: "Shared decks folder index.md" and "IEA electricity forecast notes.md".
- Exact event-to-line tracing from the helper log (time offsets only, no text).
- Quiet: 4 alternating rounds per configuration. Video-call load: 5 rounds for A and 4 for B. The load run stopped once when Gemini Nano failed to start under load (`kErrorUnknown` in warm-up) and was resumed from the next round.

| | Quiet A | Quiet B | Load A | Load B |
|---|---|---|---|---|
| Distinct-request recall | 33/52 (63%) | 38/52 (73%) | 44/65 (68%) | 35/52 (67%) |
| Rapid-request recall | 4/16 (25%) | 10/16 (62%) | 9/20 (45%) | 7/16 (44%) |
| Repeats suppressed | 12/12 | 12/12 | 15/15 | 12/12 |
| False-positive file actions allowed by the policy | 5 | 7 | 5 | 7 |
| Visible false cards | 5 | 7 | 5 | 7 |
| Card latency median / P95 | 12.7 / 17.9 s | 12.6 / 14.5 s | 14.0 / 19.1 s | 15.0 / 20.0 s |
| Nano median / P95 | 3.12 / 3.34 s | 3.14 / 3.26 s | 3.62 / 8.49 s | 3.63 / 7.72 s |
| Whisper per chunk median / P95 | 1.29 / 1.79 s | 1.35 / 1.77 s | 2.06 / 2.95 s | 2.25 / 4.51 s |
| Whisper queue wait max | 0.01 s | 0 s | 0.16 s | 13.3 s (once) |
| Avg system CPU | 17.0% | 17.1% | 25.7% | 27.0% |
| Helper + FFmpeg peak RAM / companion Chrome | 622 MB / 3.25 GB | 622 MB / 3.25 GB | 651 MB / 3.26 GB | 654 MB / 3.24 GB |

**Misses by stage:**
- **Quiet A:** policy `query_not_in_transcript` 7, chunk-boundary split 4, `cooldown` 4, preflight NO_ACTION 3, Nano NO_ACTION 1.
- **Quiet B:** `query_not_in_transcript` 6, preflight NO_ACTION 4, boundary split 4.
- **Load A:** boundary split 7, `query_not_in_transcript` 7, `cooldown` 4, preflight NO_ACTION 3.
- **Load B:** `query_not_in_transcript` 9, boundary split 4, preflight NO_ACTION 2, ASR missing 1, retrieval offered a decoy 1.

**Verdict on B: not promoted.**
- The recall gain does not persist under load: 67% vs 68%. There, the rapid requests that A loses to the cooldown are lost in B to `query_not_in_transcript` (Gemini Nano's query does not match what was said).
- False-positive behaviour regresses: visible false cards go from 5 to 7 in both conditions, because A's cooldown had been hiding some of them.
- Repeat suppression, latency and resources are fine.

The 8 s global cooldown stays the default. B stays available as `trial.ps1 -Cooldown same-query`.

**The false-positive defect is confirmed** and is independent of the cooldown:
- The merged segment "I think it's in the shared decks folder. Can we find the latest IEA electricity forecast?" was accepted as a file request. The cue came from "find" in the second sentence and the document word from "folder" in the first. It showed the decoy "IEA electricity forecast notes.md" in every run of the false-positive fixture, in A and B.
- "Where is the conference this year? The agenda said Lisbon." once showed the agenda file under load.

## 14. Isolated fix: same-clause rule (2026-11-24, benchmarked separately)

**Change** (`IntentPolicy.SameClauseRule`, `trial.ps1 -SameClause on`, **off by default**). A file request is allowed only if one clause contains all three:
- the request cue
- the document word
- at least half of the query words

Text is split into clauses at `. ? ! ;` and commas. Nothing else changes: cooldown stays global 8 s, and classification, Nano, chunking and retrieval are untouched. Unit tests: 132/132, including 11 new ones:
- the defect reproduces with the rule off
- with it on, the merged and comma-joined variants are refused, as is the "where is … the agenda said …" pair
- six real requests from the fixtures are still allowed

**A/B:** rule off vs on, 3 alternating rounds each, quiet and under video-call load, same six fixtures and decoys.

| | Quiet, off | Quiet, on | Load, off | Load, on |
|---|---|---|---|---|
| Distinct-request recall | 25/39 (64%) | 26/39 (67%) | 26/39 (67%) | 26/39 (67%) |
| Control request in the false-positive fixture | 3/3 | 3/3 | 3/3 | 2/3 (miss: the line never reached the transcript under load, ASR, not the rule) |
| Repeats suppressed | 9/9 | 9/9 | 9/9 | 9/9 |
| False-positive file actions allowed | 4 | 1 | 4 | **0** |
| Visible false cards | 4 (3 IEA decoy, 1 Q3) | 1 (Q3*) | 4 (3 IEA decoy, 1 agenda) | **0** |
| Requests refused by the new rule | n/a | 5, all the merged decks/IEA line | n/a | 4, all the merged decks/IEA line |
| Card latency median / P95 | 12.6 / 14.2 s | 12.7 / 14.2 s | 14.1 / 19.0 s | 13.9 / 17.8 s |
| Nano P95, avg system CPU | 3.19 s, 16.3% | 3.23 s, 15.5% | 8.82 s, 26.4% | 8.53 s, 26.8% |

\* The remaining Q3 card is the reworded repeat "Can you pull up the budget report for Q3?", which Whisper merged with the two lines before it, so it isn't a decoy. It appears with the rule off as well.

**Verdict:**
- The same-clause rule removes the reproduced false positive: visible false cards 4 to 1 (quiet) and 4 to 0 (load).
- It refused no legitimate request in 36 runs.
- Recall, repeat suppression, latency and resources are unchanged.

I recommend turning it on by default in V0.2 (`-SameClause off` stays the rollback), once you approve. It is independent of the cooldown setting; B could be re-evaluated with it later, but its recall gain under load is limited by `query_not_in_transcript`, not by false positives.

**Remaining top causes of missed requests (all configurations):**
1. Policy `query_not_in_transcript`: Gemini Nano returns a query that is not grounded in the line. Most often on short follow-ups such as "And show me the hiring plan", probably because it borrows the previous line given as context.
2. Requests cut by a fixed 15 s chunk boundary.
3. The V0.2 preflight answering NO_ACTION for the noisy-fixture Friday request.

Each needs its own isolated A/B.