// Meeting Supporter companion: real on-device intent classification through Firebase AI Logic,
// plus optional, opt-in cloud web search with Google Search grounding.
// Served only by the Windows helper on http://localhost:<port>/ (loopback). See ../README.md.
import { initializeApp } from 'firebase/app';
import { getAI, getGenerativeModel, GoogleAIBackend, InferenceMode, InferenceSource } from 'firebase/ai';
import { intentSchema, toJsonSchema, SYSTEM_PROMPT, buildPrompt, parseIntent, onDeviceApiPresent } from './classifier.js';
import { renderWeb, runWebSearch, ensureAppCheck } from './web.js';
import { needsOnDeviceInference } from './preflight.js';

const $ = (id) => document.getElementById(id);
const state = { token: null, after: 0, model: null, ai: null, app: null, running: false, stats: [], initMs: -1, cloudEnabled: false, config: null, preflightSkipped: 0 };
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

async function api(path, body, { timeoutMs = 10000 } = {}) {
  const ctl = new AbortController();
  const t = setTimeout(() => ctl.abort(), timeoutMs);
  try {
    const res = await fetch(path, {
      method: body === undefined ? 'GET' : 'POST',
      headers: { 'Content-Type': 'application/json', ...(state.token ? { Authorization: 'Bearer ' + state.token } : {}) },
      body: body === undefined ? undefined : JSON.stringify(body),
      signal: ctl.signal,
      cache: 'no-store',
    });
    const data = await res.json().catch(() => ({}));
    if (!res.ok) throw Object.assign(new Error(data.error || res.statusText), { status: res.status });
    return data;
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

// Requires the user's click (Chrome only starts a model download from a user gesture).
async function start() {
  $('start').disabled = true;
  try {
    // 1. Pair with the Windows helper. The token stays in memory only.
    const code = $('code').value.trim();
    if (!state.token) {
      const r = await api('/api/pair', { code });
      state.token = r.token;
      $('code').value = '';
      setBadge('bridge', 'paired', 'ok');
      log('Paired with Meeting Supporter.');
    }
    // 2. Firebase app + AI Logic. Config is read at runtime from the gitignored local file.
    if (!state.app) {
      const res = await fetch('/firebase-config.json', { cache: 'no-store' });
      if (!res.ok) throw new Error('companion/firebase-config.local.json is missing');
      const cfg = await res.json();
      state.config = cfg.firebaseConfig || cfg;
      state.app = initializeApp(state.config);
      state.ai = getAI(state.app, { backend: new GoogleAIBackend() });
    }
    // 3. Privacy guard, before any model object exists.
    const before = await refreshAvailability();
    if (before === 'no-api' || before === 'unavailable' || before.startsWith('error')) {
      await status('ON_DEVICE_UNAVAILABLE', 'LanguageModel availability: ' + before);
      log('ON_DEVICE_UNAVAILABLE (' + before + '). Nothing is sent to the cloud; the helper uses its rules fallback.', 'bad');
      $('start').disabled = false;
      runLoop(false);
      return;
    }
    state.model = getGenerativeModel(state.ai, {
      mode: InferenceMode.ONLY_ON_DEVICE,   // never PREFER_ON_DEVICE: that may fall back to the cloud
      onDeviceParams: { createOptions: CREATE_OPTIONS, promptOptions: { responseConstraint: toJsonSchema(intentSchema) } },
    });
    await status('initializing');
    const t0 = performance.now();
    let lastPct = -1;
    await state.model.initializeDeviceModel((p) => {
      const pct = Math.round(p * 100);
      if (pct === lastPct) return;   // Chrome reports progress many times per percent
      lastPct = pct;
      setBadge('ondevice', 'downloading ' + pct + '%', 'warn');
      if (pct % 5 === 0) status('downloading', pct + '%');
    });
    let a = await refreshAvailability();
    while (a === 'downloadable' || a === 'downloading') { await new Promise((r) => setTimeout(r, 2000)); a = await refreshAvailability(); }
    if (a !== 'available') throw new Error('model availability after init: ' + a);
    // Warm-up call: the first prompt loads the model into memory.
    const w0 = performance.now();
    const warm = await classify({ id: 0, speaker: 'Them', text: 'Good morning, everyone.', context: '' }, 120000);   // first load into memory can be slow
    state.initMs = Math.round(performance.now() - t0);
    log(`On-device model ready (init ${state.initMs} ms, warm-up ${Math.round(performance.now() - w0)} ms, "${warm.action}").`, 'ok');
    await status('on_device_ready', 'Gemini Nano via Firebase AI Logic', state.initMs);
    runLoop(true);
  } catch (e) {
    log('Start failed: ' + e.message, 'bad');
    if (e.status === 401) { state.token = null; setBadge('bridge', 'not paired', 'bad'); }
    else await status('ON_DEVICE_UNAVAILABLE', e.message);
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
      if (!needsOnDeviceInference(ev.text)) {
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
      const label = `#${ev.id} ${c.action}${c.ok ? '' : ' (malformed)'} in ${c.ms} ms -> ${d.allowed ? 'allowed' : 'held back: ' + d.reason}`;
      log(label, d.allowed ? 'ok' : c.action === 'NO_ACTION' ? 'quiet' : 'warn');
      if (d.allowed && d.action === 'WEB_SEARCH' && state.cloudEnabled) webSearch(ev.id, d.query);
    }
  }
}

async function webSearch(eventId, query) {
  try {
    await ensureAppCheck(state.app, state.config);
    log('Cloud web search (Gemini + Google Search): "' + query + '"', 'warn');
    const r = await runWebSearch(state.ai, query, $('webmodel').value.trim());
    renderWeb($('web'), r);
    await api('/api/web-result', { eventId, query, answer: r.answer.slice(0, 600), grounded: r.grounded, sources: r.sources.slice(0, 5) });
  } catch (e) { log('Web search failed: ' + e.message, 'bad'); }
}

window.addEventListener('DOMContentLoaded', async () => {
  $('start').addEventListener('click', start);
  $('code').addEventListener('keydown', (e) => { if (e.key === 'Enter') start(); });
  $('webmodel').value = localStorage.getItem('webModel') || 'gemini-3.6-flash';
  $('webmodel').addEventListener('change', () => localStorage.setItem('webModel', $('webmodel').value.trim()));
  try { await api('/api/health'); setBadge('bridge', 'not paired', 'warn'); } catch { setBadge('bridge', 'helper unreachable', 'bad'); }
  await refreshAvailability();
  window.__companion = { state, classify, availability };   // for manual debugging in DevTools
});
