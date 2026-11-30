# Remaining manual actions, in order

Deadline: **Dec 1, 2026, 07:00 KST** (Nov 30, 2:00 PM PT). Everything below needs you. Nothing has been pushed, published or submitted.

1. **Cloud search smoke test** [2 min]: [OPERATOR_CHECKLIST.md](OPERATOR_CHECKLIST.md) part B, step 1. Paste the PASS/FAIL lines in the thread.
2. **Load the new build** [3 min]:
   1. Run `pwsh -File D:\supporter\trial.ps1 -ScreenCapture on -Restart`.
   2. Reload the companion tab with Ctrl+R and pair again.
   3. Wait for **On-device AI**.
3. **Optional live Google** [10 min]: operator checklist part C. Skip it if it gets stuck; the video then uses the MOCK server.
4. **Record the video** [30 min]: follow [DEMO_SCRIPT.md](DEMO_SCRIPT.md). Upload it to YouTube as **Public**.
5. **Commit authorship** [2 min]: decide whether your personal email may appear in the public history ([RELEASE_AUDIT.md](RELEASE_AUDIT.md), R1).
6. **Publish** [5 min]:
   1. Run `git -C D:\supporter push -u origin release/hackathon-rc`.
   2. Make that branch the default branch, or merge it into `main`.
   3. Set the repository to **Public**.
   4. Check that the About sidebar shows **Apache-2.0**.
   5. Optionally attach `release\IntelligentWatchdog-1.0.0-hackathon.zip` to a GitHub release.
7. **Devpost** [15 min]: paste from [DEVPOST_SUBMISSION.md](DEVPOST_SUBMISSION.md). Choose platform **Web (Chrome)**, add the repository and YouTube links, and update the live-validation lines with your results from steps 1 and 3.
8. **Submit** before 07:00 KST. Push no code after that.
9. **Clean-up:**
   - Delete `client_secret_*.json` from `D:\Downloads`.
   - After the video, run `trial.ps1 -ScreenCapture off -Restart`.
