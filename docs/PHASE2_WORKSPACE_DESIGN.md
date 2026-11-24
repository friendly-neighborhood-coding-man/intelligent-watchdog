# Phase 2 design: first Google Workspace integration

Status: design only, written 2026-11-25 for the Phase 1 completion sprint (WP5). Nothing here is implemented. No Google data was accessed and no OAuth client or console setting was created. The scope names come from Google's public OAuth scope list. Section 6 records what Google's current documentation confirms, what it leaves open, and the design changes that follow.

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
   - Mechanism: in the companion page, a **"Add Drive files…"** button opens the Google Picker. The user picks **individual files** (multi-select). Folder selection is off in the first milestone (see section 6). The helper stores only their ids, names, mime types and modified times in the existing index format, as a new "drive:" root.
   - Not chosen: `drive.readonly` and `drive.metadata.readonly` (restricted scopes covering the whole Drive). They are too broad for this purpose and need Google's security assessment for public use.
2. **Docs, Slides and Sheets: read the selected documents.**
   - Same `drive.file` grant; the Docs, Sheets and Slides APIs accept it for picked files. No new scope is needed.
   - **Use:**
     - The card's "open" goes to the Google URL in the browser.
     - Optional title-level matching (as WP2) uses names only.
     - Reading a document's text only happens when the user asks, for example "show the summary section".
     - The text stays on this PC and is never indexed in bulk.
3. **Calendar: meeting context.**
   - Scope: `https://www.googleapis.com/auth/calendar.events.owned.readonly` (events on calendars you own; see section 6). Read only the event that is happening now: title, attendees' display names, attached Drive links.
   - **Use:** pre-select the meeting's attached documents for file cards.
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
   - Create, all in the same project: an OAuth client of type **Desktop app** (for the helper), an OAuth client of type **Web application** with authorised JavaScript origin `http://localhost:47613` (for the Picker), and an **API key** restricted to the Picker API with HTTP referrer `http://localhost:47613/*`. Note the **project number**: it is the Picker app ID.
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

## 6. Checked against Google's current documentation (2026-11-25)

