// ACOUSTIC teleprompter test: real microphone, real Chrome on-device speech recognition, real ScriptTracker.
// The "speaker" is Windows TTS played through the laptop speakers, so we know exactly when each word was said.
// Usage: node test/tp-acoustic.mjs <port> <profileDir> <wav> <timings.json> <out.json>
import { chromium } from 'playwright-core';
import { readFileSync, writeFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';

const [port, profile, wav, timingsPath, outPath] = process.argv.slice(2);
const utts = JSON.parse(readFileSync(timingsPath, 'utf8').replace(/^\uFEFF/, '')).map((u) => ({ ...u, text: typeof u.text === 'string' ? u.text : u.text.value }));
const origin = `http://localhost:${port}`;
const ctx = await chromium.launchPersistentContext(profile, {
  executablePath: process.env.CHROME || 'C:/Program Files/Google/Chrome/Application/chrome.exe', headless: false, ignoreDefaultArgs: true, viewport: null,
  args: ['--no-first-run', '--no-default-browser-check', '--remote-debugging-pipe', `--user-data-dir=${profile}`, 'about:blank'],
});
await ctx.grantPermissions(['microphone'], { origin });
const page = ctx.pages()[0] || await ctx.newPage();
await page.goto(origin + '/teleprompter.html');
await page.waitForTimeout(1500);
await page.evaluate(() => document.getElementById('sample').click());   // inside the collapsed Script panel
await page.waitForFunction(() => !document.getElementById('listen').disabled, null, { timeout: 15000 });
await page.click('#listen');
await page.evaluate(() => {
  window.__posLog = []; window.__heard = [];
  let last = window.__tp.tracker.pos, lastHeard = '';
  setInterval(() => {
    const p = window.__tp.tracker.pos;
    if (p !== last) { window.__posLog.push({ t: Date.now(), pos: p, para: window.__tp.tracker.paraOf(p) }); last = p; }
    const h = document.getElementById('heard').textContent;
    if (h !== lastHeard) { window.__heard.push({ t: Date.now(), h }); lastHeard = h; }
  }, 20);
});
await page.waitForTimeout(2500);
// Play the speech and note the wall-clock start (printed by the player just before PlaySync).
const ps = spawnSync('powershell.exe', ['-NoProfile', '-Command', `$p = New-Object Media.SoundPlayer '${wav}'; $p.Load(); [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds(); $p.PlaySync()`], { encoding: 'utf8' });
const playStart = Number(ps.stdout.trim().split(/\s+/)[0]);
await page.waitForTimeout(5000);
const data = await page.evaluate(() => ({
  posLog: window.__posLog, heard: window.__heard,
  paragraphs: window.__tp.tracker.paragraphs, words: window.__tp.tracker.words.map((w) => w.text), final: window.__tp.tracker.pos,
}));
await page.click('#stop').catch(() => {});
writeFileSync(outPath.replace(/\.json$/, '-raw.json'), JSON.stringify({ playStart, utts, data }));
await ctx.close();

// Map spoken utterances to script paragraphs: utterance text shares its first words with a paragraph, or is off-script.
const norm = (s) => s.toLowerCase().replace(/[^a-z0-9 ]/g, ' ').split(/\s+/).filter(Boolean);
const paraFor = (u) => { const a = norm(u.text).slice(0, 4).join(' '); return data.paragraphs.findIndex((p) => norm(data.words.slice(p.start, p.end + 1).join(' ')).slice(0, 4).join(' ') === a); };
const lat = []; const perUtt = [];
for (const u of utts) {
  const p = paraFor(u);
  const sStart = playStart + u.startMs, sEnd = playStart + u.endMs;
  const moves = data.posLog.filter((m) => m.t >= sStart && m.t <= sEnd + 3000);
  if (p < 0) { perUtt.push({ text: u.text, kind: 'off-script', moves: moves.length, maxJump: Math.max(0, ...moves.map((m, i) => Math.abs(m.pos - (i ? moves[i - 1].pos : moves[0].pos)))) }); continue; }
  const para = data.paragraphs[p];
  const n = para.end - para.start + 1;
  const reached = [];
  for (let k = 0; k < Math.min(n, u.words.length); k++) {
    const idx = para.start + k;
    const spokenEnd = playStart + u.words[k].endMs;
    const hit = data.posLog.find((m) => m.pos > idx && m.t >= playStart + u.startMs - 500);
    if (hit) { const d = hit.t - spokenEnd; reached.push(d); lat.push(d); }
  }
  perUtt.push({ text: u.text.slice(0, 50), kind: 'script', para: p, words: n, wordsReached: reached.length, medianLagMs: reached.sort((a, b) => a - b)[Math.floor(reached.length / 2)] ?? null });
}
const pause = { from: playStart + utts[0].endMs + 1500, to: playStart + utts[1].startMs - 200 };
const pauseMoves = data.posLog.filter((m) => m.t > pause.from && m.t < pause.to).length;
lat.sort((a, b) => a - b);
const q = (p) => lat.length ? lat[Math.min(lat.length - 1, Math.floor(p * lat.length))] : null;
const result = {
  kind: 'ACOUSTIC (TTS through speakers -> real microphone -> Chrome on-device speech recognition)',
  wordsMeasured: lat.length, lagMs: { p10: q(0.1), median: q(0.5), p90: q(0.9), max: lat.at(-1) ?? null },
  movesDuringSilence: pauseMoves, perUtterance: perUtt, finalPosition: data.final, totalWords: data.words.length,
  reachedLastParagraph: data.posLog.some((m) => m.para === data.paragraphs.length - 1),
  recognized: data.heard.filter((h) => h.h.startsWith('heard')).map((h) => h.h).slice(0, 40),
};
writeFileSync(outPath, JSON.stringify(result, null, 2));
console.log(JSON.stringify({ ...result, recognized: result.recognized.length + ' final results' }, null, 1));
