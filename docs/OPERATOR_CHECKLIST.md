# Operator checklist: live Firebase and Google (shortest path)

Use synthetic data and a **test** Google account only. Stay on the free tier. Keep filled-in configs, the App Check debug token and the OAuth secret out of Git, chat and the video. Replace `<project-id>` with your Firebase project id. **A** is required. **B** and **C** are optional: if one is blocked, the demo shows the honest fallback (failure note, or MOCK).

## A. On-device inference (required, about 10 min)

1. [Project settings > Your apps](https://console.firebase.google.com/project/<project-id>/settings/general): copy the web app config. Then on [AI Logic](https://console.firebase.google.com/project/<project-id>/ailogic), click **Get started** and choose **Gemini Developer API** (no billing).
2. Put the config into the gitignored local file and build the companion:
   ```powershell
   cd D:\supporter; Copy-Item companion\firebase-config.example.json companion\firebase-config.local.json; notepad companion\firebase-config.local.json
   cd companion; npm ci; npm run build; cd ..
   pwsh -File trial.ps1 -Enable -Folder D:\supporter\demo-files -ChromeProfile D:\AI\chrome-companion -Transcriber synthetic -Fixture D:\supporter\demo\demo-meeting.txt -Restart
   ```
3. Press **Ctrl+Alt+M**, click **Companion**, type the code, then click **Pair and start on-device model**.
   **Expect:** `On-device model ready (init ... ms ...)` in the companion log. If it is not ready, check that `chrome://on-device-internals` shows the model as Ready (it needs about 20 GB free on D:).
4. Press **Ctrl+Alt+M** twice (stop, then start), so the whole script runs paired.
   **Expect:** `[Them] LOCAL_FILE_SEARCH by Gemini Nano on device ... -> allowed` and a FILE card for `Q3 Budget Report.csv` that is not labelled rules fallback. DevTools > Network shows no `googleapis` request during classification.

## B. Cloud search with App Check (optional, about 10 min)

1. [reCAPTCHA keys](https://console.cloud.google.com/security/recaptcha): create a **website** key (don't add localhost). In [App Check](https://console.firebase.google.com/project/<project-id>/appcheck), register the web app with **reCAPTCHA Enterprise** and that key. Leave enforcement off.
2. In `companion\firebase-config.local.json`, set `"recaptchaEnterpriseSiteKey": "<key>"` and `"appCheckDebug": true`.
3. In the companion's **Web model** field, type a current model that supports Google Search grounding ([model list](https://firebase.google.com/docs/ai-logic/models)). The default `gemini-3.8-flash` is on Firebase's grounding list (checked Dec 1, 2026), but not yet run live.
4. Run the demo meeting with **Cloud search** ticked. At the line "[Me] Can I check the latest IEA electricity forecast?", copy the **App Check debug token** from the DevTools Console. Add it under App Check > Apps > **Manage debug tokens**.
5. Run it again. **Expect:** for "[Them] Can you look up...", `held back: web_needs_your_voice`, and nothing is sent. For the "[Me]" line, *Web result: grounded in N source(s)* in the companion, and a WEB card in the popup.

## C. Google Drive, Docs, Sheets, Slides (optional, about 15 min)

1. Enable the [Drive](https://console.cloud.google.com/apis/library/drive.googleapis.com), [Picker](https://console.cloud.google.com/apis/library/picker.googleapis.com), [Docs](https://console.cloud.google.com/apis/library/docs.googleapis.com), [Sheets](https://console.cloud.google.com/apis/library/sheets.googleapis.com) and [Slides](https://console.cloud.google.com/apis/library/slides.googleapis.com) APIs.
2. [Google Auth Platform](https://console.cloud.google.com/auth/overview):
   - Branding: app name and support email.
   - [Audience](https://console.cloud.google.com/auth/audience): **External**, **Testing**, and add the test account as a test user.
   - [Data access](https://console.cloud.google.com/auth/scopes): only `https://www.googleapis.com/auth/drive.file`.
   - [Clients](https://console.cloud.google.com/auth/clients): one **Desktop app** client. Leave the "AI-powered agent" box **unticked**.
3. In the test account, create the 3 files from [`demo/google-test-files.md`](../demo/google-test-files.md).
4. Configure and restart:
   ```powershell
   cd D:\supporter; Copy-Item google-oauth.example.json google-oauth.local.json; notepad google-oauth.local.json   # clientId, clientSecret
   pwsh -File trial.ps1 -GoogleDrive on -GoogleConfig default -Restart
   ```
5. Tray > **Choose Google Drive files...**, sign in with the test account, and pick the 3 files.
   **Expect:** the browser says "Done: 3 file(s) shared..." and the log has `google: 3 file(s) picked, 3 new`. If the sign-in is refused with a message, note it: the desktop Picker's `state` and the `about.get` account check are the two unverified points, and both fail safe.
6. Type `Q4 launch plan` in the popup, then click **read**.
   **Expect:** a Google Drive card (not MOCK), and a read-only viewer "Google Docs (live from your Google account)".

Results to note for the Devpost form: A4 (pass or fail), B5, and C5 or C6, each with the date.
