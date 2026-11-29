# Operator checklist: the manual actions still needed, in order

Everything else is done and tested locally (mocked where Google or Firebase would be needed). Each step says what it unblocks.

## 1. Review and decide on the local branches (nothing is pushed)

| Branch | Head | Contents |
|---|---|---|
| `security/hardening` | `e8df118` | Security fixes and `docs/SECURITY_AUDIT.md`. Branched from `candidate/drive-native-picker` (`a1bdc50`). |
| `feature/workspace-readonly` | latest | Built on the security branch: read-only Docs, Sheets and Slides, the read viewer, the privacy panel, the demo. |
| `candidate/drive-native-picker` | `a1bdc50` | Single Desktop client with Google's desktop Picker. Unchanged. |
| `baseline/drive-m1-two-clients` | `4e510e5` | Earlier two-client design. Unchanged. |

Tell me which to push, and where. No merges or pushes happen without your OK.

## 2. Google Cloud Console (unblocks live Drive, Docs, Sheets and Slides)

Use one project; the project behind Firebase `intelligent-watchdog` is fine. No billing.

1. **Enable APIs** ([API Library](https://console.cloud.google.com/apis/library)):
   - **Google Drive API**
   - **Google Picker API** ([desktop Picker guide](https://developers.google.com/workspace/drive/picker/guides/desktop-mobile-picker))
   - **Google Docs API**
   - **Google Sheets API**
   - **Google Slides API**
2. **Google Auth Platform** ([configure consent](https://developers.google.com/workspace/guides/configure-oauth-consent)):
   - Audience **External**, publishing status **Testing**.
   - Add yourself as a **test user**.
   - Under Data access, add **only** `https://www.googleapis.com/auth/drive.file`. Docs, Sheets and Slides need no other scope: Google's API reference lists `drive.file` for `documents.get`, `spreadsheets.get`, `values.get` and `presentations.get`.
3. **Clients:**
   - Create **one** OAuth client of type **Desktop app** ([native apps](https://developers.google.com/identity/protocols/oauth2/native-app)).
   - Leave **"Use this client for an AI-powered agent" unticked**. This can't be changed later.
   - You need no API key and no Web client.

## 3. Local configuration

```powershell
Copy-Item D:\supporter\google-oauth.example.json D:\supporter\google-oauth.local.json
```

Fill in `clientId` and `clientSecret` from the Desktop client. The file is gitignored. Then:

```powershell
pwsh -File D:\supporter\trial.ps1 -GoogleDrive on -GoogleConfig default -Restart
```

## 4. Live checks (test account, synthetic files only; tell me when you're ready and I'll guide or log them)

Create 3 synthetic files in a "Watchdog test" folder of your test account: a Doc, a Sheet and a Slides deck.

1. Choose tray > **Choose Google Drive files...**, pick the 3 files, and confirm a card for each. In the log, confirm Google returned the state check together with the picked ids; the log shows counts only.
2. Click **read** on each card. For the Sheet, read a range such as `Sheet1!A1:C3`.
3. Pick one more file in a second run, and confirm the first 3 still work.
4. Cancel on Google's page, and confirm "cancelled; nothing was shared".
5. Remove the app's access under Google Account > Security > Third-party connections, then use the app. Confirm the cards disappear and a reconnect is asked for.
6. Optional: sign in with a second Google account, and confirm the first account's files are removed.

## 5. Firebase cloud search (optional; unblocks a successful cloud search)

1. Firebase console > AI Logic: enable the **Gemini Developer API**, which needs no billing.
2. Confirm a current model that supports Google Search grounding, and type it into the companion's model field. The default `gemini-3.6-flash` is unverified.
3. App Check:
   - Create a **reCAPTCHA Enterprise** key, and put `recaptchaEnterpriseSiteKey` in `companion/firebase-config.local.json`.
   - Add `"appCheckDebug": true` for localhost. Don't add localhost to reCAPTCHA.
4. Run one search and register the debug token printed in the companion tab's console under App Check > Manage debug tokens. Keep that token private.

## 6. Human checks

1. **Teleprompter:**
   ```powershell
   $env:SPOKEN = '0,1,3,4,5'; pwsh -NoProfile -File D:\supporter\tests\live-voice.ps1
   ```
   Read the script aloud and **skip paragraph 3**.
2. **Look at the cards:**
   - the "mentioned" and "N files named…" cards (implicit references, `trial.ps1 -ImplicitFiles on -Restart`)
   - the read viewer and the privacy panel

   Then decide whether implicit references should be on by default.
3. **Folders:** approve any real folders to index. Today only `D:\supporter\demo-files` is indexed.
