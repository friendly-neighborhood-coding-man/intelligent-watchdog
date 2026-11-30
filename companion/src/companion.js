// Meeting Supporter companion: real on-device intent classification through Firebase AI Logic,
// plus optional, opt-in cloud web search with Google Search grounding.
// Served only by the Windows helper on http://localhost:<port>/ (loopback). See ../README.md.
import { initializeApp } from 'firebase/app';
import { getAI, getGenerativeModel, GoogleAIBackend, InferenceMode, InferenceSource } from 'firebase/ai';
import { intentSchema, toJsonSchema, SYSTEM_PROMPT, buildPrompt, parseIntent, onDeviceApiPresent } from './classifier.js';
import { renderWeb, runWebSearch, ensureAppCheck } from './web.js';
import { installNetGuard, withCloudSearch, NEVER_CLOUD_MODEL } from './netguard.js';
import { needsOnDeviceInference } from './preflight.js';

// V0.2 preflight is on in every normal build. Benchmarks build a V0.1-equivalent bundle with
// --define:__WD_PREFLIGHT__=false (tests/benchmark.ps1); the loaded variant is reported in diag().
// eslint-disable-next-line no-undef
const PREFLIGHT = typeof __WD_PREFLIGHT__ === 'undefined' ? true : __WD_PREFLIGHT__;

const $ = (id) => document.getElementById(id);
const state = { token: null, after: 0, model: null, ai: null, app: null, running: false, stats: [], initMs: -1, cloudEnabled: false, config: null, preflightSkipped: 0,
  // Startup diagnostics: which stage is running, how long each took, and how it failed. No tokens or meeting text.
  phase: 'idle', stage: '', stages: [], failure: null };
const CREATE_OPTIONS = {
  expectedInputs: [{ type: 'text', languages: ['en'] }],
  expectedOutputs: [{ type: 'text', languages: ['en'] }],
  initialPrompts: [{ role: 'system', content: [{ type: 'text', value: SYSTEM_PROMPT }] }],
};

function log(msg, cls = '') {
  const li = document.createElement('li');
  li.textContent = new Date().toLocaleTimeString() + '  ' + msg;
  if (cls) li.className = cls;
  $('log').prepend(li);
  while ($('log').children.length > 60) $('log').lastChild.remove();
}

function setBadge(id, text, cls) { const b = $(id); b.textContent = text; b.className = 'badge ' + (cls || ''); }

// Every bridge call has a timeout, and every failure says which request failed and how. The original version
// called abort() without a reason, which surfaced as the bare "signal is aborted without reason".
async function api(path, body, { timeoutMs = 15000 } = {}) {
  const ctl = new AbortController();
  const what = (body === undefined ? 'GET ' : 'POST ') + path.split('?')[0];   // never the body: it may carry the code
  const timeout = Object.assign(new Error('no response from the Windows helper within ' + timeoutMs + ' ms (' + what + ')'), { kind: 'bridge_timeout' });
  const t = setTimeout(() => ctl.abort(timeout), timeoutMs);
  try {
    const res = await fetch(path, {
      method: body === undefined ? 'GET' : 'POST',
      headers: { 'Content-Type': 'application/json', ...(state.token ? { Authorization: 'Bearer ' + state.token } : {}) },
      body: body === undefined ? undefined : JSON.stringify(body),
      signal: ctl.signal,
      cache: 'no-store',
    });
    const data = await res.json().catch(() => ({}));
    if (!res.ok) throw Object.assign(new Error('helper answered HTTP ' + res.status + ' (' + what + '): ' + (data.error || res.statusText)), { status: res.status, kind: 'bridge_http_' + res.status });
    return data;
  } catch (e) {
    if (e && e.kind) throw e;
    if (ctl.signal.aborted) throw timeout;
    throw Object.assign(new Error('Windows helper unreachable (' + what + '): ' + (e && e.message)), { kind: 'bridge_unreachable' });
  } finally { clearTimeout(t); }
}

const status = (classifier, detail = '', initMs) => api('/api/status', { classifier, detail: String(detail).slice(0, 280), ...(initMs >= 0 ? { initMs } : {}) }).catch(() => {});

async function availability() {
  if (!onDeviceApiPresent(self)) return 'no-api';
  try { return await self.LanguageModel.availability(CREATE_OPTIONS); } catch (e) { return 'error: ' + e.message; }
}