**Confirmed:**
- **`drive.file` is non-sensitive.** Google lists it under "Non-sensitive scopes" and recommends it because it grants per-file access. `drive.readonly` and `drive.metadata.readonly` are **restricted**. ([Drive scopes guide](https://developers.google.com/workspace/drive/api/guides/api-specific-auth))
- **The Picker needs four things together:** an API key, `setAppId(<Cloud project number>)`, an OAuth access token (`setOAuthToken`), and the Picker API enabled. The OAuth client ID and the app ID must be in the **same Cloud project**, because the app ID is what authorises access to the picked files. ([Picker sample](https://developers.google.com/workspace/drive/picker/guides/sample), [web Picker guide](https://developers.google.com/workspace/drive/picker/guides/web-picker))
- **Client type for the Picker:** a web Picker uses a **Web application** OAuth client with authorised JavaScript origins. Google's example API-key restriction includes `http://localhost/*`. The sample gets its token with Google Identity Services (`accounts.google.com/gsi/client`, token client).
- **Desktop OAuth for the helper:**
  - Loopback redirect `http://127.0.0.1:<port>` is still the recommended method for Windows desktop apps.
  - The copy/paste out-of-band flow has been removed.
  - Google says to always use PKCE.
  - Desktop apps are public clients whose secret is not confidential.
  - ([Native-app OAuth](https://developers.google.com/identity/protocols/oauth2/native-app))
- **Testing mode:** refresh tokens expire **7 days** after consent, with at most 100 test users. ([OAuth overview](https://developers.google.com/identity/protocols/oauth2), [Google Auth Platform help](https://support.google.com/cloud/answer/15549945))
- **Calendar has narrower read scopes than `calendar.events.readonly`:**
  - `calendar.events.owned.readonly`: events on calendars the user owns
  - `calendar.events.freebusy`
  - `calendar.events.public.readonly`

  The design now uses **`calendar.events.owned.readonly`** first. Google's pages do not state the sensitivity class of the Calendar scopes; the consent screen will show it. ([Calendar scopes](https://developers.google.com/workspace/calendar/api/auth))

**Not confirmed:**
- **Selecting a folder under `drive.file`.** Google's pages document `setSelectFolderEnabled` ("allows the user to select a folder") but **do not say** whether that grants access to the files inside, now or added later. Developer reports in issue trackers and forums mostly say it grants the folder only, not its contents. Examples: [Uppy #6385](https://github.com/transloadit/uppy/pull/6385), [Apps Script community](https://groups.google.com/g/google-apps-script-community/c/_W-NKbttfbo/m/DieCBbNHBQAJ), [Google Developer forums](https://discuss.google.dev/t/google-drive-sheets-api-with-drive-file-scope-on-shared-folder-files/402266). These are not authoritative.
  - **Decision:** milestone 1 offers **file selection only**. Folder selection stays off until a test with a synthetic folder in the operator's test account shows what `files.list` returns for its contents. Requesting `drive.readonly` to get folders is **not** planned: it is restricted and reaches the whole Drive.
- **Docs, Sheets and Slides with `drive.file`.** The scope list shows `drive.file` under the Docs, Sheets and Slides APIs. I have not checked each API's own auth page; that check comes before milestone 2.
- **A file picked in the browser, then read by the desktop client.** The Picker authorises the *app*, meaning the Cloud project. The design relies on files picked with the Web client being readable by the helper's Desktop client in the same project. Google's text implies this but does not state it for two client types, so it is test 3 of milestone 1.

## 7. Milestone 1: read-only discovery of explicitly selected files

**Goal:** the operator picks Drive files in the companion. The helper keeps their metadata (id, name, mime type, modified time, web link) in the index under a `drive:` root. A spoken request, or an exact title mention when that feature is on, shows a FILE card that opens the Google URL. No content is read. Flag `googleDrive`, default off.

**Build order, each with mocked tests before any live use:**
1. **`src/GoogleAuth.cs`:**
   - Desktop OAuth with loopback and PKCE (S256), a random `state` checked on return, and scope `drive.file` only.
   - Refresh token encrypted with DPAPI in `%LOCALAPPDATA%\clcx`. Refresh and revoke.
   - Tests use a fake token endpoint: PKCE pair, state mismatch refused, no token in logs, revoke deletes the file.
2. **Picker in the companion:**
   - GIS token client (Web client, origin `http://localhost:47613`), `drive.file`.
   - `DocsView` with folders shown for navigation but **not selectable**. Multi-select on. `setAppId` set to the project number.
   - The access token lives only in page memory. Picked ids and names go to the helper over the paired bridge (`/api/drive-picked`).
   - The CSP is widened only for the Google script and frame hosts the Picker needs, and only on that page.
3. **`src/DriveIndex.cs`:**
   - `files.get` (fields: id, name, mimeType, modifiedTime, webViewLink, trashed) for picked ids only.
   - Refresh at meeting start and on demand. Trashed or inaccessible files are dropped.
   - Tests use a fake Drive API: a picked file appears, an unpicked one is invisible, a trashed one is removed, and a 403 is reported as a clear message.
4. **Integration:**
   - Drive files join `FileIndex` search and the implicit-reference matcher by title, with the card labelled "Drive".
   - `trial.ps1 -GoogleDrive on|off`, plus a tray item "Connect Google Drive… / Disconnect".

**Live checks (operator's test account, synthetic "Watchdog test" files only, after the console setup in section 4):**
1. Connect, pick 2 synthetic files, and get a card for each by voice or the find box.
2. Revoke in the Google Account, and confirm the helper reports it.
3. A file picked in the companion is readable by the helper's Desktop client. If it is not, fall back to one Web client: the companion passes the helper a short-lived access token for metadata calls only, with no refresh token.
4. Folder behaviour test: pick one synthetic folder with folder selection temporarily enabled in a test build, and record what `files.list` with `'<id>' in parents` returns. Folder support is decided from that result.

**Not in milestone 1:** reading document text (milestone 2: Docs, Sheets and Slides), Calendar (milestone 3), any write action, any Gemini use of Drive content.

## 8. Milestone 1 status (2026-11-25): built and tested against mocks, not yet run against Google

**Built (local commits, flag `googleDrive` off by default):**
- **`src/GoogleDrive.cs`:**
  - `GoogleConfig`, loaded from the gitignored `google-oauth.local.json`.
  - `Pkce` (S256).
  - `Dpapi` / `TokenStore`, the encrypted refresh token.
  - `GoogleAuth`: loopback and PKCE, state check, and refusal and revocation of any grant broader than `drive.file`. Refresh, with `invalid_grant` (revoked, or the 7-day Testing expiry) deleting the token and asking for a reconnect. Revoke.
  - `DriveIndex`: picked ids only, `files.get` with metadata fields only, trashed and 404 files dropped, one retry on 401. Google Docs, Sheets and Slides become `<title>.gdoc`, `.gsheet` and `.gslides`.
- **`FileIndex.SetExternal`:** Drive entries are searchable and work with the implicit matcher. They are never saved in the local index or checked on disk. Cards say "Google Drive" and open the https link.
- **Bridge:**
  - `GET /api/drive-config` returns only the Picker's public settings, and only when Drive is on and connected.
  - `POST /api/drive-picked` takes ids, names and types; folders are dropped.
  - With Drive on, the companion page's CSP allows the Picker and Identity Services hosts, and its COOP becomes `same-origin-allow-popups`. With Drive off the headers are unchanged.
- **Companion:** `src/drive.js` adds an "Add Drive files..." button, shown only when Drive is on. It loads the Google scripts on click only. The Picker token stays in page memory. Folders are not selectable, and multi-select is on.
- **Helper:** tray "Connect Google Drive..." / "Disconnect Google Drive". Picked files refresh at helper start and at each meeting start.
- **Settings:** `trial.ps1 -GoogleDrive on|off`, and `-Status` shows the config and connection state. A placeholder-only template is in `google-oauth.example.json`.

**Tests (all local, no Google):**
- `tests\google-drive.tests.ps1`: 44 passed, 0 failed, against `tests\FakeGoogle.cs`, a loopback fake of the token, revoke and Drive endpoints that also plays the browser. It covers:
  - the PKCE RFC 7636 vector, state, consent declined, broader grant, timeout
  - DPAPI storage, and no secrets in logs
  - files.get only, no listing, search or download
  - token renewal, trashed and 404 files, persistence
  - search, cards and implicit matching
  - the bridge headers and endpoints
  - disconnect and `invalid_grant`
- `companion test/drive.tests.mjs`: 3 Picker wiring tests (files only, multi-select, app ID, settings).
- All earlier suites still pass:
  - trial-core: 137
  - companion: 29 in total, including the 3 above
  - build: PASS
  - browser e2e: 2 of 2
- Live helper: with Drive on and no config, the helper logs "Drive stays off" and runs normally.

**Not done, and needs the operator (stop point):**
1. The Google Cloud Console setup (section 4) and `google-oauth.local.json`.
2. Live checks 1 to 4 from section 7, with a test account and synthetic files only. The CSP host list for the Picker comes from Google's docs and has not been seen working in a browser. If the Picker is blocked, the companion's console will name the missing host.