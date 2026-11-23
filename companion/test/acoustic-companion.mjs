// Opens the companion (pairs, starts Gemini Nano) and the teleprompter (listening on the real mic) in the
// dedicated Chrome profile, signals readiness, and on "done" writes the companion's decisions and latencies.
// Usage: node test/acoustic-companion.mjs <port> <pairCode> <profileDir> <workDir>
import { chromium } from 'playwright-core';
import { existsSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
const [port, code, profile, work] = process.argv.slice(2);
const origin = `http://localhost:${port}`;
const ctx = await chromium.launchPersistentContext(profile, {
  executablePath: process.env.CHROME || 'C:/Program Files/Google/Chrome/Application/chrome.exe', headless: false, ignoreDefaultArgs: true, viewport: null,
  args: ['--no-first-run', '--no-default-browser-check', '--remote-debugging-pipe', `--user-data-dir=${profile}`, 'about:blank'],
});
await ctx.grantPermissions(['microphone'], { origin });
const hosts = new Set();
ctx.on('request', (r) => { const h = new URL(r.url()).hostname; if (!['localhost', '127.0.0.1'].includes(h)) hosts.add(h); });
const comp = ctx.pages()[0] || await ctx.newPage();
await comp.goto(origin + '/');
await comp.fill('#code', code);
await comp.click('#start');
await comp.waitForFunction(() => /model ready|Start failed|ON_DEVICE_UNAVAILABLE/.test(document.getElementById('log').textContent), null, { timeout: 180000 });
const startLog = await comp.textContent('#log');
const tp = await ctx.newPage();
await tp.goto(origin + '/teleprompter.html');
await tp.waitForTimeout(1000);
await tp.evaluate(() => document.getElementById('sample').click());
await tp.waitForFunction(() => !document.getElementById('listen').disabled, null, { timeout: 15000 });
await tp.click('#listen');
await comp.bringToFront();
writeFileSync(join(work, 'companion.ready'), startLog);
while (!existsSync(join(work, 'companion.done'))) await comp.waitForTimeout(1000);
const out = await comp.evaluate(() => ({ log: [...document.querySelectorAll('#log li')].map((l) => l.textContent).reverse(), latency: document.getElementById('latency').textContent }));
out.teleprompterHeard = await tp.textContent('#heard');
out.externalHosts = [...hosts];
writeFileSync(join(work, 'companion.json'), JSON.stringify(out, null, 2));
await ctx.close();
