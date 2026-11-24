# Intelligent Watchdog

Two things live in this repository:

1. **clcx**, the original helper (`clcx.ps1`). Select text that starts with `cl` (Claude) or `cx` (Codex), press **Ctrl+Alt+C**, and the selection is replaced with the answer. **Ctrl+Alt+M** starts the original meeting assist. This is the default, and it is unchanged.
2. **Meeting Supporter Trial V0.1**, an opt-in mode of the same helper. It listens, transcribes locally, notices when someone asks for a document (or, if you allow it, public information), shows a small result card, and otherwise stays silent. No summaries, no suggested replies, no screenshots. See [TRIAL_V0.1_REPORT.md](TRIAL_V0.1_REPORT.md) for what is verified and what is not.

| | clcx meeting assist (classic, default) | Meeting Supporter Trial V0.1 |
|---|---|---|
| Turned on by | nothing (default) | `pwsh -File trial.ps1 -Enable` |
| Transcription | Groq Whisper (cloud) | local whisper.cpp in FFmpeg (`ggml-base.en.bin`); Groq only if you pick it explicitly; never a silent cloud fallback |
| AI | Claude CLI: summary, suggested reply, Q&A, notes | Gemini Nano on device (Firebase AI Logic, `ONLY_ON_DEVICE`) classifies short lines into `NO_ACTION` / `LOCAL_FILE_SEARCH` / `WEB_SEARCH`; a deterministic policy decides |
| Screenshots | every 60 s, read by Claude | none |
| Popup | NOW / SAY / SO FAR + ask box | recording indicator, status, file and web cards, find box, Teleprompter, Cloud search tick box, Stop |
| Output at stop | notes (summary, decisions, actions) + transcript | full transcript only, `.txt` and `.md`, in `Documents\Meeting notes` |
| Web | Claude web search | off; per-meeting opt-in, Gemini + Google Search grounding, query only, cited |

## clcx (original helper)

- **Ctrl+Alt+C**: replace the selection with Claude's (`cl ...`) or Codex's (`cx ...`) answer. The clipboard is restored afterwards.
- **Ctrl+Alt+M** (classic mode): records system audio (Them) and your mic (Me), transcribes every 30 s with Groq (`GROQ_API_KEY`), screenshots now and then, and keeps a small always-on-top popup with NOW / SAY / SO FAR, refreshed by Claude. At stop, notes plus the transcript go to `Documents\Meeting notes`. The popup is hidden from screen sharing and never steals focus.
- Settings are at the top of `clcx.ps1`. `$WhisperModel` points at `D:\AI\models\whisper\ggml-base.en.bin` for `$Transcriber = 'local'`.

## Meeting Supporter Trial V0.1

### Setup (once)

```powershell
# 1. Local Whisper model (about 142 MB). Check the SHA-256 against THIRD_PARTY_NOTICES.md.
New-Item -ItemType Directory -Force D:\AI\models\whisper
Invoke-WebRequest https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin -OutFile D:\AI\models\whisper\ggml-base.en.bin
(Get-FileHash D:\AI\models\whisper\ggml-base.en.bin).Hash   # A03779C86DF3323075F5E796CB2CE5029F00EC8869EEE3FDFB897AFE36C6D002

# 2. Companion (Chrome page served by the helper on localhost)
cd D:\supporter\companion; npm ci; npm run build

# 3. Firebase: put your web app's config in companion\firebase-config.local.json (gitignored).
#    Optional, cloud search only (off by default): add "recaptchaEnterpriseSiteKey": "..." and "appCheckDebug": true.
#    On localhost App Check uses the DEBUG PROVIDER. Do not add localhost to the reCAPTCHA allowed domains
#    (Firebase warns against it). The first cloud search prints a debug token in the companion tab console;
#    register it under App Check > Apps > Manage debug tokens and keep it private (never in Git, chat or logs).

# 4. Synthetic demo documents, then turn the trial on and restart the helper
pwsh -File D:\supporter\demo\make-demo-files.ps1
pwsh -File D:\supporter\trial.ps1 -Enable -Folder D:\supporter\demo-files -ChromeProfile D:\AI\chrome-companion -Restart
pwsh -File D:\supporter\trial.ps1 -Status
```

`trial.ps1` keeps its settings in `%LOCALAPPDATA%\clcx\trial.json` (never in Git): transcriber (`local`, `synthetic`, `groq`), model path, chunk length (15 s), folders to index, port (47613), Chrome profile.

Gemini Nano needs about 20 GB free on the drive that holds the Chrome profile, which is why the companion gets its own profile on D:.

**Only index folders you choose.** Drive roots, Windows, Program Files and AppData are refused. The index stores names, paths, sizes and dates, never contents, in `%LOCALAPPDATA%\clcx\trial\file-index.json`.

### Using it

