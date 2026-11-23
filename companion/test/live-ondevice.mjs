// LIVE run of the real companion page in the dedicated Chrome profile: pairs, initializes Gemini Nano through
// Firebase AI Logic (ONLY_ON_DEVICE), then stays open and reports every classification it makes.
// Usage: node test/live-ondevice.mjs <port> <pairCode> <profileDir> [minutes]
// Chrome is started WITHOUT Playwright's default flags (they disable component updates, which hides Gemini Nano).
import { chromium } from 'playwright-core';

const [port, code, profile, minutes = '45'] = process.argv.slice(2);
const CHROME = process.env.CHROME || 'C:/Program Files/Google/Chrome/Application/chrome.exe';
const ctx = await chromium.launchPersistentContext(profile, {
  executablePath: CHROME, headless: false, ignoreDefaultArgs: true, viewport: null,
  args: ['--no-first-run', '--no-default-browser-check', '--remote-debugging-pipe', `--user-data-dir=${profile}`, 'about:blank'],
});
const page = ctx.pages()[0] || await ctx.newPage();
const hosts = new Set();
ctx.on('request', (r) => { const h = new URL(r.url()).hostname; if (!['localhost', '127.0.0.1'].includes(h)) hosts.add(h); });
page.on('console', (m) => { const t = m.text(); if (/AppCheck debug token/i.test(t)) console.log('[console] App Check debug token printed in the page console (not logged here)'); else if (m.type() === 'error') console.log('[console error] ' + t.slice(0, 200)); });
await page.goto(`http://localhost:${port}/`);
console.log('availability before:', await page.evaluate(() => window.__companion && window.__companion.availability()));
await page.fill('#code', code);
const t0 = Date.now();
await page.click('#start');   // real user gesture (CDP input), required for the model download
let seen = 0, last = '';
const deadline = Date.now() + Number(minutes) * 60000;
while (Date.now() < deadline) {
  await page.waitForTimeout(5000);
  const st = await page.evaluate(() => ({ od: document.getElementById('ondevice').textContent, log: [...document.querySelectorAll('#log li')].map((l) => l.textContent).reverse(), lat: document.getElementById('latency').textContent }));
  if (st.od !== last) { console.log(`[${Math.round((Date.now() - t0) / 1000)}s] on-device: ${st.od}`); last = st.od; }
  for (const l of st.log.slice(seen)) console.log('  ' + l);
  seen = st.log.length;
  if (st.log.some((l) => /Start failed|ON_DEVICE_UNAVAILABLE/.test(l)) && !st.log.some((l) => /model ready/.test(l))) break;
  if (st.log.filter((l) => / in \d+ ms -> /.test(l)).length >= 14) { console.log('latency: ' + st.lat); break; }
}
console.log('external hosts contacted:', [...hosts].join(', ') || '(none)');
await ctx.close();
