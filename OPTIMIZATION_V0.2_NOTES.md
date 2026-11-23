# Meeting Supporter V0.2 — conservative inference preflight

Status: **CANDIDATE — NOT YET HARDWARE-VERIFIED ON THE WINDOWS LAPTOP**.

Base: Trial V0.1 at `e730186`; this work lives on a separate optimization branch.
Original Trial results remain in `TRIAL_V0.1_REPORT.md`.

## Change

`companion/src/preflight.js` implements a lightweight overinclusive cue check BEFORE invoking Firebase AI Logic / Gemini Nano. The Windows `IntentPolicy` in `src/TrialCore.cs` will deny an action unless the transcript line matches one of its FileCue/WebCue expressions. The preflight checks the possible cue words from those expressions and skips Nano only when none is present. The bridge receives a truthful `rules_fallback` / `NO_ACTION` response. Unexpected input fails open into Nano. There are **no changes to the privacy, ON_DEVICE verification, search, recording, or cloud controls**.

This avoids repeatedly initializing a Prompt API session for lines which the Windows policy cannot permit to trigger an action. It does **not** reduce Gemini Nano's resident Chrome memory merely by reducing the number of calls.

## Tests performed away from the user laptop

- Node v22 pure-module test of exactly the `preflight.js` logic: **3/3 PASS**.
- Replay of 16 lines from `tests/fixtures/synthetic-meeting.txt`: **5 lines require Nano, 11 skip Nano**. All four explicit file/web request lines (including the repeated request) remain eligible for Nano; `It's on screen now` is deliberately also passed to Nano due to the broad `screen` cue.
- These counts are **algorithmic decisions**, not benchmarked Windows timings. No live Chrome, microphone, Whisper, or complete Windows regression was run from the development environment.

## Required Windows acceptance tests

Run on the target 16GB laptop with current local config intact, preferably after ensuring the previous test outputs are preserved:

```powershell
cd D:\supporter
git fetch origin
git switch optimization/meeting-supporter-v0.2-preflight
cd companion
npm ci
npm test
npm run build
cd ..
pwsh -NoProfile -File tests\build.tests.ps1
pwsh -NoProfile -File tests\trial-core.tests.ps1
pwsh -NoProfile -File tests\browser.e2e.ps1
pwsh -NoProfile -File tests\live-ondevice.ps1
pwsh -NoProfile -File tests\acoustic-meeting.ps1
```

Compare with V0.1 baseline under **matched background app and machine load**:

1. Nano calls per meeting / deterministic preflight skips.
2. The two speech-to-file-card latencies (baseline 18.6 s and 20.7 s).
3. Nano median latency under load (baseline 4.6 s).
4. FFmpeg chunk duration range (baseline 4–13 s under heavy load).
5. Chrome RAM, total free RAM, and concurrent teleprompter `no-speech` failure.

Expected: fewer **total Nano calls** for ordinary conversation. No claim is made about end-to-end response latency or RAM until the Windows tests are repeated.

## Rollback / boundaries

- Do not merge into `main` until local Windows regression and acoustic comparisons pass.
- Do not watch real files: keep `D:\supporter\demo-files` only.
- Cloud search stays **disabled**; no billing or cloud fallbacks.
- The user must personally run `tests/live-voice.ps1` to obtain a **LIVE HUMAN VOICE** baseline; synthetic or loudspeaker tests cannot substitute for this.
- For classic rollback, `pwsh -File trial.ps1 -Disable -Restart`.
