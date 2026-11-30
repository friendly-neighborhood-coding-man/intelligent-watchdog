# Three-minute demo video: script and exact recording sequence

The video must show the real app working, with real on-device inference. Everything in it uses **synthetic** data: the demo meeting script, the demo documents and, for Google, either a test account holding synthetic files or the labelled MOCK server. No real person, meeting, file or account appears.

Rules for the video (from the official rules): at most 3 minutes (only the first 3 minutes are judged), uploaded **publicly on YouTube**, in English or with English subtitles, showing the project working on its platform, with no third-party logos, trademarks or music you have no rights to.

## Choose the Google segment before recording

| If before recording... | Then the Google segment shows... | Say on screen |
|---|---|---|
| The live Google check in [OPERATOR_CHECKLIST.md](OPERATOR_CHECKLIST.md) part C **passed** | Your test account's synthetic "Q4 launch plan" Doc, picked with Google's desktop Picker, opened read-only | "Live Google Drive, `drive.file` scope, picked files only" |
| Live Google is **not** ready | The local MOCK server (`demo\mock-google.ps1 -Start`). Every card and window says **MOCK** | "This part uses a local mock of Google's APIs; live Google sign-in is still being validated." |

The same choice applies to cloud search. If part B (App Check) passed, show the grounded answer. If not, show the honest failure note ("Cloud search failed: App Check is not configured...") and say that the cloud call is ready but not yet configured. **Never** edit, splice or stage a result that did not happen.

## Before you press record (about 10 minutes)

```powershell
# 1. Synthetic documents (PDF decks, CSV reports, notes) in the indexed folder
pwsh -File D:\supporter\demo\make-demo-files.ps1

# 2. Meeting Supporter with the synthetic meeting script, popup visible to the recorder
pwsh -File D:\supporter\trial.ps1 -Enable -Folder D:\supporter\demo-files -ChromeProfile D:\AI\chrome-companion -Transcriber synthetic -Fixture D:\supporter\demo\demo-meeting.txt -ScreenCapture on -Restart

# 3a. Live Google (only if part C of the operator checklist passed)
pwsh -File D:\supporter\trial.ps1 -GoogleDrive on -GoogleConfig default -Restart
# 3b. ...or the MOCK Google server instead
pwsh -NoProfile -File D:\supporter\demo\mock-google.ps1 -Start

pwsh -File D:\supporter\trial.ps1 -Status
```

Then:

1. Close other apps, notifications (Windows Focus assist on) and any window that shows personal data: mail, chat, browser tabs, the desktop.
2. Use a clean Chrome window for the companion (the dedicated profile `D:\AI\chrome-companion`), with no bookmarks bar, no other tabs and no signed-in avatar visible.
3. Google: choose tray > **Choose Google Drive files...** now and pick the "Q4 launch plan" file. This way the sign-in page is **not** recorded. Do not record your Google account's email address.
4. Screen layout at 1920x1080: the companion tab on the left two thirds, an Explorer window of `D:\supporter\demo-files` behind it, and the meeting popup bottom right.
5. Recorder (for example OBS): display capture, 1080p, 30 fps, microphone on for your narration. Leave out system audio, because the synthetic meeting is silent text.
6. Do a full dry run: press **Ctrl+Alt+M**, click **Companion** in the popup, type the pairing code, click **Pair and start on-device model**, wait for *On-device model: ready*, let the script play, then stop with **Ctrl+Alt+M**. Leave the companion tab open: it stays paired and Gemini Nano stays warm (its cold start is 20 to 40 s). If the companion is not paired when a line arrives, that line is handled by the rules fallback and its card says **rules fallback**, which is not what you want on video.

## Recording sequence and narration (target 2:50)

The synthetic meeting starts when you press Ctrl+Alt+M, and its lines arrive at fixed times (0:02 to 1:28 after the start). The timestamps below are video time, assuming you press Ctrl+Alt+M at video 0:25.

