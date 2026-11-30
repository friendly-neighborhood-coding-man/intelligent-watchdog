# Disclosure: pre-existing work, hackathon work, mocks and unverified features

The contest's submission period ran from **Nov 11, 2026, 1:30 PM PT (Nov 12, 06:30 KST)** to **Nov 30, 2026, 2:00 PM PT (Dec 1, 07:00 KST)**. The rules ask entrants to disclose pre-existing code and to summarise what was built during the period. All dates below are KST, taken from the Git history (`git log --all --date=iso`).

## Pre-existing work

| What | Where | Notes |
|---|---|---|
| **clcx**, the author's personal Windows tray helper: Ctrl+Alt+C replaces selected text with an answer from the Claude or Codex CLI. | `clcx.ps1` (text helper part) | Written before the Meeting Supporter work. Its first commit in this repository is `dbd2f4a` (Nov 23). **Owner to confirm:** whether any of it was written before Nov 12; if so, it is pre-existing work. It is not part of the hackathon entry and uses no Firebase. |
| **Classic meeting assist** (Ctrl+Alt+M in classic mode): Groq Whisper transcription in the cloud, plus the Claude CLI for summaries and suggested replies. | `clcx.ps1` (`MeetingAssist`, classic path) | Added in `dbd2f4a` (Nov 23), inside the submission period, but before the Firebase work. It is **not** part of the entry: it is turned off whenever Meeting Supporter is enabled, and it is cloud by design. Its release-blocking security finding (F1) was fixed in `70bb3de`. |
| Teleprompter alignment from **promptme-ai** (Apache-2.0, Lars Baunwall). | `companion/src/align.js`, ideas in `companion/src/teleprompter.js` | Adapted open-source code: Double Metaphone keys, banded word-level Levenshtein, candidate-window index, locality-weighted scoring, lerp scrolling. The changes are described in the file headers. See `THIRD_PARTY_NOTICES.md` and `NOTICE`. |
| Third-party libraries and models | Firebase JS SDK, double-metaphone, esbuild, playwright-core, whisper.cpp (in FFmpeg), the `ggml-base.en.bin` model, Gemini Nano | Used as dependencies, not modified. See `THIRD_PARTY_NOTICES.md`. |

**Development tools:** the code was written with AI coding assistants (Claude Code) under the author's direction, which the rules allow. The author made the product decisions, reviewed the reports and ran the live checks.

## Built during the submission period

