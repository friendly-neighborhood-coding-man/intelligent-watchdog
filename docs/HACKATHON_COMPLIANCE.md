# Compliance with the #BuildHybridAI 2026 official rules

Checked against the official rules at https://firebasehybridaihackathon.devpost.com/rules, read on Nov 30, 2026. **Status:** *met* means the repository already meets the requirement. *Owner* means a manual step remains. *Risk* means a judgement call that the owner should know about.

| Rule (section) | Requirement | Status | Evidence or action |
|---|---|---|---|
| 4. Deadline | Submissions close **Nov 30, 2026, 2:00 PM PT** (Dec 1, 07:00 KST). Commits pushed after that are not evaluated. | **Owner** | Push and submit before the deadline. Don't push code changes afterwards. |
| 6. What to create | A Gen AI app using **Firebase AI Logic**, with supported Firebase products such as App Check. | Met | `companion/src/companion.js` (`getAI`, `getGenerativeModel`, `ONLY_ON_DEVICE`), `companion/src/web.js` (`ONLY_IN_CLOUD`, Google Search grounding, `initializeAppCheck`). |
| 6. Platform | At least one of: Web (Chrome) with Gemini Nano via Firebase AI Logic; Android; iOS. "The build must support Web applications or Chrome extensions." | Met, **Risk** | The AI part is a Chrome web app using Gemini Nano through Firebase AI Logic. It is served on localhost by a Windows helper that captures audio. Judges may see it as a Windows app with a web component. The submission text states this plainly and selects **Web (Chrome)**. |
| 6. App Check | "Firebase AI Logic requires App Check; debug tokens are accepted in submissions." | Met in code, **Owner** for the live run | App Check with reCAPTCHA Enterprise and the debug provider is wired for the cloud path (`web.js`). Its live setup is operator checklist B. The on-device path makes no Firebase backend call. |
| 6. Functionality | Installs and runs consistently on the intended platform, and works as shown in the video and text. | Met, **Owner** for the video | README installation; synthetic reproducible demo; the video must show only what really happened (see `DEMO_SCRIPT.md`). |
| 6. New and existing projects | New, or significantly updated during the period; disclose pre-existing code; summarise what was built during the period. | Met, **Owner** to confirm one fact | `docs/DISCLOSURE.md`, and the section in `DEVPOST_SUBMISSION.md`. The owner must confirm when the clcx text helper was first written. |
| 6. AI coding assistants | Allowed; other pre-existing code must be disclosed. | Met | Disclosed in `docs/DISCLOSURE.md`. |
| 6. Third-party integrations | Must be authorised to use third-party SDKs, APIs and data under their terms. | Met | Open-source licenses are listed in `THIRD_PARTY_NOTICES.md`. Google APIs are used under the owner's own Cloud project. The data is synthetic. |
| 6. Testing access | A working project for judges: website, functioning demo or test build; free and unrestricted until judging ends. Login credentials if private. | Met, **Risk** | There is no hosted build: the app needs Windows, Chrome with Gemini Nano, and the judge's own free Firebase project. Testing instructions with a synthetic, microphone-free demo are in `DEVPOST_SUBMISSION.md`. Judges may judge from the video and text alone (the rules allow this). |
| 6. No secrets or PII | No production API keys, live Google Cloud project secrets, confidential data or PII in the repository, the form or the testing instructions. | Met, **Owner** for one item | No keys, tokens, configs, recordings or transcripts are tracked in any commit (`RELEASE_AUDIT.md`). Templates only. **Owner:** commit author metadata contains your personal email address, so decide before publishing (`RELEASE_AUDIT.md`). |
| 6. Language | The app supports English. All materials are in English or translated. | Met | The UI, docs, demo script and fixtures are English. |
| 6. Ownership and IP | Original work; complies with open-source licenses and builds on them. | Met | Adapted Apache-2.0 code is credited in `NOTICE` and file headers. |
| 6. Repository | GitHub or GitLab; contains all source, assets and instructions; states the value proposition; **demonstrates Firebase AI Logic imported and actually called at runtime**. | Met in the RC, **Owner** to publish | README "How Firebase AI Logic is used" points to the import and call sites. |
| 6. License | Public repository with an open-source license file, detectable in the About section; Apache preferred. | Met in the RC, **Owner** to publish | `LICENSE` (Apache-2.0, standard text so GitHub detects it), `NOTICE`, and `companion/package.json` set to Apache-2.0. The repository must be made **public**. |
| 6. Video | Shows the project working on its platform; 3 minutes or less; **public on YouTube**; English or English subtitles. | **Owner** | `DEMO_SCRIPT.md` targets 2:50 and gives the recording sequence. |
| 6. Content restrictions | No third-party advertising, logos or trademarks implying sponsorship; nothing violating privacy or IP. | **Owner** at recording | Use synthetic data only, keep personal windows and accounts off screen, use no copyrighted music. Product names appear only as factual references. |
| 6. Text description | How Firebase AI Logic is used, features, value proposition. | Met | `DEVPOST_SUBMISSION.md`. |
| 6. Platform selection | Select at least one platform on the form. | **Owner** | Select Web (Chrome). |
| 8. Judging | Technological implementation, design, potential impact, quality of the idea (equal weight). | Addressed | The video and README lead with on-device hybrid inference, a complete user flow, the privacy problem and the policy design. |
| 3. Eligibility | Age, residence, no conflicts of interest. | **Owner** | Confirm for yourself. |

## Owner actions in order

1. Run operator checklist A (required), and B and C if time allows.
2. Record the video following `DEMO_SCRIPT.md` and upload it publicly to YouTube.
3. Decide on commit authorship (`RELEASE_AUDIT.md`), then push `release/hackathon-rc` and make the repository public.
4. Fill in and submit the Devpost form from `DEVPOST_SUBMISSION.md` before Nov 30, 2:00 PM PT.