async function refreshAvailability() {
  const a = await availability();
  const ok = a === 'available';
  setBadge('ondevice', a === 'no-api' ? 'Prompt API missing' : a, ok ? 'ok' : a === 'downloadable' || a === 'downloading' ? 'warn' : 'bad');
  return a;
}

// Startup runs in named stages. Each one is timed and logged; the first failure stops startup and is classified:
//   bridge_timeout / bridge_unreachable / bridge_http_NNN : the Windows helper did not answer (not a model problem)
//   on_device_unavailable / on_device_error / model_timeout : Gemini Nano itself
const MODEL_STAGES = new Set(['availability', 'create-model', 'initialize', 'download', 'warm-up']);
async function stage(name, fn) {
  state.stage = name;
  const t0 = performance.now();
  try {
    const r = await fn();
    state.stages.push({ stage: name, ms: Math.round(performance.now() - t0), ok: true });
    return r;
  } catch (e) {
    const ms = Math.round(performance.now() - t0);
    const kind = e.kind || (MODEL_STAGES.has(name) ? (/timed out/.test(e.message) ? 'model_timeout' : 'on_device_error') : 'error');
    state.stages.push({ stage: name, ms, ok: false, kind });
    throw Object.assign(e, { stage: name, kind });
  }
}
function setPhase(p) { state.phase = p; document.body.dataset.companion = p; }

// Requires the user's click (Chrome only starts a model download from a user gesture).
async function start() {
  if (otherActive) { log('Not pairing: another companion tab is already active. Use that tab.', 'warn'); return; }
  $('start').disabled = true;
  setPhase('starting'); state.stages = []; state.failure = null;
  const t0 = performance.now();
  try {
    // 1. Pair with the Windows helper. The token stays in memory only. Pairing gets a long timeout: the code is
    //    single use, so a client-side timeout after the helper accepted it would leave us unable to retry.
    if (!state.token) {
      const code = $('code').value.trim();
      const r = await stage('pair', () => api('/api/pair', { code }, { timeoutMs: 45000 }));
      state.token = r.token;
      $('code').value = '';
      setBadge('bridge', 'paired', 'ok');
      log('Paired with Meeting Supporter.');
    }
    await stage('report-start', () => api('/api/status', { classifier: 'initializing', detail: 'stage pair done' }));
    // 2. Firebase app + AI Logic. Config is read at runtime from the gitignored local file.
    if (!state.app) {
      const cfg = await stage('config', async () => {
        const res = await fetch('/firebase-config.json', { cache: 'no-store' });
        if (!res.ok) throw Object.assign(new Error('companion/firebase-config.local.json is missing (HTTP ' + res.status + ')'), { kind: 'config_missing' });
        return res.json();
      });
      await stage('firebase', async () => {
        state.config = cfg.firebaseConfig || cfg;
        state.app = initializeApp(state.config);
        state.ai = getAI(state.app, { backend: new GoogleAIBackend() });
      });
    }
    // 3. Privacy guard, before any model object exists.
    const before = await stage('availability', () => refreshAvailability());
    if (before === 'no-api' || before === 'unavailable' || before.startsWith('error')) {
      throw Object.assign(new Error('LanguageModel availability: ' + before), { kind: 'on_device_unavailable' });
    }
    await stage('create-model', async () => {
      state.model = getGenerativeModel(state.ai, {
        mode: InferenceMode.ONLY_ON_DEVICE,   // never PREFER_ON_DEVICE: that may fall back to the cloud
        inCloudParams: { model: NEVER_CLOUD_MODEL },   // marks any SDK cloud fallback so the network guard always blocks it
        onDeviceParams: { createOptions: CREATE_OPTIONS, promptOptions: { responseConstraint: toJsonSchema(intentSchema) } },
      });
    });
    let lastPct = -1;
    await stage('initialize', () => state.model.initializeDeviceModel((p) => {
      const pct = Math.round(p * 100);
      if (pct === lastPct) return;   // Chrome reports progress many times per percent
      lastPct = pct;
      setBadge('ondevice', 'downloading ' + pct + '%', 'warn');
      if (pct % 5 === 0) status('downloading', pct + '%');
    }));
    await stage('download', async () => {
      let a = await refreshAvailability();
      while (a === 'downloadable' || a === 'downloading') { await new Promise((r) => setTimeout(r, 2000)); a = await refreshAvailability(); }
      if (a !== 'available') throw new Error('model availability after init: ' + a);
    });
    // Warm-up call: the first prompt loads the model into memory.
    const w0 = performance.now();
    const warm = await stage('warm-up', () => classify({ id: 0, speaker: 'Them', text: 'Good morning, everyone.', context: '' }, 120000));
    state.initMs = Math.round(performance.now() - t0);
    await stage('report-ready', () => api('/api/status', { classifier: 'on_device_ready', detail: 'Gemini Nano via Firebase AI Logic; ' + state.stages.map((s) => s.stage + ' ' + s.ms + 'ms').join(', '), initMs: state.initMs }));
    log(`On-device model ready (init ${state.initMs} ms, warm-up ${Math.round(performance.now() - w0)} ms, "${warm.action}").`, 'ok');
    setPhase('ready');
    runLoop(true);
  } catch (e) {
    state.failure = { stage: e.stage || state.stage, kind: e.kind || 'error', message: String(e.message).slice(0, 300) };
    setPhase('failed');
    log(`Start failed at stage "${state.failure.stage}" [${state.failure.kind}]: ${state.failure.message}`, 'bad');
    if (e.status === 401) { state.token = null; setBadge('bridge', 'not paired', 'bad'); }
    // Only a model-side failure is ON_DEVICE_UNAVAILABLE. A bridge failure is reported as such (if we can reach it).
    const modelSide = ['on_device_unavailable', 'on_device_error', 'model_timeout'].includes(state.failure.kind);
    if (state.token) await status(modelSide ? 'ON_DEVICE_UNAVAILABLE' : 'not_initialized', `stage ${state.failure.stage} failed (${state.failure.kind})`);
    if (state.failure.kind === 'on_device_unavailable') runLoop(false);
    $('start').disabled = false;
  }
}
async function classify(ev, timeoutMs = 20000) {
  if (!onDeviceApiPresent(self)) throw new Error('LanguageModel disappeared');
  const t0 = performance.now();
  const result = await Promise.race([
    state.model.generateContent(buildPrompt(ev)),
    new Promise((_, rej) => setTimeout(() => rej(new Error('on-device inference timed out')), timeoutMs)),
  ]);
  const ms = Math.round(performance.now() - t0);
  // Refuse anything that did not run on this device.
  if (result.response.inferenceSource !== InferenceSource.ON_DEVICE) throw new Error('inference source was ' + result.response.inferenceSource + '; refusing');
  const text = result.response.text();
  const parsed = parseIntent(text);
  state.stats.push(ms); if (state.stats.length > 50) state.stats.shift();
  const sorted = [...state.stats].sort((x, y) => x - y);
  $('latency').textContent = `${sorted.length} calls, median ${sorted[Math.floor(sorted.length / 2)]} ms, last ${ms} ms; ${state.preflightSkipped} local preflight skips`;
  return { ...parsed, raw: text, ms };
}

