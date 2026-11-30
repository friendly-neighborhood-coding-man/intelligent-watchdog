# Devpost submission draft: #BuildHybridAI 2026

Copy each section into the matching Devpost field. Lines marked **[OWNER]** need your input or a result from the operator checklist before you submit. Every claim below is either verified or marked as not yet verified. Keep it that way when you edit.

## Project name

Watchdog: the meeting assistant that stays on your PC

## Elevator pitch (at most 200 characters)

Most meeting AI helps you remember what happened. Watchdog helps while it happens: Gemini Nano on device finds the file someone asks for; the cloud answers only when you ask.

## Platform

Web (Chrome). The Firebase AI Logic part is a Chrome web app (the companion page). It is served on `localhost` by a Windows helper that captures and transcribes the meeting audio.

## Built with

firebase-ai-logic, gemini-nano, chrome-prompt-api, firebase-app-check, recaptcha-enterprise, gemini-api, google-search-grounding, google-drive-api, google-docs-api, google-sheets-api, google-slides-api, google-picker, whisper.cpp, ffmpeg, javascript, c#, powershell, windows

## About the project

### Inspiration

In every call someone asks "can you pull up that report?" and the meeting waits while the presenter digs through folders on a shared screen. AI meeting bots could help, but they upload everyone's voice, including people who never agreed to it. We wanted the useful part, getting the right file on time, without shipping a meeting to the cloud.

### What it does

Watchdog runs next to any meeting app on Windows:

- It transcribes the meeting **locally** (whisper.cpp) and sends each line to a Chrome page that runs **Gemini Nano through Firebase AI Logic in `ONLY_ON_DEVICE` mode**. The model labels the line `NO_ACTION`, `LOCAL_FILE_SEARCH` or `WEB_SEARCH`, with a short query.
- A **deterministic policy** decides whether to act. It needs an explicit request cue, a document word in the same clause and a query grounded in the spoken words, with dedup and rate limits. It then shows a small **file card** from folders you chose, or from **Google Drive files you picked** (`drive.file` scope, read-only; Docs, Sheets and Slides open in a read-only viewer).
- For a public question that **you** ask, after you tick **Cloud search** for that meeting, it makes one **cloud** call through Firebase AI Logic (`ONLY_IN_CLOUD`, Google Search grounding, App Check) and shows a cited answer. Only the short query leaves the PC. If another participant asks for a search, nothing is sent.
- A **privacy panel** shows what is configured next to what is actually happening. A teleprompter follows your voice with Chrome's on-device speech recognition. You get the full transcript locally at the end, and nothing else: no summaries, no suggested replies.

### How we built it