| Video time | On screen (what you do) | Narration (English, read at a calm pace) |
|---|---|---|
| 0:00 to 0:12 | Title card or the README header. | "In meetings, someone always asks: can you pull up that report? Then everyone waits while you search. Watchdog does that for you, and it keeps the meeting on your PC." |
| 0:12 to 0:25 | The companion tab, already paired from the dry run: point at the badges *Bridge*, *On-device model: ready* and the latency line. | "The Windows helper transcribes locally with whisper.cpp. This Chrome page runs Firebase AI Logic in ONLY_ON_DEVICE mode, so Gemini Nano classifies every line right here in the browser." |
| 0:25 | Press **Ctrl+Alt+M**. The popup shows REC. | "Let's start a meeting. This one is a synthetic script, but every line goes through the real pipeline." |
| 0:39 to 0:55 | Line "Could you pull up the Q3 budget report?" The companion log shows `[Them] LOCAL_FILE_SEARCH by Gemini Nano on device in ... ms -> allowed`, and a **FILE** card appears in the popup. Click the card's name; the CSV opens. | "Someone asks for the Q3 budget report. Gemini Nano spots the request on device, a deterministic policy checks it was really asked for, and the card finds the file from my folders. Nothing was uploaded." |
| 0:57 to 1:12 | "Where did we save the client kickoff presentation from Friday?" A card shows `Client kickoff presentation.pdf`, found by type and the Friday date. | "It understands 'the presentation from Friday': a deck, modified last Friday." |
| 1:12 | Tick **Cloud search** in the popup. | "Now I allow cloud search for this meeting only." |
| 1:15 to 1:25 | "[Them] Can you look up the latest IEA electricity forecast for us?" The popup says another participant asked and nothing was sent. | "Another participant asks for a web lookup. Watchdog doesn't send anything on their behalf." |
| 1:25 to 1:50 | "[Me] Can I check the latest IEA electricity forecast?" The companion log shows *Cloud web search (Gemini + Google Search)*. **Either** the grounded answer with sources appears in the companion and a WEB card in the popup, **or** the honest failure note appears. | Success: "When I ask myself, only this short query goes to Gemini in the cloud through Firebase AI Logic, with Google Search grounding and App Check. The answer comes back with sources." Failure: "When I ask myself, the approved query goes to the cloud path. App Check isn't configured on this machine yet, so it fails visibly instead of inventing an answer." |
| 1:50 to 2:15 | "Could you also open the Q4 launch plan?" A **Google Drive** card appears (or **Google Drive (MOCK test server)**). Click **read**: a read-only viewer shows the Doc's text. | Live: "Files I picked from Google Drive show up too. Watchdog only has the drive.file scope, so it can see exactly the files I chose and nothing else, read-only." MOCK: "...this part runs against a local mock of Google's APIs, labelled MOCK." |
| 2:15 to 2:35 | Click **Privacy** in the popup: configured versus observed. Point at *On-device AI: only on device*, *Cloud search: allowed this meeting*, *Transcription: local*. | "The privacy panel shows what's allowed next to what's actually happening, with one-click stop, cloud off and disconnect." |
| 2:35 to 2:50 | Press **Ctrl+Alt+M**. The transcript opens. Then a closing card with the repository URL. | "At the end I get the full transcript, saved only on my PC. Watchdog: on-device AI for meetings, and the cloud only when I ask. Thanks for watching." |

If the cloud segment runs long, cut the Friday-presentation line (0:57 to 1:12) in the edit rather than speeding up the narration.

## After recording

1. Watch the whole video once for personal data: email addresses, account avatars, notifications, file paths outside `demo-files`, and Chrome profile names. Blur or re-record if you find any.
2. Check it is 3:00 or shorter, and add English subtitles (YouTube's automatic captions, corrected) if the narration is hard to follow.
3. Upload to YouTube as **Public**, with a title such as "Watchdog: on-device meeting assistant with Firebase AI Logic (#BuildHybridAI)". Paste the link into the Devpost form.
4. Reset the PC:
   ```powershell
   pwsh -NoProfile -File D:\supporter\demo\mock-google.ps1 -Stop      # only if you used the mock
   pwsh -File D:\supporter\trial.ps1 -Transcriber local -Fixture default -ScreenCapture off -Restart
   ```
   Delete the synthetic transcripts in `D:\AI\WatchdogPrivate\Transcripts` if you don't want to keep them.

## Synthetic materials in this repository

| File | What it is |
|---|---|
| [`demo/demo-meeting.txt`](../demo/demo-meeting.txt) | The 11-line synthetic meeting used above (Me and Them lines with timestamps). |
| [`demo/make-demo-files.ps1`](../demo/make-demo-files.ps1) | Creates `demo-files\`: `Finance\Q3 Budget Report.csv`, `Finance\Q2 Budget Report.csv`, `Decks\Client kickoff presentation.pdf`, `Decks\Hiring plan 2027.pdf`, `Notes\Team offsite agenda.md` and others (fictional). `-Decoys` adds two near-miss titles used in false-positive tests. |
| [`demo/google-test-files.md`](../demo/google-test-files.md) | Text to paste into a Google Doc, Sheet and Slides deck in a **test** Google account, for the live Google segment. |
| [`demo/mock-google.ps1`](../demo/mock-google.ps1) | The labelled MOCK Google server (sign-in, Picker, Drive, Docs, Sheets, Slides) with synthetic files. |
| [`tests/fixtures/teleprompter-speech.txt`](../tests/fixtures/teleprompter-speech.txt) | A teleprompter script if you want to show the teleprompter instead of the privacy panel. |
