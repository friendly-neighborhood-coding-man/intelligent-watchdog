# Public-release audit of the repository and its Git history (Nov 30, 2026)

**Result:** no credentials, tokens, keys, recordings, transcripts, personal documents or local configuration files are tracked in any commit on any local or remote branch. One item needs the owner's decision before publishing: **commit author metadata contains a personal email address.**

## Scope and method

- **Refs:** all 11 local branches and 5 remote-tracking branches, 48 commits, and 91 distinct paths that ever existed (`git rev-list --all --objects`).
- **Path check:** every path ever tracked was matched against audio and video, image, binary, key, `.env`, `*.local.json`, token, secret, credential, transcript, `Meeting notes`, `WatchdogPrivate`, OneDrive, `.work/`, `demo-files/` and recording patterns. There were **0 matches**.
- **Content check:** `git grep` was run over every commit for these patterns. There were **0 hits** for each:
  - Google API keys (`AIza...`)
  - OAuth client secrets (`GOCSPX-...`)
  - Google access and refresh tokens (`ya29.`, `1//0`)
  - private keys
  - Groq, Anthropic, OpenAI and GitHub tokens
  - reCAPTCHA site keys (`6L...`)
  - Firebase app ids
  - OAuth client ids
  - personal email addresses
  - the owner's user-profile path
- **UUID-shaped strings:** the only hits for App Check debug token shapes are Windows COM interface GUIDs in `clcx.ps1` (MMDevice and WASAPI interfaces), which are public constants.
- **Working tree:** `git status --ignored` lists only the ignored local files:
  - `companion/firebase-config.local.json`
  - `companion/node_modules/`, `companion/dist/`
  - `demo-files/`
  - `tests/.work/`
  - `clcx-backup.ps1`

  None of these is tracked.
- **`.gitignore`** covers the local configs (`firebase-config.local.json`, `google-oauth.local.json`, `demo/google-mock.local.json`), `.env*`, audio (`*.wav`, `*.f32`), images, `meetings/`, `Meeting notes/`, `transcript.txt`, logs, dlls, build output and test scratch.
- **Runtime data** lives outside the repository: `%LOCALAPPDATA%\clcx\` (settings, index, DPAPI token, logs) and `D:\AI\WatchdogPrivate\Transcripts`.

## Findings that need a decision

| # | Finding | Where | Recommendation |
|---|---|---|---|
| R1 | **Commit author email.** Commits authored on the PC use the owner's personal Gmail address in the author and committer fields. GitHub shows these to anyone who views the public history. | All local commits, including the whole `release/hackathon-rc` branch. Commits made through GitHub use the noreply address. | Before publishing, choose one: (a) accept it; (b) publish a fresh history, for example a single squashed commit on a new orphan branch made with the noreply address `132266321+friendly-neighborhood-coding-man@users.noreply.github.com`; or (c) rewrite authorship with `git filter-repo --mailmap`. Option (b) loses the commit-by-commit history that `DISCLOSURE.md` cites. If you choose it, keep the commit list in `DISCLOSURE.md` as the record. |
| R2 | A local-only backup branch, `backup/v0.2-pre-redaction` (commit `20c52c2`), mentions the owner's redirected Documents folder path in a report line. | Not on GitHub. | Don't push that branch. Push only `release/hackathon-rc`. |
| R3 | The repository's default branch `main` and the pushed feature branches don't contain the release candidate. | GitHub | Push `release/hackathon-rc` and either make it the default branch or merge it into `main` (the owner's call; nothing was pushed or merged). |
| R4 | `clcx.ps1` contains the owner's personal writing instruction for the Ctrl+Alt+C helper (an essay-style rewriting prompt). It is not secret, but it is unrelated to the entry. | `clcx.ps1` line 24 (`$Instruction`) | Optional: replace it with a neutral instruction before publishing. It was left unchanged here because of the feature freeze. |

## Folder permissions on this PC (independent audit F7, inspected read-only)

`D:\supporter` and `D:\AI\WatchdogPrivate` inherit **Authenticated Users: Modify** from the drive root. On this single-user PC that has no effect. On a shared PC, another account could read transcripts or change the script that runs at sign-in. This is documented as a known limitation and was not changed (feature freeze). Mitigation for shared PCs: keep the repository and transcripts under the user profile, or remove inherited access with `icacls`.