- **Companion (Chrome, JavaScript):** Firebase JS SDK 13.4.0. `getAI` with `GoogleAIBackend`; `getGenerativeModel` in `ONLY_ON_DEVICE` mode with a JSON `Schema` for the classifier, `initializeDeviceModel`, and a check that every response's `inferenceSource` is `ON_DEVICE`. A second model in `ONLY_IN_CLOUD` mode with the `googleSearch` tool runs the approved web search under App Check (reCAPTCHA Enterprise, debug provider on localhost).
- **Hybrid routing as a privacy rule:** we never use `PREFER_ON_DEVICE` for meeting speech. A `fetch` guard (`netguard.js`) blocks every cloud Gemini request except the one approved search. We found and reproduced that the SDK falls back to the cloud in `ONLY_ON_DEVICE` mode when the `LanguageModel` global is missing, and we test that the guard stops it.
- **Windows helper (PowerShell + C#):** WASAPI capture of system audio and microphone, local whisper.cpp through FFmpeg, a file index (names, folders, dates; never contents), the intent policy, a loopback bridge with pairing and a bearer token, desktop OAuth with PKCE and Google's desktop Picker, a read-only Google API gate, and a DPAPI-encrypted token.
- **Tests:** more than 380 automated checks against synthetic data, a fake Google server and a recording fake network, plus browser end-to-end tests in real Chrome.

### Challenges we ran into

- **Silent cloud fallback:** in `ONLY_ON_DEVICE` mode the SDK can still call the cloud if Chrome's `LanguageModel` is missing when the model is created. We added a pre-check, an `inferenceSource` check and a network guard.
- **Gemini Nano on a real PC:** it needs about 20 GB of free disk and several GB of RAM. Cold start took 20 to 40 s. We moved the companion to its own Chrome profile on a data drive, warm the model up, and fall back to labelled deterministic rules when it is unavailable.
- **False cards:** transcription merges sentences ("It's in the shared decks folder. Can we find the latest IEA forecast?"). A same-clause rule, measured in A/B runs, removed the false cards we reproduced.
- **Security:** an independent audit found issues where components meet. We fixed the release blockers with regression tests and documented the rest.

### Accomplishments that we're proud of

- Meeting speech is classified **only on device**, and we can show it: there are no network requests during classification, and every result is checked to be `ON_DEVICE`.
- The cloud is used only for a question the user asks out loud, after per-meeting consent. The consent is re-checked at the moment of sending, and the answer is grounded and cited.
- Google access is the narrowest possible: `drive.file`, picked files only, read-only, with every request checked against an allowlist before it leaves.

### What we learned

On-device AI changes what is acceptable to build. A model that hears every word of a meeting is fine if nothing leaves the device and a simple, testable policy decides what happens. Hybrid inference works best when the user's consent, not latency, decides when to go to the cloud.

### What's next

Live validation of the Google and cloud-search paths at scale, a signed installer, calendar context (read-only) for meeting titles, and support for more meeting languages.

## What was built during the submission period (required for existing work)

**[OWNER: confirm the first sentence]** The repository started from the author's personal Windows text helper (clcx: Ctrl+Alt+C sends selected text to the Claude or Codex CLI). Everything for this entry was built from Nov 23 to Nov 30, 2026, inside the submission period: the Meeting Supporter mode, the Chrome companion with Firebase AI Logic (on-device classification and the cloud search), the policy, local transcription and file index, the teleprompter, Google Drive/Docs/Sheets/Slides read-only access, the network guard and security hardening, the privacy panel, the demo tools and the tests. The classic cloud meeting assist in the same script is not part of the entry. Details and commit ids: `docs/DISCLOSURE.md` in the repository.

## Testing instructions (for judges)

**Requirements:** Windows 10 or 11, desktop Chrome with Gemini Nano available (about 20 GB of free disk), Node.js 20+, PowerShell 7, an FFmpeg build with the `whisper` filter, and a free Firebase project with a web app and AI Logic (Gemini Developer API). No account or credentials from us are needed, and none are included.

1. Download the release ZIP (or clone), double-click **Setup.cmd** and put your Firebase web config into the file it opens (see `INSTALL.md`). Setup checks the requirements, creates the synthetic documents and selects the synthetic demo meeting. No microphone is needed.
2. Double-click **Launch Watchdog.cmd**.
3. Press **Ctrl+Alt+M**, click **Companion**, click **Copy code** in the popup, paste the code and click **Pair and start on-device AI**. Wait until the popup shows **On-device AI**, then press **Start Demo**.
4. Expected: file cards for the Q3 budget report and the Friday presentation. The companion log shows `by Gemini Nano on device` for each classified line. The other participant's web request is held back with `web_needs_your_voice`.
5. Optional: tick **Cloud search** before the "[Me] Can I check the latest IEA electricity forecast?" line. Without App Check configured you see an explicit failure note. With App Check (README > operator checklist B), you get a grounded answer with sources.
6. Optional, Google without an account: `pwsh -NoProfile -File demo\mock-google.ps1 -Start`, then tray > **Choose Google Drive files...**, then type `MOCK Q4 launch plan` in the popup and click **read**. Everything is labelled MOCK.
7. Automated tests (no accounts, no network): see `docs/TESTING.md`.

**Live validation status [OWNER: update from the operator checklist results]:**
- On-device classification through Firebase AI Logic: **verified live** on the author's PC (Nov 23, and Dec 1 at 03:53 KST with the Start Demo flow).
- The rule that only the user's own voice can start a cloud search: **verified live** (Dec 1).
- Cloud search with App Check (enforced): the HTTP 401 was fixed by initializing App Check before the cloud AI instance. The App Check token exchange and the authenticated request were **verified live**. After billing was enabled, a grounded answer **passed live on Dec 1, 06:26 KST** (`gemini-3.8-flash`, HTTP 200, 1 Google Search source; standalone smoke test with the same SDK, config and App Check path as the companion).
- Google Drive, Docs, Sheets, Slides: implemented, Google Cloud configured, tested against a fake Google server; live sign-in **pending** / **passed on <date>**.

## Links

- Repository: **[OWNER]** `https://github.com/friendly-neighborhood-coding-man/intelligent-watchdog` (public, Apache-2.0) after approval
- Video: **[OWNER]** YouTube link (public, 3:00 or shorter)
