# Watchdog Meeting Supporter: reproducible synthetic demo

Everything here uses **synthetic data**. Anything mocked is labelled on screen:
- **MOCK** marks the Google test server.
- **SIMULATED** marks the teleprompter's typed speaker.
- **rules fallback** marks the classifier when Gemini Nano isn't paired.

Nothing in this demo is a live Google or Firebase result. The cloud-search step shows the real **failure** path, because Firebase cloud search is not configured yet. No paid call is made.

## 0. One-time preparation (about 3 minutes)

```powershell
pwsh -File D:\supporter\demo\make-demo-files.ps1
pwsh -File D:\supporter\trial.ps1 -Enable -Folder D:\supporter\demo-files -ChromeProfile D:\AI\chrome-companion -Transcriber local -Restart
```

Optional: pair the companion for on-device Gemini Nano. Click **Companion** in the popup, type the code, then click **Pair and start**. Without it, cards say "rules fallback".

## 1. Local meeting transcription and an explicit file request

1. Press **Ctrl+Alt+M**. The popup shows **REC**, and audio stays on this PC (local whisper.cpp).
2. Say, or play from a second device: *"Could you pull up the Q3 budget report?"*
3. Within one transcription chunk (about 15 s) a **FILE** card shows `Q3 Budget Report.csv` from `demo-files`. Click the name to open it.

For a fully repeatable run without a microphone, run `trial.ps1 -Transcriber synthetic -Restart`. It plays `tests\fixtures\synthetic-meeting.txt` as a labelled synthetic transcript.

## 2. Implicit file-name reference

```powershell
pwsh -File D:\supporter\trial.ps1 -ImplicitFiles on -Restart
```

Say: *"Let's review the Q3 Budget Report.csv."* A **FILE · mentioned** card appears, with no request word needed.

## 3. Teleprompter

Click **Teleprompter** in the popup, then:
- **Simulate**: a typed speaker, labelled SIMULATED. It reads with a pause, an off-script remark and a skipped paragraph.
- **Listen**: your own voice, through Chrome's on-device speech recognition. This needs the on-device English model, which the page offers to install.

## 4. Google Workspace cards and read-only retrieval (MOCK)

```powershell
pwsh -NoProfile -File D:\supporter\demo\mock-google.ps1 -Start
```

This starts a local **MOCK Google** test server and points the helper at it. Its token and file list are kept apart from any real account.

1. Choose tray > **Choose Google Drive files...**. The browser goes straight back (the mock replaces Google's consent and Picker page), and a notification says 3 files were added.
2. Type `MOCK Q4 launch plan` in the popup's find box and press Enter. The card is labelled **Google Drive (MOCK test server)**.
3. Click **read**. A read-only window titled "MOCK Google Docs (synthetic data from the local test server, not Google)" shows the text. Nothing is saved or sent to AI.
4. For `MOCK Q4 budget`, click **read**, type `Summary!A1:C3`, then click **Read range**. Only that range is fetched.
5. `MOCK customer kickoff` shows its slide text.

Mock cards don't open their link, because no real Google file exists.

When finished:

```powershell
pwsh -NoProfile -File D:\supporter\demo\mock-google.ps1 -Stop
```

## 5. Cloud search: approval and failure handling (real code path, no paid call)

1. Without consent, with **Cloud search** unticked, say *"Can we find the latest IEA electricity forecast?"* The popup notes "Web lookup possible; turn on Cloud search to allow it." Nothing leaves the PC.
2. With consent, tick **Cloud search** and ask again **in your own voice** (the "Me" microphone channel). The helper approves the short query and re-checks consent at send time. If another participant ("Them") asks, the popup says nothing was sent: only the user's own question can start a cloud search.
   - Firebase App Check isn't configured yet, so the popup shows **"Cloud search failed: App Check is not configured…"**. This is the real failure handling.
   - No answer or citation is invented, and the network guard lets at most the one approved request through.

## 6. Privacy and status panel

Click **Privacy** in the popup, or choose it from the tray. It shows each item twice:
- **Configured**: what is allowed.
- **Observed now**: what is actually happening, with ● marking current activity.

Items covered: microphone, system audio, transcription, on-device AI, cloud search, the Google account, picked files, and data to Google.

It also has **Stop recording**, **Cloud search off** and **Disconnect Google** buttons.

## 7. Reset after the demo

```powershell
pwsh -File D:\supporter\trial.ps1 -ImplicitFiles off -Transcriber local -Restart
```

Delete the synthetic transcripts in `D:\AI\WatchdogPrivate\Transcripts` if you don't want to keep them.

## What was verified, and how

| Feature | Status |
|---|---|
| Local transcription, file cards, implicit references, teleprompter (simulated and acoustic), cloud-search failure path, privacy panel | Implemented; run on this PC with synthetic input. The privacy panel and the read viewer have a UI smoke test, but I have not looked at them on screen. |
| Google Drive and Workspace | Implemented against **mocked** Google only: `tests\google-drive`, `workspace`, `security` and `demo-mock` tests. **Not verified with live Google.** |
| Cloud search success | **Not verified.** It needs the Firebase setup in `docs\OPERATOR_CHECKLIST.md`. |
