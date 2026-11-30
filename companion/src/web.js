// Optional cloud web retrieval: Gemini Developer API through Firebase AI Logic with Google Search grounding.
// Only runs when the user ticked "Cloud search" for the current meeting AND the helper's policy approved the query.
// Sends the short query only: never the transcript, files or screenshots.
import { getAI, getGenerativeModel, GoogleAIBackend, InferenceMode } from 'firebase/ai';
import { initializeApp } from 'firebase/app';
import { initializeAppCheck, ReCaptchaEnterpriseProvider } from 'firebase/app-check';

let appCheck = null, cloudAi = null;

// Lazy: no reCAPTCHA or App Check traffic at all until cloud search is actually used.
// Returns the AI instance to use for the cloud search. @firebase/ai reads the App Check provider ONCE, when the AI
// instance is created, and the on-device classifier's instance exists long before App Check is set up, so it would
// send no App Check token (HTTP 401 "Firebase App Check token is invalid" under enforcement). The cloud search
// therefore gets its own Firebase app with App Check initialized FIRST, and its AI instance is created after that.
export async function ensureAppCheck(app, cfg) {
  if (cloudAi) return cloudAi;
  const siteKey = cfg && (cfg.recaptchaEnterpriseSiteKey || cfg.appCheckSiteKey);
  if (!siteKey) throw new Error('App Check is not configured: add "recaptchaEnterpriseSiteKey" to firebase-config.local.json');
  // localhost development uses the App Check DEBUG PROVIDER, not reCAPTCHA: Firebase warns against adding
  // localhost to the reCAPTCHA allowed domains. "appCheckDebug": true makes the SDK generate a debug token and
  // print it in this page's console (register it under App Check > Manage debug tokens); "appCheckDebug": "<token>"
  // reuses a token already registered. The token lives only in the gitignored local config and the browser.
  if (cfg.appCheckDebug === true || (typeof cfg.appCheckDebug === 'string' && cfg.appCheckDebug.length > 0)) self.FIREBASE_APPCHECK_DEBUG_TOKEN = cfg.appCheckDebug;
  else if (/^(localhost|127\.0\.0\.1|\[::1\])$/.test(location.hostname)) throw new Error('On localhost App Check needs the debug provider: set "appCheckDebug" in firebase-config.local.json (do not add localhost to reCAPTCHA)');
  const cloudApp = initializeApp(app.options, 'watchdog-cloud-search');
  appCheck = initializeAppCheck(cloudApp, { provider: new ReCaptchaEnterpriseProvider(siteKey), isTokenAutoRefreshEnabled: true });
  cloudAi = getAI(cloudApp, { backend: new GoogleAIBackend() });
  return cloudAi;
}

export function extractGrounding(response) {
  const cand = (response.candidates || [])[0] || {};
  const gm = cand.groundingMetadata || {};
  const sources = (gm.groundingChunks || [])
    .map((c) => c && c.web)
    .filter((w) => w && typeof w.uri === 'string' && w.uri.startsWith('https://'))
    .map((w) => ({ title: String(w.title || w.domain || w.uri).slice(0, 120), uri: w.uri }));
  const supports = (gm.groundingSupports || []).length;
  return {
    sources,
    grounded: sources.length > 0 && supports > 0,
    searchEntryPointHtml: gm.searchEntryPoint && gm.searchEntryPoint.renderedContent ? gm.searchEntryPoint.renderedContent : '',
    queries: gm.webSearchQueries || [],
  };
}

// getModel is injectable for tests (default: the Firebase AI Logic SDK). The model name is whatever the user typed:
// nothing here assumes it exists or supports Google Search grounding; an API error surfaces as a failed search.
export async function runWebSearch(ai, query, modelName, getModel = getGenerativeModel) {
  if (!modelName) throw new Error('no web model configured');
  const model = getModel(ai, {
    mode: InferenceMode.ONLY_IN_CLOUD,
    inCloudParams: { model: modelName, tools: [{ googleSearch: {} }] },
  });
  const prompt = `Answer in at most three short sentences, for someone in a meeting. Question: ${query}`;
  const t0 = performance.now();
  const result = await model.generateContent(prompt);
  const ms = Math.round(performance.now() - t0);
  const g = extractGrounding(result.response);
  return { query, answer: result.response.text() || '', ms, model: modelName, ...g };
}

// Google requires the Search suggestions (searchEntryPoint) to be shown with grounded results.
// They go in a shadow root, as the SDK documentation recommends, so their styles stay contained.
export function renderWeb(container, r) {
  container.innerHTML = '';
  const card = document.createElement('div');
  card.className = 'webcard';
  const head = document.createElement('div');
  head.className = 'tag ' + (r.grounded ? 'ok' : 'warn');
  head.textContent = `Cloud web result (${r.model}, ${r.ms} ms) - ` + (r.grounded ? `grounded in ${r.sources.length} source(s)` : 'NOT verified by grounding');
  const q = document.createElement('div'); q.className = 'q'; q.textContent = 'Query: ' + r.query;
  const a = document.createElement('p'); a.textContent = r.answer;
  const ul = document.createElement('ul');
  for (const s of r.sources) {
    const li = document.createElement('li'); const link = document.createElement('a');
    link.href = s.uri; link.textContent = s.title; link.target = '_blank'; link.rel = 'noopener noreferrer';
    li.append(link); ul.append(li);
  }
  card.append(head, q, a, ul);
  if (r.searchEntryPointHtml) {
    const host = document.createElement('div');
    const root = host.attachShadow({ mode: 'open' });
    root.innerHTML = r.searchEntryPointHtml;
    // Search suggestion chips must open in a new tab: navigating this tab would unload the companion (and its pairing).
    root.querySelectorAll('a[href]').forEach((el) => { el.target = '_blank'; el.rel = 'noopener noreferrer'; });
    card.append(host);
  }
  container.append(card);
}
