// Realistic "online meeting" load generator for Phase 4 benchmarks: a browser video call with screen sharing.
// Runs in its own Chrome window and temporary profile: a 1280x720 30 fps camera stream (Chrome's synthetic test
// camera, so the real webcam stays off) plus a real screen share at 15 fps, both sent through a pair of
// RTCPeerConnections on this machine (VP8 encode + decode, as in a two-party call) and rendered in <video>.
// No audio is captured or played, so the meeting helper's system-audio capture is not polluted.
// Usage: node test/meeting-load.mjs [minutes]   (stops early when the file <tmp>/meeting-load.stop appears)
import { chromium } from 'playwright-core';
import http from 'node:http';
import { mkdtempSync, rmSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const minutes = Number(process.argv[2] || 120);
const stopFile = join(tmpdir(), 'meeting-load.stop');
const page = `<!doctype html><title>meeting load</title><body style="margin:0;background:#111">
<video id=a autoplay muted playsinline width=640></video><video id=b autoplay muted playsinline width=640></video>
<pre id=s style="color:#ccc"></pre><script>
(async () => {
  const cam = await navigator.mediaDevices.getUserMedia({ video: { width: 1280, height: 720, frameRate: 30 }, audio: false });
  const scr = await navigator.mediaDevices.getDisplayMedia({ video: { frameRate: 15 }, audio: false });
  const pc1 = new RTCPeerConnection(), pc2 = new RTCPeerConnection();
  pc1.onicecandidate = (e) => e.candidate && pc2.addIceCandidate(e.candidate);
  pc2.onicecandidate = (e) => e.candidate && pc1.addIceCandidate(e.candidate);
  const vids = [document.getElementById('a'), document.getElementById('b')]; let n = 0;
  pc2.ontrack = (e) => { if (n < 2) vids[n++].srcObject = new MediaStream([e.track]); };
  for (const t of [...cam.getTracks(), ...scr.getTracks()]) pc1.addTrack(t);
  await pc1.setLocalDescription(); await pc2.setRemoteDescription(pc1.localDescription);
  await pc2.setLocalDescription(); await pc1.setRemoteDescription(pc2.localDescription);
  setInterval(async () => {
    const st = await pc1.getStats(); let out = '';
    st.forEach((r) => { if (r.type === 'outbound-rtp' && r.kind === 'video') out += r.frameWidth + 'x' + r.frameHeight + ' @' + (r.framesPerSecond || 0) + 'fps; '; });
    document.getElementById('s').textContent = out; window.__load = out;
  }, 2000);
})().catch((e) => { document.body.textContent = 'load error: ' + e.message; window.__load = 'error ' + e.message; });
</script></body>`;
const server = http.createServer((q, s) => { s.writeHead(200, { 'Content-Type': 'text/html' }); s.end(page); });
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const profile = mkdtempSync(join(tmpdir(), 'wd-load-'));
const ctx = await chromium.launchPersistentContext(profile, {
  executablePath: process.env.CHROME || 'C:/Program Files/Google/Chrome/Application/chrome.exe', headless: false, viewport: { width: 1320, height: 520 },
  args: ['--use-fake-device-for-media-stream', '--use-fake-ui-for-media-stream', '--auto-select-desktop-capture-source=Entire screen', '--enable-usermedia-screen-capturing'],
});
const p = ctx.pages()[0] || await ctx.newPage();
await p.goto(`http://127.0.0.1:${server.address().port}/`);
const t0 = Date.now();
while (Date.now() - t0 < minutes * 60000 && !existsSync(stopFile)) {
  await p.waitForTimeout(10000);
  console.log(new Date().toLocaleTimeString() + ' ' + await p.evaluate(() => window.__load || 'starting'));
}
await ctx.close(); server.close(); rmSync(profile, { recursive: true, force: true });
