# Remaining manual actions, in order

Everything else is prepared on the local branch `release/hackathon-rc`. Nothing has been pushed, published or submitted. **Deadline: Nov 30, 2026, 2:00 PM PT = Dec 1, 07:00 KST.** The times in brackets are estimates.

1. **Review the release branch** [10 min]. `git -C D:\supporter log --oneline 0bc2e23..release/hackathon-rc` shows two commits: the security fixes (`70bb3de`) and the submission package. Skim README.md and docs/DISCLOSURE.md, and confirm the one sentence marked **[OWNER]** in DISCLOSURE.md and DEVPOST_SUBMISSION.md: when the clcx text helper was first written.
2. **Live on-device check, required** [10 min]: [OPERATOR_CHECKLIST.md](OPERATOR_CHECKLIST.md) part A. Fill in your Firebase web config and confirm the `by Gemini Nano on device` lines and the file cards.
3. **Optional live cloud search** [10 min]: operator checklist part B (reCAPTCHA key, App Check, debug token, model name). Skip it if it gets stuck; the demo then shows the honest failure note.
4. **Optional live Google** [15 min]: operator checklist part C (APIs, consent screen in Testing with `drive.file`, Desktop client, 3 synthetic files in a test account). Skip it if blocked; the demo then uses the labelled MOCK server.
5. **Record the video** [30 to 45 min]: follow [DEMO_SCRIPT.md](DEMO_SCRIPT.md). Do the dry run first so Gemini Nano is warm and paired, use `-ScreenCapture on` so the popup is visible, keep personal windows and your account email off screen, stay at 3:00 or shorter, and show only what really happened.
6. **Upload to YouTube as Public** [10 min], with English subtitles if needed. Check that the link plays when signed out.
7. **Decide on commit authorship** [5 min]: your personal email address is the author on the local commits ([RELEASE_AUDIT.md](RELEASE_AUDIT.md) R1). Keep it, rewrite it, or publish a fresh squashed history with your GitHub noreply address.
8. **Publish the repository** [10 min]: push **only** `release/hackathon-rc` with `git push -u origin release/hackathon-rc`. Make it the default branch, or merge it into `main`, and set the repository to **Public**. Check that GitHub's About sidebar shows **Apache-2.0** and that the README renders. Don't push `backup/v0.2-pre-redaction` ([RELEASE_AUDIT.md](RELEASE_AUDIT.md) R2).
9. **Fill in Devpost** [20 min]: copy from [DEVPOST_SUBMISSION.md](DEVPOST_SUBMISSION.md). Choose platform **Web (Chrome)**, add the repository URL and the YouTube URL, and update the "Live validation status" lines with your results from steps 2 to 4. Save a draft.
10. **Submit** before the deadline. After that, push no more code: commits made after the deadline are not evaluated.
11. **After the demo** (any time): reset the PC with `pwsh -File D:\supporter\trial.ps1 -Transcriber local -Fixture default -ScreenCapture off -Restart`; run `demo\mock-google.ps1 -Stop` if you used the mock; delete the synthetic transcripts in `D:\AI\WatchdogPrivate\Transcripts` if you don't want them.
