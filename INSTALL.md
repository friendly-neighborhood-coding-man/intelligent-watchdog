# Install and run Intelligent Watchdog (portable package)

**Extract, then Setup, then Launch, then Connect, then Use.** This takes about 10 minutes, plus Chrome's one-time Gemini Nano download.

## 1. Extract

Unzip `IntelligentWatchdog-<version>.zip` anywhere you can write to, for example `C:\Tools\IntelligentWatchdog`. Nothing is installed system-wide.

## 2. Setup

Double-click **`Setup.cmd`**. It checks for these, and says exactly what is missing:

- Windows 10 or 11
- PowerShell 7 (`winget install Microsoft.PowerShell`)
- Google Chrome
- about 22 GB of free disk space for Gemini Nano

It also does the following:

- creates the synthetic demo documents in `demo-files\`;
- turns on Meeting Supporter with the synthetic demo meeting;
- opens `companion\firebase-config.local.json` in Notepad for your Firebase config (next section).

Setup also asks before it downloads anything. To check without changing anything, run `pwsh -File setup.ps1 -CheckOnly`. If drive C: has less than 22 GB free, put the Chrome profile and transcripts on another drive with `Setup.cmd -DataDir D:\Watchdog`.

### Firebase (needed for the real on-device AI)

The AI runs through **your own** free Firebase project. No credentials are shipped in this package.

1. In the [Firebase console](https://console.firebase.google.com/), create a project on the free Spark plan and add a **web app**.
2. Under **AI Logic**, click **Get started** and choose **Gemini Developer API**.
3. Copy the web app's config (`apiKey`, `authDomain`, `projectId`, `appId`, `messagingSenderId`) into `companion\firebase-config.local.json` and save. The file stays on your PC.

Without this step, the app still runs, but cards come from a deterministic rules classifier and say **rules fallback**.

Cloud search is optional and off by default. It needs App Check: a reCAPTCHA Enterprise key and, on localhost, a registered debug token. Those steps are in `docs\OPERATOR_CHECKLIST.md`, part B.

## 3. Launch

Double-click **`Launch Watchdog.cmd`**. A tray icon appears; the first start compiles the helper, which takes up to a minute.

## 4. Connect

1. Press **Ctrl+Alt+M**. The Watchdog popup opens with a **Pairing code** and a **Copy code** button.
2. Click **Companion**. Chrome opens the companion page in its own profile.
3. Paste the code, then click **Pair and start on-device AI**. The first time, Chrome downloads Gemini Nano, which can take a while. Wait until **On-device AI: ready**.

## 5. Use

- **Synthetic demo (default after setup):** press **Start Demo** in the popup. A scripted meeting plays. Requests for the Q3 budget report and the Friday presentation show file cards from `demo-files\`.
- **Real meetings:** first install FFmpeg with the whisper filter (`winget install Gyan.FFmpeg`) and the whisper model (Setup offers to download it). Then run:
  ```powershell
  pwsh -File trial.ps1 -Transcriber local -Folder "<folders you choose>"
  ```
  Then relaunch.
- **Stop:** press **Ctrl+Alt+M** again. The transcript is saved to `%LOCALAPPDATA%\IntelligentWatchdog\Transcripts`.
- **Back to the original helper:** run `pwsh -File trial.ps1 -Disable`.

## Where things are kept

| What | Where |
|---|---|
| Settings | `%LOCALAPPDATA%\clcx\trial.json` |
| Helper log | `%LOCALAPPDATA%\clcx\clcx.log` |
| Companion Chrome profile (Gemini Nano) | `%LOCALAPPDATA%\IntelligentWatchdog\chrome-profile` |
| Transcripts | `%LOCALAPPDATA%\IntelligentWatchdog\Transcripts` |
| Google Drive token (if you connect Drive) | `%LOCALAPPDATA%\clcx\google-token.bin`, encrypted for your Windows user |

## Troubleshooting

| Symptom | What to do |
|---|---|
| No tray icon after Launch | Open `%LOCALAPPDATA%\clcx\clcx.log`. The first start compiles the helper; wait a minute and launch again. |
| Companion says "Prompt API missing" or "unavailable" | Update Chrome, then open `chrome://on-device-internals` in the companion window and check the model status. Gemini Nano needs about 22 GB free and a supported GPU or enough RAM. |
| Cards say "rules fallback" | The companion is not paired or Gemini Nano is not ready. Pair it, wait for **On-device AI: ready**, then start the demo. |
| "Cloud search failed: App Check..." | Cloud search needs the App Check setup (operator checklist part B). On-device features are unaffected. |
| Start Demo stays disabled | It waits for the on-device model. Check the companion page's **On-device AI** status. |
| The popup isn't visible in a screen recording | It is hidden from screen sharing by default. Run `pwsh -File trial.ps1 -ScreenCapture on`, then relaunch. |

Licensed under Apache-2.0 (`LICENSE`, `NOTICE`). Third-party components are listed in `THIRD_PARTY_NOTICES.md`.
