# clcx: Claude / Codex anywhere

Select text that starts with `cl` (Claude) or `cx` (Codex) in any app and press **Ctrl+Alt+C**.
The selection is replaced with the answer. Your clipboard is restored afterwards.

## Meeting assist: Ctrl+Alt+M

Press **Ctrl+Alt+M** to start (also in the tray menu), and press it again or click Stop to end. While it runs:

- It records system audio (the other people, labeled Them) and your default mic (Me). Every 30 seconds the audio goes to Groq's Whisper (`whisper-large-v3-turbo`, uses the `GROQ_API_KEY` user variable). Silent stretches are never sent.
- About once a minute it takes a screenshot of the screen your active window is on.
- A small always-on-top popup in the bottom-right corner shows NOW (what's being discussed), SAY (a reply you can use) and SO FAR (key points and action items). It refreshes about every 90 seconds. Claude (Sonnet 5.5, medium effort, with web search) does this on your subscription.
- Click the box in the middle, type a question and press Enter. It's answered right away, using the meeting so far plus a web search when needed. **Suggest now** refreshes immediately, and **Copy reply** copies the SAY part.
- The popup is hidden from screen sharing and from its own screenshots. It never steals focus from your meeting app.
- When you stop, notes (summary, decisions, action items, open questions) plus the full transcript are saved to `Documents\Meeting notes` and opened. Audio and screenshots are deleted.
- Use headphones if you can. On speakers the mic also hears the other side. Lines that just echo them are dropped, but some may slip through.
- Settings (key, intervals, effort, `'local'` whisper.cpp instead of Groq) are in the Meeting assist block at the top of `clcx.ps1`.

## Running it

- Runs hidden at login via the Task Scheduler task `clcx helper` (tray icon; right-click > Exit / Open log).
  Set it up once with `pwsh -File D:\supporter\install-autostart.ps1` (this also removes the old `shell:startup` shortcut).
- Start manually: `Start-ScheduledTask 'clcx helper'`, or `pwsh -File D:\supporter\clcx.ps1`. Only one copy ever runs.
- Stop launching at login: `Unregister-ScheduledTask -TaskName 'clcx helper' -Confirm:$false`.
- Settings (hotkey letter, Codex model, timeout) are at the top of `clcx.ps1`; restart the helper after editing.
- Log: `%LOCALAPPDATA%\clcx\clcx.log`
