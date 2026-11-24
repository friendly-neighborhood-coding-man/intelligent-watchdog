# Phase 2 design: first Google Workspace integration

Status: design only, written 2026-11-25 for the Phase 1 completion sprint (WP5). Nothing here is implemented. No Google data was accessed and no OAuth client or console setting was created. The scope names come from Google's public OAuth scope list. Check them against the current list when the OAuth client is created, because Google changes scope classifications.

## 1. Two separate things: Workspace retrieval and cloud Gemini

| | Workspace API retrieval | Cloud Gemini inference |
|---|---|---|
| What | The helper fetches **your own** Drive files, Docs, Sheets, Slides and Calendar events with OAuth, like any desktop client. | Sending text to Gemini in the cloud for an answer (today: the opt-in WEB search). |
| Where the data goes | Google's servers to this PC, then to the local index and cards. Nothing is sent onward. | This PC to Google's Gemini API. |
| Consent | One OAuth grant per scope, revocable in the Google Account. Off until the operator connects an account. | Per meeting ("Cloud search" box) plus the per-request policy, as now. |
| Default | Off | Off |

These stay separate controls. Content fetched from Workspace is **never** sent to Gemini, cloud or on-device, unless a later, separate feature asks for that per request. File cards from Drive work exactly like local file cards: the classifier sees only the spoken line, and the policy and index do the rest.

## 2. Order and scope (narrowest first)

1. **Drive: authorised document discovery.**
   - Scope: `https://www.googleapis.com/auth/drive.file`. This is non-sensitive: the app only sees files the user picked with the Google Picker, or files the app created.
   - Mechanism: in the companion page, a **"Add Drive files…"** button opens the Google Picker. The user picks files or folders for meetings. The helper stores only their ids, names, mime types and modified times in the existing index format, as a new "drive:" root.
   - Not chosen: `drive.readonly` and `drive.metadata.readonly` (restricted scopes covering the whole Drive). They are too broad for this purpose and need Google's security assessment for public use.
2. **Docs, Slides and Sheets: read the selected documents.**
   - Same `drive.file` grant; the Docs, Sheets and Slides APIs accept it for picked files. No new scope is needed.
   - **Use:**
     - The card's "open" goes to the Google URL in the browser.
     - Optional title-level matching (as WP2) uses names only.
     - Reading a document's text only happens when the user asks, for example "show the summary section".
     - The text stays on this PC and is never indexed in bulk.
3. **Calendar: meeting context.**
   - Scope: `https://www.googleapis.com/auth/calendar.events.readonly` (sensitive). Read only the event that is happening now: title, attendees' display names, attached Drive links.
   - **Use:** pre-select the meeting's attached documents for file cards.
   - Before building this, check whether Google offers a narrower calendar scope that is enough, such as events the user owns only.
4. **Cross-service tasks with write actions.** Phase 2b, not now.
   - Every write gets an explicit approval card ("Create a doc…", "Add a calendar note…") showing the exact change, and is done only on a click.
   - Writes need extra scopes (for example `documents`, `calendar.events`), requested **only when the first write feature ships**, by incremental authorisation.

## 3. OAuth design

- **Client type:** "Desktop app" OAuth client.
  - The helper runs the authorisation-code flow with **PKCE** and a **loopback redirect** (`http://127.0.0.1:<random port>`), opening the consent page in the default browser.
  - No embedded webview, and no client secret treated as secret (desktop clients can't keep one).
- **Picker:** the Picker runs in the companion page (served on `http://localhost:47613`) and needs:
  - an API key restricted to the Picker API and that origin
  - the OAuth access token, handed over the existing paired loopback bridge, kept in memory and never persisted in the browser
  - the companion's CSP opened only for the Picker's script and frame hosts
- **Token storage:**
  - The refresh token is encrypted with Windows DPAPI (`ProtectedData`, current user) in `%LOCALAPPDATA%\clcx\google-token.bin`.
  - It is never in Git, logs, the companion page or `trial.json`.
  - "Disconnect Google" in the tray revokes the token at Google and deletes the file.
- **Incremental authorisation:** ask for `drive.file` first and Calendar only when the user turns on calendar context. Never request write scopes before a write feature exists.
- **Logging:** ids and counts only, like today. No file names or event titles unless `logPrivateText` is on.

## 4. Manual Google Cloud Console setup (operator)

1. Use the Google Cloud project behind Firebase project `intelligent-watchdog`, or a new one; the Spark plan is fine. Workspace read APIs are free within quota, so no billing is needed.
2. Enable the **Google Drive API**, **Google Picker API**, **Google Docs API**, **Google Sheets API** and **Google Slides API**. Enable the **Google Calendar API** later, for step 3.
3. **OAuth consent screen:**
   - User type External, publishing status **Testing**, with the operator's account as the only test user. Testing mode needs no Google verification. Its refresh tokens expire after 7 days, which is fine for a trial.
   - Add only the `drive.file` scope at first.
4. **Credentials:**
   - Create an OAuth client of type **Desktop app**, and an **API key** restricted to the Picker API with HTTP referrer `http://localhost:47613/*`.
   - Keep both in a gitignored `google-oauth.local.json` next to `firebase-config.local.json`.
5. To go beyond personal testing later: production publishing, plus Google's verification for any sensitive scope (Calendar).

## 5. Implementation plan and checks

- **New code:**
  - `src/GoogleAuth.cs`: PKCE loopback flow, DPAPI token store, refresh and revoke.
  - `src/DriveIndex.cs`: picked-file metadata in the `FileIndex` format, change polling with `changes.list` over picked files.
  - A companion Picker button.
  - A tray item "Connect Google Drive…" / "Disconnect Google".
- **Flag:** `trial.json "googleDrive": false` (default), `trial.ps1 -GoogleDrive on|off`. Off means no Google traffic at all.
- **Tests:**
  - Mocked HTTP for the OAuth token exchange, refresh, revoke and Drive list calls. The PKCE verifier and state are checked.
  - No token appears in logs or the companion.
  - Disconnect deletes the token.
  - A picked file shows a card. Unpicked files are invisible.
  - Workspace content never reaches `/api/events` or the Gemini prompt.
- **Live test:** the operator's own test account and a synthetic "Watchdog test" folder only; never real documents until the operator chooses files in the Picker.
- **Not in Phase 2a:** full-Drive search, background indexing of document text, any write action, and any sending of Workspace content to Gemini.
