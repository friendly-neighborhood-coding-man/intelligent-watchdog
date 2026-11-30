# Intelligent Watchdog: Meeting Supporter

> Most AI meeting assistants help you remember what happened. Intelligent Watchdog helps you while it is happening.

**A quiet meeting assistant for Windows and Chrome that keeps meeting speech on your PC.** It listens to your meeting, transcribes it locally, and uses **Gemini Nano through Firebase AI Logic, on device**, to notice when someone asks for a document. When that happens it shows a small card with the right file from folders you chose, or from Google Drive files you picked. A cloud model is used only for a public web question that **you** ask out loud, after you switch Cloud search on for that meeting, and then only the short query leaves the PC.

> **Status: experimental hackathon build (#BuildHybridAI 2026).** It is not production software. See [Status and known limitations](#status-and-known-limitations) and [docs/DISCLOSURE.md](docs/DISCLOSURE.md) for what is verified live, what is tested only against mocks, and what came before the hackathon.

## Why

In a call, "Could you pull up the Q3 budget report?" usually means a pause while someone searches folders on a shared screen. Cloud meeting bots could help, but they upload everyone's voice and words. Watchdog does the routine part on the device:

- **Private by default.** Audio is transcribed by local whisper.cpp. Each line is classified by Gemini Nano in Chrome. File names never go to any model, and nothing is uploaded unless you allow it.
- **Silent unless useful.** There are no summaries and no suggested replies. A card appears only for an explicit request that a deterministic policy approves.
- **Hybrid when you ask for it.** A public-information question ("Let me check the latest IEA electricity forecast") can go to a cloud Gemini model with Google Search grounding. This happens only when you have ticked **Cloud search** for this meeting and you asked yourself, and the answer comes back with citations.

## How Firebase AI Logic is used

| Where | What | Inference |
|---|---|---|
| [`companion/src/companion.js`](companion/src/companion.js) | `getAI(app, { backend: new GoogleAIBackend() })`, then `getGenerativeModel(ai, { mode: InferenceMode.ONLY_ON_DEVICE, ... })`, `initializeDeviceModel()` and `generateContent()` for every transcript line. A JSON schema ([`classifier.js`](companion/src/classifier.js), `Schema` from `firebase/ai`) restricts the answer to `NO_ACTION`, `LOCAL_FILE_SEARCH` or `WEB_SEARCH` plus a short query. | **On device:** Gemini Nano through Chrome's Prompt API. |
| [`companion/src/web.js`](companion/src/web.js) | `getGenerativeModel(ai, { mode: InferenceMode.ONLY_IN_CLOUD, inCloudParams: { model, tools: [{ googleSearch: {} }] } })` with **App Check** (`initializeAppCheck`, reCAPTCHA Enterprise provider; debug provider on localhost). | **Cloud:** a Gemini model with Google Search grounding, for one approved short query. |
| [`companion/src/netguard.js`](companion/src/netguard.js) | A `fetch` guard installed before any Firebase object exists. It blocks every cloud Gemini request except the single approved web search. The SDK can otherwise fall back to the cloud in `ONLY_ON_DEVICE` mode when `LanguageModel` is missing; this was reproduced and is covered by a test. | Enforces the split. |

The routing between device and cloud is a **privacy decision, not a latency one**. Meeting speech is only ever classified on device (`ONLY_ON_DEVICE`, never `PREFER_ON_DEVICE`). The cloud model sees only a query that the Windows helper's deterministic policy approved.

## Architecture

```mermaid
flowchart LR
  subgraph PC["Windows PC"]
    A["Meeting audio<br/>(system audio = Them, mic = Me)"] --> W["Local whisper.cpp<br/>(FFmpeg whisper filter)"]
    W --> H["Windows helper (clcx.ps1 + src/*.cs)<br/>transcript, policy, file index, cards"]
    H <-->|"loopback bridge 127.0.0.1:47613<br/>pairing code + bearer token"| C["Chrome companion page<br/>Firebase AI Logic"]
    C --> N["Gemini Nano<br/>ON_DEVICE classifier"]
    H --> F["Folders you chose<br/>(names and dates only)"]
    H --> T["Transcript .txt/.md<br/>(local folder)"]
  end
  C -. "only an approved short query,<br/>only if Cloud search is on" .-> G["Gemini (cloud)<br/>+ Google Search grounding<br/>App Check"]
  H -. "optional, read-only,<br/>drive.file picks only" .-> D["Google Drive / Docs /<br/>Sheets / Slides APIs"]
```

1. The helper records the meeting, transcribes 15-second chunks locally, and writes the transcript line by line.
2. Each line goes over the loopback bridge to the companion tab. Gemini Nano proposes `NO_ACTION`, `LOCAL_FILE_SEARCH` or `WEB_SEARCH`.
3. The helper's `IntentPolicy` decides. It requires a request cue, a document word in the same clause, a query grounded in the spoken words, rate limits and dedup. For a web search it also requires the user's own voice and per-meeting consent.
4. A file request searches the local index (names, folders and dates, never contents) and your picked Google Drive files, then shows a card. Clicking it opens the document. Nothing opens or is shared automatically.
5. An approved web search runs in the companion with `ONLY_IN_CLOUD` and Google Search grounding. The consent is re-checked right before sending (`/api/web-begin`), and the answer is shown with its sources.
6. If Gemini Nano is unavailable, a deterministic rules classifier takes over, and its cards are labelled **rules fallback**.

## Features

- **File cards** for explicit spoken requests ("Could you pull up the Q3 budget report?", "Where did we save the presentation from Friday?").
- **Optional implicit references** (`trial.ps1 -ImplicitFiles on`): a card when a line names an indexed file exactly. Off by default.
- **Cloud search** (off by default, per meeting): one grounded answer with citations, for a question in your own voice.
- **Google Drive (optional, read-only):** cards for Drive files you pick with Google's desktop Picker (`drive.file` scope only). A **read** link opens a Google Doc, Sheet range or Slides deck in a read-only viewer. Nothing is stored or sent to any model, and an API gate blocks writes, downloads and searches.
- **Teleprompter** that follows your voice using Chrome's on-device speech recognition (it refuses cloud recognition).
- **Privacy panel** showing what is configured next to what is actually happening (microphone, transcription, on-device AI, cloud search, Google account, data sent), with Stop, Cloud search off and Disconnect buttons.
- **Full transcript** saved locally at the end of the meeting. It is written line by line, so it survives a crash.

The repository also contains **clcx**, the author's earlier personal helper that this project grew out of (Ctrl+Alt+C text replacement with the Claude or Codex CLI, and a "classic" cloud meeting assist). Classic mode is **not** part of the hackathon entry, is off whenever Meeting Supporter is enabled, and sends audio and text to cloud services by design. See [docs/DISCLOSURE.md](docs/DISCLOSURE.md).

## Requirements

- Windows 10 or 11 (x64), with [PowerShell 7](https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-windows) (`pwsh`).
- Google Chrome (desktop) with the built-in Prompt API and Gemini Nano available. Chrome's [hardware requirements for built-in AI](https://developer.chrome.com/docs/ai/get-started) apply, plus about 20 GB of free disk on the drive that holds the companion's Chrome profile.
- [Node.js](https://nodejs.org/) 20 or later and npm, to build the companion.
- An FFmpeg build with the `whisper` audio filter on `PATH`, and the whisper.cpp model `ggml-base.en.bin` (about 142 MB).
- A Firebase project on the free Spark plan, with a web app and Firebase AI Logic enabled (Gemini Developer API).
- Optional: a Google Cloud OAuth **Desktop** client, for the Google Drive feature.

## Installation

**Quickest path: the portable package.** Unzip `IntelligentWatchdog-<version>.zip`, double-click **Setup.cmd**, put your Firebase web config into the file it opens, then double-click **Launch Watchdog.cmd**. See [INSTALL.md](INSTALL.md). The steps below are the same setup from a Git clone.

The paths below use `D:\supporter` for the repository and `D:\AI\...` for models and the Chrome profile. Any folder works if you pass the same paths to `trial.ps1`.

```powershell
# 1. Get the code
git clone https://github.com/friendly-neighborhood-coding-man/intelligent-watchdog D:\supporter
cd D:\supporter

# 2. Local speech model (check the hash against THIRD_PARTY_NOTICES.md)
New-Item -ItemType Directory -Force D:\AI\models\whisper | Out-Null
Invoke-WebRequest https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin -OutFile D:\AI\models\whisper\ggml-base.en.bin
(Get-FileHash D:\AI\models\whisper\ggml-base.en.bin).Hash   # A03779C86DF3323075F5E796CB2CE5029F00EC8869EEE3FDFB897AFE36C6D002

# 3. Companion (the Chrome page that runs Firebase AI Logic)
cd companion; npm ci; npm run build; cd ..

# 4. Firebase config (gitignored): copy the template and fill in your web app's values
Copy-Item companion\firebase-config.example.json companion\firebase-config.local.json
notepad companion\firebase-config.local.json

# 5. Synthetic demo documents, then enable Meeting Supporter and start the helper
pwsh -File demo\make-demo-files.ps1
pwsh -File trial.ps1 -Enable -Folder D:\supporter\demo-files -ChromeProfile D:\AI\chrome-companion -Transcriber local -Restart
pwsh -File trial.ps1 -Status
```

The helper runs as a tray icon. To start it at sign-in, run `pwsh -File install-autostart.ps1` once (it registers the scheduled task `clcx helper`). To start it by hand, run `pwsh -File clcx.ps1`.

Firebase console steps (AI Logic, App Check, debug token) and the Google Cloud steps for Drive are in [docs/OPERATOR_CHECKLIST.md](docs/OPERATOR_CHECKLIST.md), with links and expected results.

## Configuration

| File | In Git? | Purpose |
|---|---|---|
| `companion/firebase-config.example.json` | yes (template) | Copy to `firebase-config.local.json`: Firebase web app config, plus the optional App Check fields for cloud search. |
| `google-oauth.example.json` | yes (template) | Copy to `google-oauth.local.json`: one Desktop OAuth client id and secret, for the optional Drive feature. |
| `%LOCALAPPDATA%\clcx\trial.json` | no | Written by `trial.ps1`: transcriber, model path, chunk length, indexed folders, port, Chrome profile, transcript folder, feature switches. |
| `%LOCALAPPDATA%\clcx\google-token.bin` | no | Google refresh token, DPAPI-encrypted for your Windows user. |

Useful `trial.ps1` switches: `-Status`, `-Enable`, `-Disable` (back to classic), `-Folder <paths>`, `-Transcriber local|synthetic|groq`, `-Fixture <script>` (for the synthetic transcriber), `-ImplicitFiles on|off`, `-GoogleDrive on|off`, `-TranscriptDir <path>`, `-Restart`.

**Only index folders you choose.** Drive roots, Windows, Program Files and AppData are refused.

## Using it

1. Press **Ctrl+Alt+M**. A small popup shows **REC** with a timer, an **On-device AI** status chip, a **Cloud off/ON** chip and the **Pairing code** with a **Copy code** button. The popup is hidden from screen sharing (`trial.ps1 -ScreenCapture on` makes it visible for recording a demo).
2. Click **Companion**. Chrome opens `http://localhost:47613/` in the companion profile. Paste the code and click **Pair and start on-device AI**. The first time, Chrome downloads Gemini Nano. Leave the tab open.
3. Talk. A request such as "Could you pull up the Q3 budget report?" gets a **FILE** card within about one 15-second chunk. Click the name to open the file, or **folder** to show it in Explorer.
4. Optional: tick **Allow cloud search** for this meeting. Your own clear question for public information then runs one grounded search. If another participant asks, the popup says nothing was sent.
5. Press **Ctrl+Alt+M** or **Stop**. The transcript is saved as `.txt` and `.md` in the transcript folder (default `D:\AI\WatchdogPrivate\Transcripts`).

A reproducible run without a microphone: `pwsh -File trial.ps1 -Transcriber synthetic -Fixture demo\demo-meeting.txt -Restart`. In this mode the meeting is prepared but does not play until you press **Start Demo** in the popup, which is enabled once the companion reports the on-device model ready. The script then goes through the same pipeline, including on-device classification.

## Demo

- [docs/DEMO_SCRIPT.md](docs/DEMO_SCRIPT.md): the 3-minute video script and the exact recording sequence.
- [docs/DEMO.md](docs/DEMO.md): a step-by-step walkthrough of every feature, including the labelled **MOCK** Google test server (`demo/mock-google.ps1`) for showing Drive, Docs, Sheets and Slides without a Google account.

## Testing

All automated tests use synthetic data and local fakes. They make no Google, Firebase, Claude or Groq call. Full instructions and the latest results are in [docs/TESTING.md](docs/TESTING.md).

```powershell
pwsh -NoProfile -File tests\build.tests.ps1            # helper + C# compile together
pwsh -NoProfile -File tests\trial-core.tests.ps1       # index, policy, fallback, transcript, bridge
pwsh -NoProfile -File tests\security.tests.ps1         # hardening regression tests
pwsh -NoProfile -File tests\release-blockers.tests.ps1 # independent-audit release blockers
pwsh -NoProfile -File tests\google-drive.tests.ps1     # OAuth, Picker redirect, Drive metadata (fake Google)
pwsh -NoProfile -File tests\workspace.tests.ps1        # Docs, Sheets, Slides reader (fake Google)
pwsh -NoProfile -File tests\demo-mock.tests.ps1        # MOCK Google demo server end to end
cd companion; npm test; cd ..                          # classifier schema, network guard, aligner, web search
pwsh -NoProfile -File tests\browser.e2e.ps1            # real Chrome: companion page and teleprompter
```

## Privacy and security

- Meeting audio is transcribed on the PC. Groq is used only if you pick it explicitly with `-Transcriber groq`, and there is never a silent cloud fallback.
- Meeting lines are classified only on device. A network guard blocks any cloud Gemini request except the one approved search.
- Cloud search is off by default per meeting. It requires your own voice and sends only a short query (at most 80 characters). Consent is re-checked at send time, and there are at most 5 searches per meeting.
- The local bridge accepts only `localhost` hosts, its own origin, a one-time pairing code with lockout, and a 256-bit bearer token.
- File cards open only plain document and image types. Anything else is shown in its folder.
- Google: `drive.file` scope only, picked files only, read-only API allowlist, DPAPI-encrypted token, and account binding that fails closed. Disconnect reports whether Google confirmed the revocation.
- Transcripts, recordings, tokens and local configs are gitignored, and the full Git history was scanned (see [docs/RELEASE_AUDIT.md](docs/RELEASE_AUDIT.md)).

Security reviews: [docs/SECURITY_AUDIT.md](docs/SECURITY_AUDIT.md), which covers the project's own audit and the status of every finding of the independent audit.

## Status and known limitations

| Area | Status |
|---|---|
| On-device classification with Firebase AI Logic (`ONLY_ON_DEVICE`, Gemini Nano in Chrome) | **Verified live** on the author's PC: Nov 23, 2026 (median about 3.2 s per line, no network requests), and again on Dec 1, 2026, 03:53 KST with the synthetic demo after **Start Demo** (5 to 10 s per line on a loaded PC, model init 36 to 171 s). |
| Own-voice rule for cloud search | **Verified live** Dec 1, 2026: the other participant's web request was held back (`web_needs_your_voice`); the user's own request was approved. |
| Local transcription, file cards, transcript export, teleprompter, rules fallback | Verified on the author's PC with synthetic speech and files. |
| Cloud search (`ONLY_IN_CLOUD` + Google Search grounding + App Check) | Implemented. The first live attempt failed with HTTP 401 because the companion created its AI instance before App Check (fixed in `4a32a4b`). App Check verified live on Dec 1, 04:01 KST with the standalone smoke test: the debug-token exchange succeeded, and the AI Logic request carried `X-Firebase-AppCheck`, with enforcement on. The grounded call to `gemini-3.8-flash` was then refused with **HTTP 429 (free-tier quota exceeded)**, so **a grounded answer has not been seen yet**. Next: retry with a lighter model or after the quota resets (see `docs/OPERATOR_CHECKLIST.md` part B). |
| Google Drive, Docs, Sheets, Slides | Implemented and tested against a fake Google server. The live Google Cloud setup is done (APIs, `drive.file`-only consent screen in Testing, Desktop client), but **a live sign-in and read have not been run yet**. The demo can use the labelled MOCK server instead. |
| Platform | Windows only (WASAPI audio, WinForms popup, DPAPI). The companion needs desktop Chrome with Gemini Nano. |
| Performance | Gemini Nano uses several GB of RAM in Chrome. On a loaded PC a card can take 15 to 30 s after the request. |
| Security | The independent audit's release blockers F1 to F5 are fixed with regression tests. The remaining Low and informational findings and the folder-permission note (F7) are documented as known limitations in [docs/SECURITY_AUDIT.md](docs/SECURITY_AUDIT.md). There is no signed installer. |
| Recording consent | The app does not notify other participants that it records. Check the rules that apply to you before using it in a real meeting. |

## License

[Apache License 2.0](LICENSE). Third-party components and adapted code are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and [NOTICE](NOTICE).
