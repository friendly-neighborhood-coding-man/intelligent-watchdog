# Third-party components

Meeting Supporter Trial V0.1 uses or adapts the following. Nothing here is vendored except where noted; npm packages are installed by `npm ci` in `companion/` and bundled into `companion/dist/` (not committed). `esbuild` writes the bundled packages' license texts to `companion/dist/companion.js.LEGAL.txt`.

| Component | Version | License | How it is used |
|---|---|---|---|
| [promptme-ai](https://github.com/larsbaunwall/promptme-ai) by Lars Baunwall | main branch, Nov 2026 | Apache-2.0 | **Adapted code** in `companion/src/align.js`: Double Metaphone token normalisation with ASR overrides, word-level banded Levenshtein, inverted token index for candidate windows, locality-weighted scoring, stutter/phantom-token cleanup, and the lerp scrolling idea in `companion/src/teleprompter.js`. Changes are described in the file header. |
| [Firebase JavaScript SDK](https://github.com/firebase/firebase-js-sdk) (`firebase`, `@firebase/ai`, `@firebase/app-check`) | 13.4.0 (`@firebase/ai` 3.1.0) | Apache-2.0 | On-device intent classification (`InferenceMode.ONLY_ON_DEVICE`) and optional cloud search (`ONLY_IN_CLOUD` + Google Search grounding), App Check. |
| [double-metaphone](https://github.com/words/double-metaphone) by Titus Wormer | 2.0.1 | MIT | Phonetic keys for teleprompter matching. |
| [whisper.cpp](https://github.com/ggml-org/whisper.cpp) (inside FFmpeg's `whisper` filter) | FFmpeg 9.1 build | MIT | Local speech recognition. Not bundled: uses the operator's FFmpeg. |
| Whisper `ggml-base.en.bin` model (OpenAI Whisper weights converted by ggml) | from `huggingface.co/ggerganov/whisper.cpp` | MIT | Downloaded by the operator to `D:\AI\models\whisper\`; SHA-256 `a03779c86df3323075f5e796cb2ce5029f00ec8869eee3fdfb897afe36c6d002`, SHA-1 `137c40403d78fd54d454da0f9bd998f78703390c` (matches whisper.cpp `models/README.md`). Not committed. |
| [esbuild](https://github.com/evanw/esbuild) | 0.28.2 | MIT | Build tool (dev only). |
| [playwright-core](https://github.com/microsoft/playwright) | 1.65.1 | Apache-2.0 | Browser tests (dev only). Uses the installed Chrome. |
| Gemini Nano (Chrome built-in model) | managed by Chrome | Google terms | Runs on device through Chrome's Prompt API; downloaded by Chrome into the companion's Chrome profile. |

The [Voice-Activated Teleprompter](https://github.com/pattespatte/voice-activated-teleprompter) (MIT) was reviewed as an alternative reference; no code from it is used.

## promptme-ai notice

The upstream repository has no NOTICE file and no copyright line beyond the license; its full license text is in `licenses/Apache-2.0-promptme-ai.txt`.

```
promptme-ai, copyright Lars Baunwall and contributors

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
```
