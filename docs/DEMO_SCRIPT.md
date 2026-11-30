# Three-minute demo video: script and exact recording sequence

**Message:** *Most AI meeting assistants help you remember what happened. Intelligent Watchdog helps you while it is happening.*

Everything on screen is synthetic: the meeting script ([`demo/demo-meeting.txt`](../demo/demo-meeting.txt)), the documents (`demo-files\`) and, for Google, a test account or the labelled MOCK server. The classification you see is **real Gemini Nano through Firebase AI Logic**. Show only what actually happens. If cloud search or Google is not working at recording time, use the fallback lines in the table; never edit in a result that did not happen.

Rules (official): 3:00 or shorter, **public on YouTube**, English, shows the product working, no third-party logos or music you have no rights to.

## Before recording (10 minutes)

1. Settings: synthetic meeting, popup visible to the recorder.
   ```powershell
   pwsh -File D:\supporter\demo\make-demo-files.ps1
   pwsh -File D:\supporter\trial.ps1 -Enable -Folder D:\supporter\demo-files -Transcriber synthetic -Fixture D:\supporter\demo\demo-meeting.txt -ScreenCapture on -Restart
   ```
   Google: if the live Drive check passed, the "Q4 launch plan" Doc is already picked. Otherwise run `pwsh -NoProfile -File D:\supporter\demo\mock-google.ps1 -Start` and pick the MOCK files once (tray > Choose Google Drive files...), before recording.
2. Press **Ctrl+Alt+M**. In the popup click **Companion**, then **Copy code**. Paste it in the companion and click **Pair and start on-device AI**. Wait until the popup's chip reads **On-device AI** (teal) and **Start Demo** is enabled. Gemini Nano takes 30 s to 3 min to load. **Do not press Start Demo yet.**
3. Tidy the screen. Turn on Focus assist. Close mail, chat and other tabs. Keep no account email in view. Put the companion on the left and the popup bottom right.
4. Recorder: 1080p, 30 fps, microphone for narration only.

## Recording sequence (target 2:50)

Script times: the first request plays 14 s after **Start Demo**, then lines follow at 0:32, 0:50, 1:00 and 1:12 (see `demo-meeting.txt`).

| Video | On screen | Narration |
|---|---|---|
| 0:00 to 0:15 | Popup with **REC**, **On-device AI** chip and the companion's status pills. | "Most AI meeting assistants help you remember what happened. Watchdog helps you while it is happening, and the meeting stays on my PC." |
| 0:15 to 0:25 | Point at the companion: *On-device AI: ready*, *Cloud search: off*. | "Every line of the meeting is understood right here, by Gemini Nano in Chrome, through Firebase AI Logic in on-device mode." |
| 0:25 | Click **Start Demo**. | "Here's a synthetic meeting." |
| 0:39 to 0:58 | "[Them] Could you pull up the Q3 budget report?" A **LOCAL DOCUMENT · on-device AI** card with a CSV badge appears. Click it; the CSV opens. | "Someone asks for the Q3 budget report. On-device AI spots the request, a simple policy confirms it was really asked for, and the right file is one click away. Nothing was uploaded." |
| 0:58 to 1:05 | "Where did we save the client kickoff presentation from Friday?" The card shows the PDF. | "It understands 'the presentation from Friday'." |
| 1:05 | Tick **Allow cloud search** (before the 0:50 script line plays); the chip turns to **Cloud search ON**. | "For public facts I can allow cloud search, for this meeting only." |
| 1:15 to 1:25 | "[Them] Can you look up the latest IEA electricity forecast?" The popup notes that nothing was sent. | "Another participant asks, and nothing is sent on their behalf." |
| 1:25 to 1:50 | "[Me] Can I check the latest IEA electricity forecast?" Success: a **CLOUD SEARCH · Gemini + Google Search** card with sources. Failure: the popup's failure note. | Success: "When I ask myself, just this short query goes to Gemini in the cloud with Google Search grounding, protected by App Check, and comes back with sources." Failure: "When I ask myself, the approved query goes to the cloud path. It isn't configured on this machine, so it fails visibly instead of inventing an answer." |
| 1:50 to 2:15 | "Could you also open the Q4 launch plan?" A **GOOGLE DRIVE** card (or **Google Drive (MOCK test server)**). Click **read**; the read-only viewer opens. | Live: "Files I picked in Google Drive show up too. Watchdog only has the drive.file scope: exactly the files I chose, read-only." MOCK: "...this part uses a local mock of Google's APIs, clearly labelled." |
| 2:15 to 2:35 | Click **Privacy**: configured versus observed. | "The privacy panel shows what's allowed next to what's actually happening, with stop, cloud-off and disconnect in one click." |
| 2:35 to 2:50 | Press **Ctrl+Alt+M**; the transcript opens. End card with the repository URL. | "At the end, the full transcript, saved only on my PC. Watchdog: on-device AI for the meeting, the cloud only when I ask." |

If the video runs long, cut the Friday-presentation line in the edit.

## After recording

1. Watch it once for personal data (emails, avatars, notifications, paths outside `demo-files`).
2. Upload to YouTube as **Public**, with English captions.
3. Reset: `pwsh -File D:\supporter\trial.ps1 -ScreenCapture off -Restart`. If you used the mock, also run `demo\mock-google.ps1 -Stop`.
