// LIVE human-voice teleprompter session: real microphone, Chrome on-device speech recognition, ScriptTracker.
// The page is the product page; this harness only adds a microphone level meter (Web Audio) to timestamp when the
// reader actually speaks, so speech-to-scroll lag can be measured. Usage:
//   node test/voice-teleprompter.mjs <port> <profileDir> <out.json> [maxSeconds]
import { chromium } from 'playwright-core';
import { writeFileSync } from 'node:fs';
const [port, profile, outPath, maxSec = '240'] = process.argv.slice(2);
const origin = `http://localhost:${port}`;
const ctx = await chromium.launchPersistentContext(profile, {
  executablePath: process.env.CHROME || 'C:/Program Files/Google/Chrome/Application/chrome.exe', headless: false, ignoreDefaultArgs: true, viewport: null,
  args: ['--no-first-run', '--no-default-browser-check', '--remote-debugging-pipe', `--user-data-dir=${profile}`, 'about:blank'],
});
await ctx.grantPermissions(['microphone'], { origin });
const page = ctx.pages()[0] || await ctx.newPage();
await page.goto(origin + '/teleprompter.html');
await page.waitForTimeout(1000);
await page.evaluate(() => document.getElementById('sample').click());
await page.waitForFunction(() => !document.getElementById('listen').disabled, null, { timeout: 15000 });
await page.evaluate(async () => {
  window.__posLog = []; window.__heard = []; window.__voice = [];
  let last = window.__tp.tracker.pos, lastHeard = '';
  setInterval(() => {
    const p = window.__tp.tracker.pos;
    if (p !== last) { window.__posLog.push({ t: Date.now(), pos: p, para: window.__tp.tracker.paraOf(p) }); last = p; }
    const h = document.getElementById('heard').textContent;
    if (h !== lastHeard) { window.__heard.push({ t: Date.now(), h }); lastHeard = h; }
  }, 20);
  const stream = await navigator.mediaDevices.getUserMedia({ audio: true });
  const ac = new AudioContext(); const an = ac.createAnalyser(); an.fftSize = 1024; ac.createMediaStreamSource(stream).connect(an);
  const buf = new Float32Array(an.fftSize); let speaking = false, quietSince = 0;
  setInterval(() => {
    an.getFloatTimeDomainData(buf); let e = 0; for (const v of buf) e += v * v; const rms = Math.sqrt(e / buf.length);
    const now = Date.now();
    if (rms > 0.02) { if (!speaking) { speaking = true; window.__voice.push({ on: now }); } quietSince = 0; }
    else if (speaking) { if (!quietSince) quietSince = now; else if (now - quietSince > 600) { speaking = false; window.__voice.at(-1).off = quietSince; } }
  }, 20);
});
await page.click('#listen');
console.log('READY: read the script on screen aloud now (see the console instructions).');
const t0 = Date.now();
while (Date.now() - t0 < Number(maxSec) * 1000) {
  await page.waitForTimeout(1000);
  const done = await page.evaluate(() => window.__tp.tracker.pos >= window.__tp.tracker.words.length - 1);
  if (done) { await page.waitForTimeout(3000); break; }
}
const data = await page.evaluate(() => ({ posLog: window.__posLog, heard: window.__heard, voice: window.__voice, paragraphs: window.__tp.tracker.paragraphs, words: window.__tp.tracker.words.map((w) => w.text), final: window.__tp.tracker.pos }));
await ctx.close();
// Per paragraph: lag from the end of the reader's speech burst that finished it to the highlight reaching its end.
const res = data.paragraphs.map((p, i) => {
  const reach = data.posLog.find((m) => m.pos >= p.end + 1);
  if (!reach) return { para: i, reached: false };
  const burst = [...data.voice].filter((v) => v.off && v.off <= reach.t).at(-1);
  const firstMove = data.posLog.find((m) => m.pos > p.start && m.pos <= p.end + 1);
  const burstOn = firstMove ? [...data.voice].filter((v) => v.on <= firstMove.t).at(-1) : null;
  return { para: i, reached: true, endLagMs: burst ? reach.t - burst.off : null, startLagMs: burstOn && firstMove ? firstMove.t - burstOn.on : null };
});
const out = { kind: 'LIVE HUMAN VOICE, real microphone', paragraphs: res, final: data.final, total: data.words.length, voiceBursts: data.voice.length, raw: data };
writeFileSync(outPath, JSON.stringify(out, null, 2));
console.log(JSON.stringify({ ...out, raw: undefined }, null, 1));
