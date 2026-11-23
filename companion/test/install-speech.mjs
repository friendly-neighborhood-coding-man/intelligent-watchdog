// Installs Chrome's on-device English speech recognition model in the companion profile, through the page's
// "Install on-device English speech model" button (a real click: the API requires a user gesture).
// Usage: node test/install-speech.mjs <port> <profileDir>
import { chromium } from 'playwright-core';
const [port, profile] = process.argv.slice(2);
const ctx = await chromium.launchPersistentContext(profile, {
  executablePath: process.env.CHROME || 'C:/Program Files/Google/Chrome/Application/chrome.exe', headless: false, ignoreDefaultArgs: true, viewport: null,
  args: ['--no-first-run', '--no-default-browser-check', '--remote-debugging-pipe', `--user-data-dir=${profile}`, 'about:blank'],
});
const page = ctx.pages()[0] || await ctx.newPage();
await page.goto(`http://localhost:${port}/teleprompter.html`);
await page.waitForTimeout(1500);
const status = () => page.evaluate(async () => { const SR = self.SpeechRecognition || self.webkitSpeechRecognition; return SR && SR.available ? SR.available({ langs: ['en-US'], processLocally: true }) : 'no-api'; });
console.log('before:', await status());
const t0 = Date.now();
if (await page.isVisible('#install')) await page.click('#install');
let s = await status();
while (s !== 'available' && Date.now() - t0 < 30 * 60000) { await page.waitForTimeout(5000); s = await status(); console.log(`[${Math.round((Date.now() - t0) / 1000)}s] ${s} | ${await page.textContent('#heard')}`); if (s === 'unavailable') break; }
console.log(`after: ${s} (${Math.round((Date.now() - t0) / 1000)} s)`);
await ctx.close();