async function runLoop(onDevice) {
  if (state.running) return;
  state.running = true;
  setBadge('loop', onDevice ? 'listening for transcript events' : 'idle (on-device unavailable)', onDevice ? 'ok' : 'warn');
  while (state.running) {
    let data;
    try { data = await api('/api/events?after=' + state.after, undefined, { timeoutMs: 30000 }); setBadge('bridge', 'connected', 'ok'); }
    catch (e) {
      setBadge('bridge', e.status === 401 ? 'not paired' : 'helper unreachable', 'bad');
      if (e.status === 401) { state.token = null; state.running = false; $('start').disabled = false; return; }
      await new Promise((r) => setTimeout(r, 3000));
      continue;
    }
    state.cloudEnabled = !!data.cloudEnabled;
    setBadge('cloud', data.cloudEnabled ? 'cloud search ON (this meeting)' : 'cloud search off', data.cloudEnabled ? 'warn' : '');
    setBadge('meeting', data.meeting ? 'meeting running' : 'no meeting', data.meeting ? 'ok' : '');
    for (const ev of data.events || []) {
      state.after = Math.max(state.after, ev.id);
      if (!onDevice) continue;
      // Existing Windows policy requires an explicit request cue before any action.
      // For lines without even a possible cue, a Nano call cannot yield an allowed
      // action. Process them as deterministic NO_ACTION without local model inference.
      if (PREFLIGHT && !needsOnDeviceInference(ev.text)) {
        try {
          await api('/api/classification', {
            eventId: ev.id, source: 'rules_fallback', latencyMs: 0,
            result: '{"action":"NO_ACTION","query":""}',
          });
          state.preflightSkipped++;
          log('#' + ev.id + ' NO_ACTION (local preflight, Nano skipped)', 'quiet');
        } catch (e) {
          log('Event ' + ev.id + ': preflight acknowledgement failed (' + e.message + ')', 'bad');
        }
        continue;
      }
      let c;
      try { c = await classify(ev); }
      catch (e) {
        log('Event ' + ev.id + ': ' + e.message, 'bad');
        if (/refusing|disappeared/.test(e.message)) { onDevice = false; await status('ON_DEVICE_UNAVAILABLE', e.message); }
        continue;
      }
      let d;
      try { d = await api('/api/classification', { eventId: ev.id, source: 'on_device', latencyMs: c.ms, result: c.raw }); }
      catch (e) { log('Event ' + ev.id + ': helper refused (' + e.message + ')', 'bad'); continue; }
      const label = `#${ev.id} [${ev.speaker || '?'}] ${c.action}${c.ok ? '' : ' (malformed)'} by Gemini Nano on device in ${c.ms} ms -> ${d.allowed ? 'allowed' : 'held back: ' + d.reason}`;
      log(label, d.allowed ? 'ok' : c.action === 'NO_ACTION' ? 'quiet' : 'warn');
      if (d.allowed && d.action === 'WEB_SEARCH' && state.cloudEnabled) webSearch(ev.id, d.query);
    }
  }
}

