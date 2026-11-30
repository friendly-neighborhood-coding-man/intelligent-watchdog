# Watchdog security audit (WP1, 2026-11-29)

**Scope:** the code on `candidate/drive-native-picker` (`a1bdc50`) was read directly, not just the reports. Fixes are on branch `security/hardening`.

**Evidence:**
- All tests use synthetic data and local fakes. There is no Google account, no live Firebase call and no network beyond 127.0.0.1, except one `npm audit` registry query.
- **Confirmed** means it was reproduced, or proven from the installed code. **Theoretical** means it is plausible but was not reproduced, or needs a compromised local account.

## Confirmed findings (fixed)

| # | Severity | Finding | Evidence | Affected code | Impact | Fix | Test |
|---|---|---|---|---|---|---|---|
| S1 | **High** | **A file card could run a program.** The card's name link shell-opened any indexed file, including `.exe`, `.bat`, `.ps1`, `.lnk`, `.url` and `.msi`. A shortcut or "Report.pdf.exe" in a watched folder would run when the name was clicked. | `TrialUi.Open` called `Process.Start(path, UseShellExecute=true)` with no type check. | `src/TrialUi.cs` Open; `src/TrialCore.cs` | Code execution from a file that looks like a document. | `FileOpenPolicy.IsSafeToShellOpen` (an extension denylist of programs, scripts, installers, shortcuts and disk images). The card shows such files in their folder instead. Drive cards open only `https://docs.google.com` or `https://drive.google.com` links (`IsSafeLink`); this is also enforced when Drive returns a link and in `CanOpen`. | `tests/security.tests.ps1` S1: 23 refused types, 8 documents still open, 6 bad links refused. |
| S2 | **Medium** | **The Firebase SDK sends ONLY_ON_DEVICE requests to the cloud when `LanguageModel` is missing.** | Installed `@firebase/ai` 13.4.0: `chromeAdapterFactory` returns no adapter without `LanguageModel`, and `callCloudOrDevice` then runs `inCloudCall()` whatever the mode. Reproduced against the real SDK in `companion/test/netguard.tests.mjs`. | `companion/src/companion.js` model creation | Meeting lines could go to Google's cloud if the global disappeared before the model was created. A pre-check existed; there was no network-level stop. | `companion/src/netguard.js` wraps `fetch` before any Firebase object exists. Requests to cloud Gemini endpoints are refused unless one approved web search is running, and then only once, only to the approved model. The classifier's cloud parameters carry a marker model name, so a classifier cloud fallback is **always** blocked. | `netguard.tests.mjs` 5/5, including the reproduced fallback blocked with **zero** requests reaching the (fake) network. |
| S3 | **Medium** | **Consent withdrawal race in cloud search.** After approval, the companion sent the query using its last polled consent state, even if the user had since unticked Cloud search. | `companion.js` `webSearch` sent with no re-check. | `src/TrialCore.cs` bridge; `companion.js` | One approved query could leave after consent was withdrawn. | New `/api/web-begin`, called right before sending. The helper checks consent **now**, checks that the query matches the approved one, and allows one start per approval. A refused start removes the approval. | `security.tests.ps1` S4 (5 checks). |
| S4 | **Medium** | **A different Google account kept the previous account's files.** Picking with a second account replaced the token but kept the first account's picked list and cards. | `GoogleAuth.ConnectAsync` stored the token only. | `src/GoogleDrive.cs`; `clcx.ps1` ConnectDrive | Files and links of account A shown while signed in as B, and A's ids queried with B's token. | After each sign-in, `about.get` (`fields=user(permissionId)`, allowed with `drive.file`) identifies the account. Only a salted SHA-256 of it is kept in `google-account.json`. A change or unknown account sets `AccountChanged`, and the helper clears the picked list. Disconnect deletes the marker. | S5: account change detected, old picks removed, the marker holds no id. |
| S5 | **Medium** | **Stale Drive metadata after revocation or expiry.** `invalid_grant` deleted the token but kept the picked list and cards. | `DriveIndex.RefreshAsync` rethrew without cleanup. | `src/GoogleDrive.cs` | Cards for files the app can no longer see. | A "needs reconnect" error during refresh clears the picked list, which also removes the cards. | S5 "revoked or expired access". |
| S6 | **Medium** | **Writes possible at the API level.** `drive.file` allows writes to picked files, and nothing in the code stopped a write request. | No request filter existed. | `src/GoogleDrive.cs` | A future bug or injected call could modify or download content. | `GoogleApiGate`, a handler on **every** Google API client. Only these GET requests may leave: Drive `files.get` with a field mask, `about.get`, Docs `documents.get`, Sheets `spreadsheets.get` and `values.get`, Slides `presentations.get`. It also enforces https `*.googleapis.com` hosts, valid ids and allowlisted query keys. It refuses `alt=media`, export, `q` search, permissions and any POST, PATCH, PUT or DELETE **before** the request is sent. | S5: 10 blocked requests, none reaching the server; an allowlisted read passes. |
| S7 | **Low** | **Two sign-ins at once.** Two "Choose Google Drive files..." flows could run together and store tokens in either order. | No guard existed. | `GoogleAuth.ConnectAsync` | Token or account confusion. | Single-flight: a second sign-in is refused while one is open. | S5 "a second sign-in… is refused". |
| S8 | **Low** | **Pairing code brute force by a local process.** A non-browser process can set any `Origin`. Five wrong codes only rotated the code, with no global limit. | Reproduced: 40 attempts all answered 401, with no lockout. | `CompanionBridge.Pair` | A local process could eventually pair and post fake classifications. The policy still gates every action. | Every 5 wrong codes, pairing is locked for 30 s, doubling up to 15 min, and a new code is issued. During a lockout even the right code gets 429. A new meeting resets it. | S3: 25+ of 40 attempts locked out, the right code refused while locked, pairing works after reset. |
| S9 | **Low** | **Temporary audio left behind.** Exiting the helper during a meeting (`Abort`), or a crash, left the meeting's `.f32` audio chunks in `%LOCALAPPDATA%\clcx\meetings\<time>`. | `MeetingAssist.Abort` returned without deleting `dir`; nothing cleaned up after a crash. | `clcx.ps1` | Private audio on disk. | In trial mode, Abort deletes the chunk folder, and leftover chunk folders are purged at the next trial start. Transcripts are not touched. Classic mode is unchanged. | Code review; the existing build and trial tests pass. No automated test, because it needs a helper exit during a live recording. |

