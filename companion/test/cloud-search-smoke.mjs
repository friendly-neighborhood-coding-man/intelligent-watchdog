// LIVE smoke test for the cloud-search path: Firebase App Check (debug provider) + Firebase AI Logic in ONLY_IN_CLOUD
// mode with Google Search grounding, using ONE synthetic query. It does not need the helper, pairing or Gemini Nano.
// It makes one real request to the Gemini Developer API (free tier). It never prints a token.
//
// Needs the registered App Check debug token, from either:
//   $env:WATCHDOG_APPCHECK_DEBUG_TOKEN = '<token>'     (in your own terminal; not saved anywhere)
//   or "appCheckDebug": "<token>" in companion/firebase-config.local.json (gitignored)
// Run:  cd companion; node test/cloud-search-smoke.mjs [model]      (default model: gemini-3.8-flash)
import { readFileSync } from 'node:fs';
import { initializeApp, deleteApp } from 'firebase/app';
import { initializeAppCheck, CustomProvider, getToken } from 'firebase/app-check';
import { getAI, getGenerativeModel, GoogleAIBackend, InferenceMode } from 'firebase/ai';

const model = process.argv[2] || 'gemini-3.8-flash';
const QUERY = 'What is the boiling point of water at sea level in degrees Celsius?';   // synthetic, public fact
const raw = JSON.parse(readFileSync(new URL('../firebase-config.local.json', import.meta.url), 'utf8'));
const cfg = raw.firebaseConfig || raw;
const firebaseOptions = { apiKey: cfg.apiKey, authDomain: cfg.authDomain, projectId: cfg.projectId, appId: cfg.appId, messagingSenderId: cfg.messagingSenderId };
const debugToken = process.env.WATCHDOG_APPCHECK_DEBUG_TOKEN || (typeof raw.appCheckDebug === 'string' ? raw.appCheckDebug : '');
const secrets = [debugToken, cfg.apiKey].filter(Boolean);
const scrub = (s) => secrets.reduce((t, x) => t.split(x).join('<redacted>'), String(s)).replace(/eyJ[\w-]+\.[\w-]+\.[\w-]+/g, '<jwt>');
const out = (t) => process.stdout.write(scrub(t) + '\n');
const line = (ok, name, detail = '') => out(`${ok ? 'PASS' : 'FAIL'}  ${name}${detail ? '  ' + detail : ''}`);
// The SDK prints the debug token in debug mode (asynchronously); console.log stays filtered for the whole run so no
// token ever reaches the terminal or a log. This script's own output goes through process.stdout and scrub().
const origLog = console.log;
console.log = (...a) => { const t = a.join(' '); if (/debug token/i.test(t) || secrets.some((x) => t.includes(x))) return; origLog(...a); };
console.warn = (...a) => out('warn: ' + a.join(' '));

let fails = 0;
const check = (ok, name, detail) => { line(ok, name, detail); if (!ok) fails++; };

// 1. Local config matches the registered Firebase web app (appId "1:<project number>:web:<id>").
const m = /^1:(\d+):web:[0-9a-f]+$/.exec(cfg.appId || '');
check(!!(cfg.apiKey && cfg.projectId && m), 'local config has apiKey, projectId and a web appId');
check(!!m && m[1] === String(cfg.messagingSenderId), 'appId project number matches messagingSenderId (same Firebase project)');
check(!!debugToken, 'registered debug token for App Check supplied (env WATCHDOG_APPCHECK_DEBUG_TOKEN or appCheckDebug string)');
if (!debugToken) { out('Stop: set the registered debug token first (see the header of this file).'); process.exit(2); }

// 2. Root-cause check: an AI instance created BEFORE App Check is initialized never gets App Check.
//    (@firebase/ai reads the App Check provider once, in the AI service constructor.)
globalThis.self = globalThis;
globalThis.FIREBASE_APPCHECK_DEBUG_TOKEN = debugToken;   // debug provider is set up before initializeAppCheck
const early = initializeApp(firebaseOptions, 'order-check');
const earlyAi = getAI(early, { backend: new GoogleAIBackend() });
initializeAppCheck(early, { provider: new CustomProvider({ getToken: async () => { throw new Error('debug mode only'); } }), isTokenAutoRefreshEnabled: false });
line(earlyAi.appCheck === null, 'order check: getAI() before initializeAppCheck() leaves the AI instance WITHOUT App Check', earlyAi.appCheck === null ? '(this is what the companion did: requests carry no X-Firebase-AppCheck header -> 401)' : '');
await deleteApp(early);