async function webSearch(eventId, query) {
  try {
    // Consent and approval are re-checked by the helper at the moment of sending (the user may have unticked
    // Cloud search since the approval). Only then is exactly one call to the chosen model let through.
    await api('/api/web-begin', { eventId, query });
    const cloudAi = await ensureAppCheck(state.app, state.config);   // App Check first, then the cloud AI instance
    log('Cloud web search (Gemini + Google Search): "' + query + '"', 'warn');
    const modelName = $('webmodel').value.trim();
    const r = await withCloudSearch(modelName, () => runWebSearch(cloudAi, query, modelName));
    renderWeb($('web'), r);
    await api('/api/web-result', { eventId, query, answer: r.answer.slice(0, 600), grounded: r.grounded, sources: r.sources.slice(0, 5) });
  } catch (e) {
    log('Web search failed: ' + e.message, 'bad');
    // Tell the helper, so the popup says the search failed instead of showing nothing. No answer, no sources.
    try { await api('/api/web-result', { eventId, query, error: String(e.message || e).slice(0, 160) }); } catch {}
  }
}

installNetGuard(globalThis, (m, c) => log(m, c));   // before any Firebase object exists

// One companion per Chrome profile. A second companion tab that pairs takes the helper's single pairing over (the
// first tab's token stops working) and starts a second Gemini Nano session that competes for memory, which is what
// made the popup flip between ready and offline. A new tab asks the others first and stays passive if one is active.
const tabs = ('BroadcastChannel' in self) ? new BroadcastChannel('watchdog-companion') : null;
let otherActive = false;
if (tabs) tabs.onmessage = (m) => {
  if (m.data === 'who-is-active' && (state.token || state.running)) tabs.postMessage('active');
  if (m.data === 'active' && !state.token) {
    otherActive = true;
    $('start').disabled = true;
    setBadge('bridge', 'another companion tab is active', 'warn');
    log('Another companion tab in this Chrome window is already paired. Use that tab and close this one.', 'warn');
  }
};

window.addEventListener('DOMContentLoaded', async () => {
  if (tabs) tabs.postMessage('who-is-active');
  $('start').addEventListener('click', start);
  $('code').addEventListener('keydown', (e) => { if (e.key === 'Enter') start(); });
  $('webmodel').value = localStorage.getItem('webModel') || 'gemini-3.8-flash';
  $('webmodel').addEventListener('change', () => localStorage.setItem('webModel', $('webmodel').value.trim()));
  try { await api('/api/health'); if (!otherActive) setBadge('bridge', 'not paired', 'warn'); } catch { setBadge('bridge', 'helper unreachable', 'bad'); }
  await refreshAvailability();
  setPhase('idle');
  window.__companion = { state, classify, availability, diag: () => ({ preflight: PREFLIGHT, phase: state.phase, stage: state.stage, stages: state.stages, failure: state.failure, paired: !!state.token }) };   // tests + DevTools; never the token
});
