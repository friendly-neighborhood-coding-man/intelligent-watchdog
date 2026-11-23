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