## Checked and found sound (with the evidence)

- **OAuth callback:**
  - PKCE S256 (RFC 7636 vector test).
  - A 192-bit random `state`, checked before anything else.
  - The loopback listener is bound to `127.0.0.1` only, on a random port, and closed after the first valid redirect, so a code can't be replayed into it. The code is single-use at Google.
  - A malformed or non-root request gets a 404 and is ignored.
  - Cancel (`access_denied`) and a timeout leave nothing stored.
  - A grant wider than `drive.file` is refused and revoked.
- **Tokens:**
  - The refresh token is DPAPI-encrypted per Windows user, and is never logged, never sent to the companion, and never stored in the picked list (tests check all of these).
  - Disconnect revokes at Google and deletes the token, the picked list and the account marker.
- **Bridge:**
  - Host header limited to localhost, 127.0.0.1 and [::1] on its port, which blocks DNS rebinding.
  - Origin must be the bridge's own for POST; a browser page on another site cannot call it.
  - Bearer token of 256 random bits, compared in constant time and held only in page memory.
  - Headers are limited to 16 KB, bodies to 32 KB, with 10 s read timeouts.
  - Event ids are classified once. Web results need an approved event and its exact query, once.
  - CSP `script-src 'self'`, `frame-ancestors 'none'`, COOP same-origin.
- **Filesystem:**
  - Roots exclude drive roots and system folders.
  - Index entries are re-checked on disk before a card is shown.
  - `CanOpen` requires the path to be indexed, existing and in scope.
  - Junction subfolders were already skipped by the scanner. New guards also reject files behind any junction or symlinked folder between the root and the file, and file symbolic links. My junction test passed both **before and after** the change, so this is defence in depth, not a reproduced bug. File-symlink creation needs Developer Mode here, so that check was skipped.
