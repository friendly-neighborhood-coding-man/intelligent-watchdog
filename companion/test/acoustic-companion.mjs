// Opens the companion (pairs, starts Gemini Nano) and optionally the teleprompter (listening on the real mic) in the
// dedicated Chrome profile. Writes <work>/companion.ready ONLY after confirmed pairing AND on-device readiness.
// On any startup failure it writes <work>/companion.failed (stage, kind, message, per-stage timings, page log) and
// exits with code 2. On "done" it writes the decisions and latencies to <work>/companion.json.
// Usage: node test/acoustic-companion.mjs <port> <pairCode> <profileDir> <workDir> [--no-teleprompter]
import { chromium } from 'playwright-core';
import { existsSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
const [port, code, profile, work, flag] = process.argv.slice(2);
const withTeleprompter = flag !== '--no-teleprompter';
const origin = `http://localhost:${port}`;
const pageLog = (p) => p.evaluate(() => [...document.querySelectorAll('#log li')].map((l) => l.textContent).reverse()).catch(() => []);
const fail = async (ctx, page, why, extra = {}) => {
  const diag = page ? await page.evaluate(() => window.__companion && window.__companion.diag()).catch(() => null) : null;
  writeFileSync(join(work, 'companion.failed'), JSON.stringify({ why, diag, log: page ? await pageLog(page) : [], ...extra }, null, 2));
  console.error('COMPANION FAILED: ' + why + (diag && diag.failure ? ` [stage ${diag.failure.stage}, ${diag.failure.kind}] ${diag.failure.message}` : ''));
  if (ctx) await ctx.close().catch(() => {});
  process.exit(2);
};

let ctx;
// A Chrome still holding this profile (for example one killed a moment ago) makes the new one hand over and exit
// at once ('opened in existing session'). Retry a few times before giving up.
for (let attempt = 1; attempt <= 3 && !ctx; attempt++) {
  try {
    ctx = await chromium.launchPersistentContext(profile, {
      executablePath: process.env.CHROME || 'C:/Program Files/Google/Chrome/Application/chrome.exe', headless: false, ignoreDefaultArgs: true, viewport: null,
      args: ['--no-first-run', '--no-default-browser-check', '--remote-debugging-pipe', `--user-data-dir=${profile}`, 'about:blank'],
    });
  } catch (e) {
    if (attempt === 3) await fail(null, null, 'Chrome did not launch after 3 attempts: ' + e.message);
    console.error('Chrome launch attempt ' + attempt + ' failed; retrying in 5 s');
    await new Promise((r) => setTimeout(r, 5000));
  }
}
await ctx.grantPermissions(['microphone'], { origin });
const hosts = new Set();
ctx.on('request', (r) => { const h = new URL(r.url()).hostname; if (!['localhost', '127.0.0.1'].includes(h)) hosts.add(h); });
const comp = ctx.pages()[0] || await ctx.newPage();
try { await comp.goto(origin + '/', { timeout: 30000 }); } catch (e) { await fail(ctx, null, 'companion page did not load: ' + e.message); }
await comp.waitForFunction(() => window.__companion && document.body.dataset.companion === 'idle', null, { timeout: 30000 }).catch(() => {});
await comp.fill('#code', code);
await comp.click('#start');
// Completion is not success: wait for either outcome, then check which one it was.
const outcome = await comp.waitForFunction(() => ['ready', 'failed'].includes(document.body.dataset.companion) && document.body.dataset.companion, null, { timeout: 240000, polling: 250 })
  .then((h) => h.jsonValue()).catch(() => 'timeout');
const diag = await comp.evaluate(() => window.__companion.diag()).catch(() => null);
if (outcome !== 'ready') await fail(ctx, comp, outcome === 'timeout' ? 'startup did not finish within 240 s' : 'startup failed');
if (!diag || !diag.paired) await fail(ctx, comp, 'page reports ready but not paired');

let tpStatus = 'not started';
let tp = null;
if (withTeleprompter) {
  tp = await ctx.newPage();
  await tp.goto(origin + '/teleprompter.html');
  await tp.waitForTimeout(1000);
  await tp.evaluate(() => document.getElementById('sample').click());
  const canListen = await tp.waitForFunction(() => !document.getElementById('listen').disabled, null, { timeout: 15000 }).then(() => true).catch(() => false);
  if (canListen) { await tp.click('#listen'); tpStatus = 'listening'; } else tpStatus = 'unavailable: ' + await tp.textContent('#engine');
  await comp.bringToFront();
}
writeFileSync(join(work, 'companion.ready'), JSON.stringify({ diag, teleprompter: tpStatus }, null, 2));
console.log('COMPANION READY: ' + diag.stages.map((s) => `${s.stage} ${s.ms}ms`).join(', ') + '; teleprompter ' + tpStatus);
while (!existsSync(join(work, 'companion.done'))) await comp.waitForTimeout(1000);
const out = await comp.evaluate(() => ({ diag: window.__companion.diag(), latency: document.getElementById('latency').textContent }));
out.log = await pageLog(comp);
out.teleprompterHeard = tp ? await tp.textContent('#heard').catch(() => '') : '';
out.externalHosts = [...hosts];
writeFileSync(join(work, 'companion.json'), JSON.stringify(out, null, 2));
await ctx.close();
