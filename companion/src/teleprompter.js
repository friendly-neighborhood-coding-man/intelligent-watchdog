// Teleprompter page: on-device speech recognition (Chrome Web Speech API with processLocally) drives ScriptTracker.
// No cloud speech recognition is ever started. A "simulate" mode feeds typed text for demos and is labelled as such.
import { ScriptTracker } from './align.js';

const $ = (id) => document.getElementById(id);
const SR = self.SpeechRecognition || self.webkitSpeechRecognition;
const SAMPLE = `Good morning everyone and thank you for joining this quarterly review.

Revenue for the third quarter came in slightly above plan, driven by strong renewals in the enterprise segment.

Operating costs were flat compared with the second quarter, although energy prices remain a risk for next year.

We plan to hire twelve engineers in the first half, mostly for the platform team in Lisbon.

Finally, the board approved the new travel policy, which takes effect in January.

Thank you, and let's open the floor for questions.`;

let tracker = null, spans = [], rec = null, listening = false, simTimer = null;
let target = 0, current = 0, raf = null;
const times = [];
let lastWhy = null;          // why the highlight last moved: local, reacquired or manual (for test harnesses)
const nav = [];              // manual navigation (click, arrow keys), so evaluations never mistake it for tracking

function render() {
  const box = $('script');
  box.innerHTML = '';
  spans = [];
  tracker.paragraphs.forEach((p) => {
    const el = document.createElement('p');
    for (let i = p.start; i <= p.end; i++) {
      const s = document.createElement('span');
      s.textContent = tracker.words[i].text;
      s.dataset.i = i;
      spans[i] = s;
      el.append(s, ' ');
    }
    box.append(el);
  });
  update(false);
}

function load(text) {
  tracker = new ScriptTracker(text);
  localStorage.setItem('tpScript', text);
  render();
  $('setup').open = false;
}

// Smooth scroll: ease toward the target line (same idea as promptme-ai's lerp loop).
function frame() {
  const box = $('script');
  const d = target - current;
  if (Math.abs(d) < 0.5) { current = target; box.scrollTop = current; raf = null; return; }
  current += d * 0.12;
  box.scrollTop = current;
  raf = requestAnimationFrame(frame);
}

function update(smooth = true) {
  if (!tracker) return;
  const pos = tracker.pos;
  spans.forEach((s, i) => { s.classList.toggle('done', i < pos); s.classList.toggle('cur', i >= pos && i < pos + 3); });
  const anchor = spans[Math.min(pos, spans.length - 1)];
  if (anchor) {
    const box = $('script');
    target = Math.max(0, anchor.offsetTop - box.offsetTop - box.clientHeight * 0.35);
    if (!smooth) { current = target; box.scrollTop = target; }
    else if (!raf) { current = box.scrollTop; raf = requestAnimationFrame(frame); }
  }
  $('posinfo').textContent = `word ${pos} of ${tracker.words.length}, paragraph ${tracker.paraOf(pos) + 1} of ${tracker.paragraphs.length}`;
}

// isFinal undefined: one complete utterance (simulated speaker). true/false: a recognition result, final or interim.
function feed(text, label, isFinal) {
  if (!tracker || !text.trim()) return null;
  const t0 = performance.now();
  const r = isFinal === undefined ? tracker.feed(text) : tracker.hear(text, isFinal);
  const ms = performance.now() - t0;
  times.push(ms); if (times.length > 100) times.shift();
  $('matchms').textContent = `${ms.toFixed(1)} ms (median ${[...times].sort((a, b) => a - b)[Math.floor(times.length / 2)].toFixed(1)} ms)`;
  $('heard').textContent = `${label}: "${text.slice(-120)}" -> ${r.why}`;
  if (r.moved) { lastWhy = r.why; update(true); }
  return r;
}

async function speechStatus() {
  if (!SR) return 'unsupported';
  if (typeof SR.available !== 'function') return 'no-local-api';
  try { return await SR.available({ langs: ['en-US'], processLocally: true }); } catch (e) { return 'error'; }
}

async function refreshEngine() {
  const s = await speechStatus();
  const ok = s === 'available';
  $('engine').textContent = ok ? 'on-device English ready' : s === 'downloadable' || s === 'downloading' ? 'on-device model not installed' : 'on-device speech unavailable (' + s + ')';
  $('engine').className = 'badge ' + (ok ? 'ok' : s === 'downloadable' || s === 'downloading' ? 'warn' : 'bad');
  $('listen').disabled = !ok || listening;
  $('install').hidden = !(s === 'downloadable' || s === 'downloading');
  return s;
}