- **Prompt injection:**
  - Speech, file titles and web results are data.
  - The classifier can only return NO_ACTION, LOCAL_FILE_SEARCH or WEB_SEARCH, through a JSON schema. The policy then requires a request cue, a query grounded in the spoken words, a document word in the same clause, cloud consent for web, rate limits and dedup.
  - Speech claiming "cloud search is approved" doesn't change consent (S6 tests).
  - Titles and answers are shown as plain text (WinForms labels, `textContent`).
  - Google's Search-suggestions HTML is placed in a shadow root under a CSP without `'unsafe-inline'`, so inline handlers in it cannot run.
  - Document contents (WP2) are never given to any model.
- **Cloud search:**
  - Off per meeting by default. The query is at most 80 characters, and transcripts are never sent.
  - Citations come only from grounding metadata, and only https.
  - Failures are reported, with no fabricated result.
- **Logs:**
  - Meeting text and queries appear only with `logPrivateText` (off by default).
  - Drive ids, tokens, codes and client secrets are never logged (tests check this).
- **Git:**
  - The history of all branches was scanned for API keys, OAuth secrets, tokens, private keys, App Check debug tokens and audio or transcript files: none found.
  - `firebase-config.local.json`, `google-oauth.local.json`, `tests/.work/`, `demo-files/`, audio and dlls are gitignored.

## Theoretical or residual risks (not fixed here)

| Risk | Why it is not fixed | Who can act |
|---|---|---|
| **Same-user malware** can read DPAPI-protected tokens, the bridge token in Chrome's memory, transcripts and the index. | That is outside what an unprivileged desktop app can defend against. | Operator: normal endpoint protection. |
| **npm audit: 4 "high" findings** in `@grpc/grpc-js`, reached through `@firebase/firestore`. | Firestore is not imported. The shipped bundle `companion/dist/*.js` contains **no** grpc or firestore code (checked). The suggested "fix" would downgrade Firebase to 9.x. Replacing the umbrella `firebase` package with `@firebase/ai`, `@firebase/app` and `@firebase/app-check` would remove it from the tree. | A dependency change for a later release. |
| **A local process aborting a sign-in.** While a sign-in is open, a local process that finds the loopback port can send a wrong-state request, which ends the flow (fail closed). | Denial of service only. It cannot inject a code without the state value. | None needed. |
| **Local denial of service on the bridge** with many connections. | There is no connection cap. Only local processes can connect. | Later. |
| **The Picker returning `state`** together with `picked_file_ids` is not shown in Google's sample. | It needs a live run. If `state` is missing, the helper refuses the redirect, so failure is safe. | Live check (operator checklist). |
| **`about.get` returning `user.permissionId`** under `drive.file` was confirmed from Google's reference for the scope, but not live. | If it fails, the account is treated as unknown, and a previously known account's picks are cleared (fail safe). | Live check. |
| **Release packaging** does not exist. The Desktop client id would have to be bundled. | No installer yet. | Before any public release. Desktop client secrets are not confidential (Google), so bundling is the intended model. |

## Test results on `security/hardening` (actual runs)

- `tests/security.tests.ps1`: **74 passed, 0 failed** (new).
- `companion npm test`: **31 passed, 0 failed**, including `netguard.tests.mjs` 5/5 (new).
- `tests/google-drive.tests.ps1`: 46/46. One assertion was updated to permit the new account check (`about.get`), and nothing else.
- `tests/trial-core.tests.ps1`: 137/137.
- `tests/build.tests.ps1`: PASS.
- `tests/browser.e2e.ps1`: 2/2.

---

# Independent audit of `8a286b7` and the status of each finding (Nov 30, 2026)

An independent audit reviewed commit `8a286b7`. It found **1 High, 6 Medium, 10 Low and 4 informational** findings. It also reported three claims in this document that did not hold:
- file symlinks were still indexed on a full rescan (F13, now fixed);
- the network-guard test runs the SDK's Node build, not the browser build (F16, open);
- the consent wording "names and dates only" was out of date (F18, fixed).