1. Press **Ctrl+Alt+M**. The trial popup appears in the bottom-right corner with a red **REC** timer and a pairing code.
2. Click **Companion** (or tray menu > Open Meeting Supporter companion). Chrome opens `http://localhost:47613/` in the companion profile. Type the 6-digit code and click **Pair and start on-device model**. That click is the user gesture Chrome needs; the first time it downloads Gemini Nano. Leave the tab open in the background.
3. Talk. When someone says "Could you pull up the Q3 budget report?", a **FILE** card shows the best match within about one transcription chunk (15 s). Click the name to open it, or **folder** to show it in Explorer. Nothing opens or gets shared by itself.
4. Optional: tick **Cloud search** for this meeting. Only then can a clear request for public information ("Can we find the latest IEA electricity forecast?") run one grounded Gemini search with just the short query. The full answer, sources and Google Search suggestions are in the companion tab; a **WEB** card in the popup shows the first source.
5. **Teleprompter** opens a script page that follows your speech on device (Chrome's on-device speech recognition; it refuses to use cloud recognition). Click a word or use the arrow keys to jump.
6. Press **Ctrl+Alt+M** or **Stop**. The complete transcript is saved as `Meeting <date> transcript.txt` and `.md` in `Documents\Meeting notes` and opened. It is written line by line during the meeting, so it survives crashes and failing services.

A spoken file request only gets a card when the request word ("pull up", "find", "open"), the document word ("report", "deck", "folder") and most of the query words are in the **same clause**. This stops two sentences merged by transcription, such as "It's in the shared decks folder. Can we find the latest IEA forecast?", from turning into a file card. The rule covers only explicit spoken file requests: it does not apply to manual lookups or web search. To turn it off: `pwsh -File D:\supporter\trial.ps1 -SameClause off -Restart` (`-SameClause on` turns it back on, which is the default).

**Implicit file references (off by default).** Turn this on with `pwsh -File D:\supporter\trial.ps1 -ImplicitFiles on -Restart`, and off again with `-ImplicitFiles off -Restart`. When it is on, a line that names an indexed file exactly, such as "Let's review the Q3 Budget Report.csv", gets a **FILE · mentioned** card without anyone asking for it.
- **What counts as a match:** the whole title from the file name, as consecutive words in one sentence. Case, spacing and punctuation don't matter, and a spoken extension ("dot csv") counts.
- **Short, generic titles** such as "Meeting notes" only count with their extension said aloud.
- **Several files with the same title:** the card lists them and you pick one. Nothing is opened for you.
- **No card is offered when:**
  - the same unchanged file is named again
  - the sentence says the file is deleted, missing or not relevant
  - a different extension is named
  - the line is an explicit request, which the request pathway handles instead
- **Limits:** it only sees files in the indexed folders and never reads, opens, shares or changes them. It is separate from the explicit request pathway and its same-clause rule.

**Google Drive (off by default; Phase 2 milestone 1).** This shows file cards for Drive files you pick, nothing else.
- **What it reads:** only the names, types, dates and links of the files you pick in the Google Picker. It never reads their contents, never lists or searches your Drive, never writes, and never sends anything to Gemini.
- **Turning it on:**
  1. Do the one-time Google Cloud setup in `docs/PHASE2_WORKSPACE_DESIGN.md` section 4.
  2. Copy `google-oauth.example.json` to `google-oauth.local.json` (gitignored) and fill it in.
  3. Run `pwsh -File D:\supporter\trial.ps1 -GoogleDrive on -Restart`.
  4. Choose tray > **Connect Google Drive...** (browser sign-in, scope `drive.file` only).
  5. Use **Add Drive files...** in the companion page.
- **Files only:** folders can't be picked yet, because Google does not document whether picking a folder grants its files.
- **Storage:** the sign-in token is encrypted for your Windows user in `%LOCALAPPDATA%\clcx\google-token.bin`.
- **Turning it off:** tray > **Disconnect Google Drive** revokes access and deletes the token and the file list. `-GoogleDrive off -Restart` turns the feature off.
If the companion is closed or Gemini Nano is unavailable, the popup says so and the helper uses a deterministic rules classifier instead. Its cards are labelled **rules fallback**, never on-device.

### Rollback

```powershell
pwsh -File D:\supporter\trial.ps1 -Disable -Restart
```

Everything returns to the classic helper. You can also delete `%LOCALAPPDATA%\clcx\trial.json`.

### Tests

```powershell
pwsh -NoProfile -File tests\trial-core.tests.ps1     # index, policy, fallback, transcript, bridge
pwsh -NoProfile -File tests\build.tests.ps1          # helper + trial C# compile together
cd companion; npm test; cd ..                        # aligner, intent parsing/schema, grounding
pwsh -NoProfile -File tests\browser.e2e.ps1          # real Chrome: companion page, ON_DEVICE_UNAVAILABLE, teleprompter
pwsh -NoProfile -File tests\whisper-bench.ps1        # local Whisper speed/accuracy on synthetic speech
pwsh -NoProfile -File tests\trial-e2e.ps1            # running helper, synthetic transcriber: Ctrl+Alt+M to transcript
pwsh -NoProfile -File tests\live-local-asr.ps1       # running helper, local transcriber: plays speech aloud for about 1 min
pwsh -NoProfile -File tests\e2e.ps1 -Text 'cl Reply with exactly the word: mango'   # Ctrl+Alt+C (calls Claude)
```

## Running the helper

- Runs hidden at login via the Task Scheduler task `clcx helper` (tray icon; right-click > Exit / Open log). Set it up once with `pwsh -File D:\supporter\install-autostart.ps1`.
- Start manually: `Start-ScheduledTask 'clcx helper'`, or `pwsh -File D:\supporter\clcx.ps1`. Only one copy ever runs. `trial.ps1 -Restart` restarts it.
- Stop launching at login: `Unregister-ScheduledTask -TaskName 'clcx helper' -Confirm:$false`.
- Log: `%LOCALAPPDATA%\clcx\clcx.log`. Meeting text is not logged in Trial mode unless `logPrivateText` is set in `trial.json`.

Third-party code and licenses: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