| Dates (KST) | Commits | What was built |
|---|---|---|
| Nov 23 | `4af20ba`, `e66e7ae`, `dc05b05`, `62f8236`, `6a3fa92` | **Meeting Supporter Trial V0.1**: local whisper.cpp transcription, local file index, deterministic intent policy, transcript export, the loopback bridge, and the Chrome **companion with Firebase AI Logic on-device classification** (`ONLY_ON_DEVICE`, JSON schema). Also the teleprompter, rules fallback, browser end-to-end tests, and the first live on-device run. |
| Nov 23 | `7c11ffc`, `30b1caa`, `e730186` | App Check debug-provider setup for localhost; real-world validation round 1 (speech model install, acoustic runs). |
| Nov 23 to 24 | `66f0519` to `d3f9d71` | V0.2: a conservative local preflight before Gemini Nano, a benchmark harness, startup diagnostics, and A/B experiments on chunking and cooldown (not promoted). |
| Nov 24 to 25 | `aa21fac`, `fd488ff`, `d1433a5`, `ddb853e`, `254e1d0` | Same-clause rule for file requests; implicit file references (off by default); teleprompter correctness; **cloud search with Firebase AI Logic `ONLY_IN_CLOUD` + Google Search grounding**, with approval and failure handling. |
| Nov 25 | `534a25f`, `d8b58d6`, `4e510e5`, `a1bdc50` | Google Workspace design; read-only Google Drive for picked files (`drive.file`, desktop OAuth with PKCE, then Google's desktop Picker with a single Desktop client). |
| Nov 29 | `e8df118` | Security hardening: file-open policy, the **network guard** that blocks the SDK's silent cloud fallback, send-time consent, Google account binding, read-only API gate, pairing lockout, and 79 tests. |
| Nov 29 | `8a286b7`, `530d19c`, `93eaaa9`, `0bc2e23` | Read-only Google Docs, Sheets and Slides; the read viewer; the privacy and status panel; the labelled MOCK Google demo server. |
| Nov 30 | `70bb3de`, `9ad52e3` | Fixes for the independent audit's release blockers with 64 regression tests; demo materials; on-device labels in the companion log; the `-Fixture` and `-ScreenCapture` demo switches; license, README, documentation. |
| Dec 1 | `f0cc193` to `444edc3` | Live console setup; default grounded model; pairing-code line and manual **Start Demo**; the App Check initialization-order fix and a standalone cloud smoke test; the Graphite & Teal visual pass; the portable package (Setup.cmd, Launch Watchdog.cmd, INSTALL.md, release script). |

## Mocked or simulated features (always labelled in the app)

| Mock | Where it is used | How it is labelled |
|---|---|---|
| **MOCK Google server** (`demo/mock-google.ps1`, `tests/FakeGoogle.cs`): sign-in, Picker redirect, Drive, Docs, Sheets and Slides with synthetic files. | The demo fallback when live Google is not set up, and all Google tests. | Cards say "Google Drive (MOCK test server)". Viewer titles start with "MOCK". Mock cards never open a link. |
| **Synthetic transcriber** (`-Transcriber synthetic`): plays a timestamped script instead of recognising audio. | The reproducible demo and tests. | The transcript header and `trial.ps1 -Status` say synthetic. Classification, policy, cards and cloud search are real. |
| **Simulated teleprompter speaker** | The teleprompter demo. | Labelled SIMULATED on the page. |
| **Rules fallback classifier** | When Gemini Nano is unavailable. | Cards say "rules fallback". It is deterministic, not AI. |
| Fake network and SDK stand-ins in `companion/test/` | Unit tests only. | Not in the app. |

## Not yet verified live

| Item | Why | Where it is checked |
|---|---|---|
| Cloud search success (grounded answer) | App Check verified live on Dec 1, 04:01 KST with the standalone smoke test: the debug-token exchange succeeded, and the AI Logic request carried `X-Firebase-AppCheck`, with enforcement on. The grounded call to `gemini-3.8-flash` was then refused with **HTTP 429 (free-tier quota exceeded)**, so **a grounded answer has not been seen yet**. | Operator checklist B |
| The default cloud model name `gemini-3.8-flash` | Listed by Firebase for Google Search grounding (checked Dec 1, 2026); not yet run live. | Operator checklist B3 |
| Google Drive, Docs, Sheets, Slides with a real account | Tested only against the fake Google server. | Operator checklist C |
| Google's desktop Picker returning `state` with `picked_file_ids`, and `about.get` returning `permissionId` under `drive.file` | Documented by Google but not run. Failure is safe: the sign-in is refused. | Operator checklist C5 |
| Classic mode: the Claude CLI honouring `--permission-mode dontAsk` with path-scoped `Read` | Checked by argument tests only. No CLI call was made, because classic mode is cloud and not part of the entry. | `tests/release-blockers.tests.ps1` F1 |
| Behaviour on other PCs, Chrome versions and GPUs | Only the author's PC was used. Gemini Nano availability depends on Chrome and hardware. | Testing instructions |
| File symbolic link exclusion on Windows | Needs Developer Mode to create a file symlink. Covered by a code check. | `tests/security.tests.ps1` S2 |

## Verified live on the author's PC

- Gemini Nano classification through Firebase AI Logic in `ONLY_ON_DEVICE` mode (Nov 23): median about 3.2 s per line warm, cold start about 23 s, no network requests during classification.
- Again on Dec 1, 03:53 KST, with the synthetic demo started by **Start Demo** after the model was ready: every line was classified on device (5 to 10 s per line on a loaded PC). The other participant's web request was held back (`web_needs_your_voice`), and the user's own request was approved.
- Local whisper.cpp transcription of played speech, file cards, transcript export, and the teleprompter with Chrome's on-device speech recognition.
- All automated suites (see [TESTING.md](TESTING.md)).