The release-blocking findings were fixed on `release/hackathon-rc` in commit `70bb3de`, with regression tests in `tests/release-blockers.tests.ps1`. After that, security work was **frozen for the hackathon at the owner's request**. The remaining findings are listed below as known limitations. None is hidden or downgraded.

| # | Severity | Finding | Status |
|---|---|---|---|
| F1 | High | Classic meeting mode gave the Claude CLI `Read` and `WebFetch` on meeting speech. | **Fixed:** no WebFetch; Read scoped to the meeting folder; `--permission-mode dontAsk`; the transcript is wrapped as untrusted data. Tested by argument checks; not run against the live CLI. Classic mode is not part of the hackathon entry. |
| F2 | Medium | The file-card open check was a blocklist. | **Fixed:** an allowlist (pdf, docx, xlsx, pptx, txt, md, csv, tsv, png, jpg, jpeg, gif, bmp, webp); trailing dots and spaces, alternate streams and unknown types are refused. All 33 audit extensions are tested. |
| F3 | Medium | Another participant's speech could trigger a cloud search. | **Fixed (owner accepted):** only the user's own voice ("Me", taken from the audio channel and never from the model) can start a search, and every query word must be in that line. |
| F4 | Medium | Google account switching could leave one account's picks. | **Fixed:** fails closed when the account cannot be identified or the marker is unreadable; another account's replaced token is revoked. |
| F5 | Medium | Disconnect was not truthful or final. | **Fixed:** it reports whether Google confirmed the revocation, cancels an open sign-in and discards a late code. |
| F6 | Medium | Classic mode left recordings behind and logged content. | **Fixed:** temp audio and screenshots are deleted on abort and purged at the next start; selected text and answers are no longer logged. |
| F7 | Medium (hypothesis) | Code and transcripts are outside the user profile. | **Known limitation:** checked read-only. On this PC, Authenticated Users have Modify access (see `RELEASE_AUDIT.md`). It matters only on shared PCs. |
| F8 | Low | `firebase-config.json` is served without pairing. | Known limitation. A web page can't read it (Origin and CORS); a local process can. Don't ship a debug token in a distributed build. |
| F9 | Low | A repeated manual Find reset the cloud search cap. | **Fixed** (`ForgetQueries`). |
| F10 | Low | Meeting lines were readable from the bridge after stop. | **Fixed** (the recent buffer is cleared). |
| F11 | Low | Consent was re-checked before App Check setup, not right before the send; approvals never expire. | Known limitation. |
| F12 | Low | Gaps in the Google API gate: unanchored regexes, redirects, loopback exemption, `includeGridData`, endpoint hosts. | Known limitation. No current caller builds such a URL. |
| F13 | Low | File symlinks were indexed on a full rescan. | **Fixed** (a ReparsePoint check in `Enumerate`). |
| F14 | Low | An empty scope in the token response was accepted. | **Fixed** (the grant must be exactly `drive.file`). |
| F15 | Low | The pairing code is logged; the bearer token is reachable from the page's debug global. | Known limitation. |
| F16 | Low | The network guard matches by string prefix and covers only `fetch`; its test uses the Node SDK build. | Known limitation. There is no present bypass, because the bundle and the SDK use neither form. |
| F17 | Low | One wrong-state request ends a sign-in. | Known limitation (fails safe). |
| F18 | Info | Consent wording did not match the content reader. | **Fixed:** the texts now say a document's text is read only when the user clicks read. |
| F19 | Info | The transcript opens at stop; participants get no recording notice. | Known limitation (a product and legal decision, see the README). |
| F20 | Info | Supply chain and packaging: no signed installer; native binaries are not verified at run time; Firestore advisory in the dependency tree. | Known limitation. This is an experimental build, not a distributed release. |
| F21 | Info | Web card links are opened with only a scheme check. | Known limitation. |

Test results at the release candidate are in `docs/TESTING.md`.