function startListening() {
  if (!tracker) load($('input').value || SAMPLE);
  rec = new SR();
  if (!('processLocally' in rec)) { $('engine').textContent = 'refused: this Chrome cannot force local recognition'; return; }
  rec.processLocally = true;      // never the cloud speech service
  rec.lang = 'en-US';
  rec.continuous = true;
  rec.interimResults = true;
  let lastFinalIdx = -1;
  // Chrome ends the session after silence and onend starts a new one, whose results are numbered from 0 again.
  // Without this reset every final result after the first restart was ignored (index <= lastFinalIdx).
  rec.onstart = () => { lastFinalIdx = -1; if (tracker) tracker.endSegment(); };
  rec.onresult = (e) => {
    for (let i = e.resultIndex; i < e.results.length; i++) {
      const res = e.results[i];
      if (res.isFinal) { if (i > lastFinalIdx) { lastFinalIdx = i; feed(res[0].transcript, 'heard', true); } }
      else feed(res[0].transcript, 'hearing', false);
    }
  };
  rec.onerror = (e) => { $('heard').textContent = 'speech error: ' + e.error; };
  rec.onend = () => { if (listening) { try { rec.start(); } catch {} } };   // keep going across pauses; silence never moves the script
  listening = true;
  rec.start();
  $('listen').disabled = true; $('stop').disabled = false;
}

function stopAll() {
  listening = false;
  if (rec) { try { rec.stop(); } catch {} rec = null; }
  if (simTimer) { clearInterval(simTimer); simTimer = null; }
  $('stop').disabled = true; $('simulate').disabled = false;
  refreshEngine();
}

// Simulated speaker: reads the script with a pause, an off-script remark and a skipped paragraph. Labelled SIMULATED.
function simulate() {
  if (!tracker) load($('input').value || SAMPLE);
  tracker.setPosition(0); update(false);
  const plan = [];
  tracker.paragraphs.forEach((p, pi) => {
    if (pi === 2) { plan.push({ say: 'sorry, my camera froze for a second' }); return; }   // skips paragraph 3
    if (pi === 1) plan.push({ pause: 6 });
    const words = tracker.words.slice(p.start, p.end + 1).map((w) => w.text);
    for (let i = 0; i < words.length; i += 3) plan.push({ say: words.slice(i, i + 3).join(' ') });
  });
  let k = 0, wait = 0;
  $('simulate').disabled = true; $('stop').disabled = false;
  simTimer = setInterval(() => {
    if (wait > 0) { wait--; $('heard').textContent = 'SIMULATED: (silence)'; return; }
    const step = plan[k++];
    if (!step) { stopAll(); return; }
    if (step.pause) { wait = step.pause; return; }
    feed(step.say, 'SIMULATED');
  }, 500);
}

window.addEventListener('DOMContentLoaded', () => {
  $('input').value = localStorage.getItem('tpScript') || SAMPLE;
  load($('input').value);
  $('load').onclick = () => load($('input').value);
  $('sample').onclick = () => { $('input').value = SAMPLE; load(SAMPLE); };
  $('listen').onclick = startListening;
  $('stop').onclick = stopAll;
  $('simulate').onclick = simulate;
  $('install').onclick = async () => {
    $('install').disabled = true;
    try { await SR.install({ langs: ['en-US'], processLocally: true }); } catch (e) { $('heard').textContent = 'install failed: ' + e.message; }
    $('install').disabled = false; refreshEngine();
  };
  $('script').addEventListener('click', (e) => { const i = e.target.dataset && e.target.dataset.i; if (i !== undefined) { tracker.setPosition(+i); lastWhy = 'manual'; nav.push({ t: Date.now(), how: 'click', pos: tracker.pos }); update(true); } });
  document.addEventListener('keydown', (e) => {
    if (!tracker || (e.key !== 'ArrowDown' && e.key !== 'ArrowUp') || e.target.tagName === 'TEXTAREA') return;
    e.preventDefault();
    const p = tracker.paraOf(tracker.pos) + (e.key === 'ArrowDown' ? 1 : -1);
    if (p >= 0 && p < tracker.paragraphs.length) { tracker.setPosition(tracker.paragraphs[p].start); lastWhy = 'manual'; nav.push({ t: Date.now(), how: e.key, pos: tracker.pos }); update(true); }
  });
  refreshEngine();
  window.__tp = { feed, update, nav, get tracker() { return tracker; }, get lastWhy() { return lastWhy; } };
});
