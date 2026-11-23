// Real-Chrome checks of the companion pages, driven by Playwright against a bridge started by browser.e2e.ps1.
// Chrome is launched with Playwright's default flags, which disable component updates, so Gemini Nano reports
// "unavailable": this exercises the real ON_DEVICE_UNAVAILABLE path. It does NOT test on-device inference itself.
import { chromium } from 'playwright-core';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [port, code, shotDir] = process.argv.slice(2);
const base = `http://localhost:${port}`;
const CHROME = process.env.CHROME || 'C:/Program Files/Google/Chrome/Application/chrome.exe';
let fails = 0;
const check = (c, n, d = '') => { console.log(`  ${c ? 'PASS' : 'FAIL'}  ${n}${c ? '' : '  ' + d}`); if (!c) fails++; };

const profile = mkdtempSync(join(tmpdir(), 'wd-e2e-'));
const ctx = await chromium.launchPersistentContext(profile, { executablePath: CHROME, headless: false, viewport: { width: 1100, height: 900 } });
const external = [];
ctx.on('request', (r) => { const u = new URL(r.url()); if (!['localhost', '127.0.0.1'].includes(u.hostname)) external.push(u.hostname); });
const page = ctx.pages()[0] || await ctx.newPage();
const errors = [];
page.on('console', (m) => { if (m.type() === 'error') errors.push(m.text()); });
page.on('pageerror', (e) => errors.push(e.message));

// ---- companion page
await page.goto(base + '/');
await page.waitForTimeout(800);
check(errors.length === 0, 'companion page loads without console errors (CSP ok)', errors.join(' | '));
await page.fill('#code', code);
await page.click('#start');
await page.waitForFunction(() => ['ready', 'failed'].includes(document.body.dataset.companion), null, { timeout: 30000 }).catch(() => {});
const diag = await page.evaluate(() => window.__companion.diag());
const logText = await page.textContent('#log');
check(/Paired with Meeting Supporter/.test(logText), 'pairs with the helper using the code (token kept in memory)');
check(diag.phase === 'failed' && diag.failure && diag.failure.kind === 'on_device_unavailable' && diag.failure.stage === 'availability', 'classifies an unavailable Gemini Nano as on_device_unavailable at the availability stage (not a bridge error)', JSON.stringify(diag.failure));
check(diag.stages.some((s) => s.stage === 'pair' && s.ok) && diag.paired, 'pairing stage succeeded and is timed', JSON.stringify(diag.stages));
check(!JSON.stringify(diag).includes(code), 'diagnostics carry no pairing code or token');
check(!(await page.evaluate(() => location.href)).includes(code), 'pairing code is not in the URL');
check(await page.evaluate(() => !localStorage.getItem('token') && !sessionStorage.length), 'session token is not persisted in browser storage');
await page.waitForTimeout(3000);
check(external.length === 0, 'no request leaves the machine while cloud search is off', [...new Set(external)].join(', '));
if (shotDir) await page.screenshot({ path: join(shotDir, 'companion-unavailable.png') });

// ---- teleprompter (simulated speaker, labelled as such)
const tp = await ctx.newPage();
tp.on('pageerror', (e) => errors.push(e.message));
await tp.goto(base + '/teleprompter.html');
await tp.waitForTimeout(500);
const engine = await tp.textContent('#engine');
console.log('  info  on-device speech recognition status: ' + engine);
const pos = () => tp.evaluate(() => window.__tp.tracker.pos);
const para = () => tp.evaluate(() => window.__tp.tracker.paraOf(window.__tp.tracker.pos));
await tp.click('#simulate');
const samples = [];
for (let i = 0; i < 70; i++) { await tp.waitForTimeout(500); samples.push({ t: i * 0.5, pos: await pos(), para: await para(), heard: await tp.textContent('#heard') }); if (i === 6 && shotDir) await tp.screenshot({ path: join(shotDir, 'teleprompter-reading.png') }); }
const silent = samples.filter((s) => /\(silence\)/.test(s.heard));
check(samples[8].pos > 3, 'sequential speech advances the highlight', JSON.stringify(samples[8]));
check(silent.length >= 3 && new Set(silent.map((s) => s.pos)).size === 1, 'position holds during silence');
const off = samples.findIndex((s) => /camera froze/.test(s.heard));
check(off > 0 && Math.abs(samples[off].pos - samples[off - 1].pos) <= 3, 'off-script remark does not move the script');
check(samples.some((s) => s.para === 3) && samples.at(-1).para >= 4, 'skipped paragraph: position is reacquired further on', JSON.stringify(samples.map((s) => s.para)));
const scrollTop = await tp.evaluate(() => document.getElementById('script').scrollTop);
check(scrollTop > 100, 'script scrolled with the speaker', String(scrollTop));
if (shotDir) await tp.screenshot({ path: join(shotDir, 'teleprompter-end.png') });
// manual jump
await tp.locator('#script span[data-i="20"]').click();
check(await pos() === 20, 'clicking a word repositions the script');
await tp.keyboard.press('ArrowDown');
const p2 = await pos();
check(await tp.evaluate((p) => window.__tp.tracker.paragraphs.some((x) => x.start === p), p2), 'Down arrow jumps to the next paragraph start');
const r = await tp.evaluate(() => window.__tp.feed('we plan to hire twelve engineers in the first half', 'test'));
check(await para() === 3, 'tracking continues after a manual jump', JSON.stringify(r));
check(errors.length === 0, 'no page errors', errors.join(' | '));

await ctx.close();
rmSync(profile, { recursive: true, force: true });
console.log(fails ? `browser e2e: ${fails} failed` : 'browser e2e: all passed');
process.exit(fails ? 1 : 0);