// 3. Correct order: App Check first, then getAI on that app.
const app = initializeApp(firebaseOptions, 'smoke');
const appCheck = initializeAppCheck(app, { provider: new CustomProvider({ getToken: async () => { throw new Error('debug mode only'); } }), isTokenAutoRefreshEnabled: false });
const ai = getAI(app, { backend: new GoogleAIBackend() });
check(ai.appCheck !== null, 'getAI() after initializeAppCheck(): AI instance has App Check');

// 4. Debug token exchange, force-refreshed through the official SDK.
let t = null, xErr = null;
try { t = await getToken(appCheck, true); } catch (e) { xErr = e; }
const exchanged = !!(t && t.token && !t.error);
check(exchanged, 'debug token exchange (getToken(appCheck, forceRefresh=true))', exchanged ? `App Check token obtained (${t.token.length} chars)`
  : `error: ${xErr ? xErr.message : t && t.error ? t.error.message : 'no token'}` + (/403/.test(String(xErr && xErr.message)) ? ' -> the debug token is not registered for THIS web app (App Check > Apps > this app > Manage debug tokens), or the API key blocks the App Check API' : ''));

// 5. The AI Logic request carries the App Check token; report only presence and status.
const realFetch = globalThis.fetch;
let seen = null;
globalThis.fetch = async (url, init = {}) => {
  const u = String(url);
  const h = new Headers(init.headers || {});
  if (/googleapis\.com\/.*:generateContent/.test(u)) {
    seen = { host: new URL(u).host, appCheckHeader: h.has('X-Firebase-AppCheck'), apiKeyHeader: h.has('x-goog-api-key') };
    h.set('Referer', 'http://localhost:47613/');   // same as the companion page, for referrer-restricted API keys
    init = { ...init, headers: h };
  }
  const r = await realFetch(url, init);
  if (seen && !seen.status) seen.status = r.status;
  return r;
};
let answer = '', err = null, grounded = false, usage = null, srcs = [], queries = 0;
try {
  const gm = getGenerativeModel(ai, { mode: InferenceMode.ONLY_IN_CLOUD, inCloudParams: { model, tools: [{ googleSearch: {} }] } });
  const res = await gm.generateContent('Answer in one short sentence, citing sources: ' + QUERY);
  answer = res.response.text() || '';
  const gmd = (res.response.candidates || [])[0]?.groundingMetadata || {};
  grounded = (gmd.groundingChunks || []).length > 0;
  srcs = (gmd.groundingChunks || []).map((c) => c && c.web && c.web.uri ? (c.web.domain || new URL(c.web.uri).host) : null).filter(Boolean);
  queries = (gmd.webSearchQueries || []).length;
  usage = res.response.usageMetadata || null;
} catch (e) { err = e; }
globalThis.fetch = realFetch;
check(!!seen && seen.appCheckHeader, 'AI Logic request carries X-Firebase-AppCheck', seen ? `host ${seen.host}, HTTP ${seen.status}` : 'no request was made');
check(!err && answer.length > 0, `cloud generateContent with Google Search grounding (model ${model})`, err ? `error: ${err.message}` : `answer: "${answer.slice(0, 120)}"`);
if (!err) check(grounded, 'Google Search grounding returned source metadata', `${srcs.length} source(s)${srcs.length ? ': ' + [...new Set(srcs)].slice(0, 4).join(', ') : ''}; ${queries} search quer${queries === 1 ? 'y' : 'ies'}`);
if (usage) out(`info  token usage: prompt ${usage.promptTokenCount ?? '?'}, output ${usage.candidatesTokenCount ?? '?'}, total ${usage.totalTokenCount ?? '?'}${usage.toolUsePromptTokenCount ? ', tool ' + usage.toolUsePromptTokenCount : ''}`);
out(`info  generation requests made: ${seen ? 1 : 0}`);
await deleteApp(app);
out(fails === 0 ? 'cloud-search smoke: PASS' : `cloud-search smoke: ${fails} check(s) failed`);
process.exit(fails === 0 ? 0 : 1);
