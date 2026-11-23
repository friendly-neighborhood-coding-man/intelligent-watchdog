// Regression test for the "signal is aborted without reason" startup failure: a helper that accepts the pairing
// request but never answers must be reported as a bridge timeout at stage "pair", never as ON_DEVICE_UNAVAILABLE.
// Serves the real companion page from a stub server whose /api/pair hangs. Real Chrome, ~50 s.
// Usage: node test/bridge-timeout.e2e.mjs
import { chromium } from 'playwright-core';
import http from 'node:http';
import { readFileSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const files = { '/': 'index.html', '/style.css': 'style.css', '/dist/companion.js': 'dist/companion.js' };
let statusPosts = 0;
const server = http.createServer((req, res) => {
  const p = req.url.split('?')[0];
  if (files[p]) { res.writeHead(200, { 'Content-Type': p.endsWith('.js') ? 'text/javascript' : p.endsWith('.css') ? 'text/css' : 'text/html' }); res.end(readFileSync(join(root, files[p]))); return; }
  if (p === '/api/health') { res.writeHead(200, { 'Content-Type': 'application/json' }); res.end('{"ok":true}'); return; }
  if (p === '/api/pair') return;                 // accept, never answer: a stalled helper
  if (p === '/api/status') statusPosts++;
  res.writeHead(404); res.end('{}');
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const port = server.address().port;
let fails = 0;
const check = (c, n, d = '') => { console.log(`  ${c ? 'PASS' : 'FAIL'}  ${n}${c ? '' : '  ' + d}`); if (!c) fails++; };
const profile = mkdtempSync(join(tmpdir(), 'wd-timeout-'));
const ctx = await chromium.launchPersistentContext(profile, { executablePath: process.env.CHROME || 'C:/Program Files/Google/Chrome/Application/chrome.exe', headless: false });
const page = ctx.pages()[0] || await ctx.newPage();
await page.goto(`http://127.0.0.1:${port}/`);
await page.waitForFunction(() => document.body.dataset.companion === 'idle', null, { timeout: 15000 });
await page.fill('#code', '123456');
const t0 = Date.now();
await page.click('#start');
await page.waitForFunction(() => ['ready', 'failed'].includes(document.body.dataset.companion), null, { timeout: 90000 });
const d = await page.evaluate(() => window.__companion.diag());
const logText = await page.textContent('#log');
check(d.phase === 'failed' && d.failure.stage === 'pair' && d.failure.kind === 'bridge_timeout', 'stalled helper -> failure at stage "pair", kind bridge_timeout', JSON.stringify(d.failure));
check(/no response from the Windows helper within 45000 ms \(POST \/api\/pair\)/.test(d.failure.message), 'message names the request and the timeout instead of "signal is aborted without reason"', d.failure.message);
check(!/aborted without reason/.test(logText), 'page log no longer shows the bare abort message');
check(Date.now() - t0 >= 44000, 'pairing waits the long (45 s) timeout, not 10 s', String(Date.now() - t0));
check(!/ON_DEVICE_UNAVAILABLE/.test(logText) && statusPosts === 0, 'a bridge failure is not reported as ON_DEVICE_UNAVAILABLE');
check(!d.stages.some((s) => ['availability', 'initialize', 'warm-up'].includes(s.stage)), 'no model stage ran after the bridge failure');
await ctx.close(); rmSync(profile, { recursive: true, force: true }); server.close();
console.log(fails ? `bridge-timeout e2e: ${fails} failed` : 'bridge-timeout e2e: all passed');
process.exit(fails ? 1 : 0);
