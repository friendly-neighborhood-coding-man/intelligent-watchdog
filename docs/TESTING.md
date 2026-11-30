# Testing: reproducible instructions and latest results

The automated tests use **synthetic data and local fakes only**: a fake Google server (`tests/FakeGoogle.cs`), a recording fake network for the Firebase SDK, synthetic transcripts and the generated demo folder. They make no call to Google, Firebase, Claude or Groq, and they need no account. The browser end-to-end test uses the installed Chrome.

## Prerequisites

- Windows 10 or 11, PowerShell 7 (`pwsh`), Node.js 20+, Google Chrome.
- `cd companion; npm ci; npm run build; cd ..` once.
- `pwsh -File demo\make-demo-files.ps1` (some tests and the demo use `demo-files\`).

## Suites

| Command | What it covers | Result at the release candidate |
|---|---|---|
| `pwsh -NoProfile -File tests\build.tests.ps1` | The helper and every C# class compile together; a UI smoke test of the privacy panel and read-only viewer. | PASS |
| `pwsh -NoProfile -File tests\trial-core.tests.ps1` | File index, intent policy (cues, same-clause rule, grounding, dedup, cooldown, cloud consent and cap), rules fallback, transcript export, the loopback bridge (pairing, host and origin checks, web approval). | 137 passed, 0 failed |
| `pwsh -NoProfile -File tests\security.tests.ps1` | Hardening: file-open policy, junctions and symlinks, pairing brute force, send-time consent, Google account binding, read-only API gate, prompt injection through speech. | 74 passed, 0 failed |
| `pwsh -NoProfile -File tests\release-blockers.tests.ps1` | The independent audit's release blockers F1 to F5, plus F6, F9, F10, F13, F14 and F18. | 64 passed, 0 failed |
| `pwsh -NoProfile -File tests\google-drive.tests.ps1` | Desktop OAuth (PKCE, state, loopback), Picker redirect, Drive metadata of picked files, token storage, revocation. | 46 passed, 0 failed |
| `pwsh -NoProfile -File tests\workspace.tests.ps1` | Read-only Docs, Sheets (validated ranges) and Slides on the `drive.file` grant. | 27 passed, 0 failed |
| `pwsh -NoProfile -File tests\demo-mock.tests.ps1` | The MOCK Google demo server end to end over real HTTP. | 6 passed, 0 failed |
| `cd companion; npm test` | Classifier schema and strict parsing, the local preflight, the network guard (including the SDK's reproduced cloud fallback), teleprompter alignment, cloud-search grounding and failure handling. | 31 passed, 0 failed |
| `pwsh -NoProfile -File tests\browser.e2e.ps1` | Real Chrome: companion page with CSP, pairing, the Gemini Nano unavailable path, no network while cloud search is off, teleprompter tracking. | 2 passed, 0 failed (17 checks) |

The results above are from Nov 30, 2026, run on the release candidate on the author's PC (Windows 11, PowerShell 7, Chrome).

## Live cloud-search smoke test

`companion/test/cloud-search-smoke.mjs` checks the cloud path on its own: no helper, no pairing, no Gemini Nano. It runs these checks:
- the local config matches the registered web app;
- App Check is initialized in the right order;
- the debug-token exchange succeeds, with a forced refresh;
- the request carries `X-Firebase-AppCheck`;
- one synthetic grounded query gets an answer.

It never prints a token. Run it as in [OPERATOR_CHECKLIST.md](OPERATOR_CHECKLIST.md) part B. Dry run with an unregistered token on Dec 1: the configuration and order checks passed, and the exchange was refused with 403 as expected. Run with the registered token on Dec 1, 04:01 KST: 7 of 8 checks passed. Config, order, the token exchange (forced refresh) and the `X-Firebase-AppCheck` header all passed. The grounded `generateContent` on `gemini-3.8-flash` was refused with **HTTP 429** (free-tier quota).

## Manual and live tests

These need hardware, a person or an account, so they are not part of the automated run:

| Script | Needs | Purpose |
|---|---|---|
| `tests\live-ondevice.ps1` | Chrome with Gemini Nano | Live on-device classification latency through Firebase AI Logic. |
| `tests\trial-e2e.ps1` | The running helper | Ctrl+Alt+M to transcript with the synthetic transcriber. The synthetic demo waits for **Start Demo**; for unattended runs set `"syntheticAutoStart": true` in `%LOCALAPPDATA%\clcx\trial.json`. |
| `tests\live-local-asr.ps1` | Speakers and microphone, FFmpeg with whisper | Plays synthetic speech aloud for about a minute and checks local transcription and cards. |
| `tests\live-voice.ps1` | A human reader | Teleprompter and meeting with a real voice. |
| `tests\whisper-bench.ps1` | FFmpeg with whisper | Local Whisper speed and accuracy on synthetic speech. |
| `tests\e2e.ps1` | The Claude CLI (cloud) | The classic Ctrl+Alt+C helper. Not part of the entry. |

For live Firebase and Google, follow [OPERATOR_CHECKLIST.md](OPERATOR_CHECKLIST.md).

## Reproducible demo run (no microphone)

```powershell
pwsh -File trial.ps1 -Enable -Folder D:\supporter\demo-files -Transcriber synthetic -Fixture D:\supporter\demo\demo-meeting.txt -Restart
```

Press Ctrl+Alt+M, then pair the companion. Expected, with Gemini Nano ready:
- a file card for `Q3 Budget Report.csv` (0:14) and one for `Client kickoff presentation.pdf` (0:32);
- the other participant's web request held back with `web_needs_your_voice` (0:50);
- your own web request approved (1:00) when Cloud search is ticked;
- a Drive card for "Q4 launch plan" (1:12) when Drive or the MOCK server is on.
