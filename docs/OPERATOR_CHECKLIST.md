# Operator checklist: live Firebase and Google (shortest path)

**Status (Dec 1, 2026, 04:10 KST):** the console configuration is done for project `intelligent-watchdog` (Spark plan, no billing):

- **Firebase:** AI Logic uses the Gemini Developer API, and App Check is set up with a reCAPTCHA Enterprise key and **enforcement on**.
- **Google Cloud:** the Drive, Picker, Docs, Sheets, Slides and reCAPTCHA Enterprise APIs are enabled.
- **Consent screen:** External, Testing, `drive.file` only, with one Desktop OAuth client.
- **Local configs:** `companion\firebase-config.local.json` and `google-oauth.local.json` are written. Both are gitignored.

What is left needs you: a secret, a sign-in or consent, or a click in your own Chrome. Keep every token out of chat, Git, screenshots and the video.

## A. On-device AI (verified live Dec 1, 03:53 KST)

1. Press **Ctrl+Alt+M**. In the popup, click **Companion**, then **Copy code**. Paste the code and click **Pair and start on-device AI**.
2. Wait until the popup chip reads **On-device AI** and **Start Demo** is enabled, then press **Start Demo**.

**Expect:** `[Them] LOCAL_FILE_SEARCH by Gemini Nano on device ... -> allowed` in the companion's activity log, and a **LOCAL DOCUMENT · on-device AI** card for `Q3 Budget Report.csv`.

## B. Cloud search (App Check enforced): about 2 minutes

1. Run the standalone smoke test. It needs no helper restart, pairing or Gemini Nano, it makes one synthetic grounded query, and it never prints the token:
   ```powershell
   cd D:\supporter\companion; $env:WATCHDOG_APPCHECK_DEBUG_TOKEN = Read-Host -MaskInput 'App Check debug token'; node test/cloud-search-smoke.mjs; Remove-Item Env:WATCHDOG_APPCHECK_DEBUG_TOKEN
   ```
   **Result Dec 1, 04:01 KST:** App Check passed end to end (token exchange, header on the request). `gemini-3.8-flash` was refused with **HTTP 429, free-tier quota**.

   **Retry with a lighter model** that is also on Firebase's grounding list (the model name goes after the script):
   ```powershell
   cd D:\supporter\companion; $env:WATCHDOG_APPCHECK_DEBUG_TOKEN = Read-Host -MaskInput 'App Check debug token'; node test/cloud-search-smoke.mjs gemini-3.5-flash-lite; Remove-Item Env:WATCHDOG_APPCHECK_DEBUG_TOKEN
   ```
   If it passes, type `gemini-3.5-flash-lite` into the companion's **Cloud model** field. If it is also 429, check the project's limits at https://ai.dev/rate-limit. Don't enable billing; record the 429 honestly instead, and the demo shows the failure note.
   - If the token exchange fails with 403, the token is not registered for this web app. Check [App Check > Apps > intelligent-watchdog-companion > Manage debug tokens](https://console.firebase.google.com/project/intelligent-watchdog/appcheck/apps).
2. Load the fixed companion: reload the companion tab with Ctrl+R, pair again, and wait for **On-device AI**. Then tick **Allow cloud search** and run the demo meeting.

   **Expect:** for "[Me] Can I check the latest IEA electricity forecast?", a **CLOUD SEARCH** card with sources. "[Them]" asking the same is held back.

## C. Google Drive, Docs, Sheets, Slides: about 10 minutes, optional

1. Add the Google account you'll use under [Audience > Test users](https://console.cloud.google.com/auth/audience?project=intelligent-watchdog).
2. In that account, create the 3 synthetic files from [`demo/google-test-files.md`](../demo/google-test-files.md).
3. Choose tray > **Choose Google Drive files...**, sign in, consent to `drive.file`, and pick the 3 files.

   **Expect:** "Done: 3 file(s) shared..." in the browser. If the sign-in is refused with a message, note it and use the MOCK server for the video instead. The refusal is safe: nothing is stored.
4. Type `Q4 launch plan` in the popup's find box, then click **read** on the card.

   **Expect:** a **GOOGLE DRIVE** card and a read-only viewer titled "Google Docs (live from your Google account)".

Also delete any `client_secret_*.json` left in `D:\Downloads`.
