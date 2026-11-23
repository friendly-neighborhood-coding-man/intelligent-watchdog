// Re-times an acoustic teleprompter run from the WAV itself. SAPI's AudioPosition leaves out <break> silences,
// so utterance starts are taken from the audio energy and word times are placed proportionally inside each
// utterance. Usage: node test/tp-analyze.mjs <wav> <raw.json> <out.json>
import { readFileSync, writeFileSync } from 'node:fs';

const [wavPath, rawPath, outPath] = process.argv.slice(2);
const { playStart, utts, data } = JSON.parse(readFileSync(rawPath, 'utf8'));

// --- WAV (PCM 16-bit) -> speech segments
const b = readFileSync(wavPath);
let off = 12, fmt = null, pcm = null;
while (off < b.length) {
  const id = b.toString('ascii', off, off + 4), size = b.readUInt32LE(off + 4);
  if (id === 'fmt ') fmt = { ch: b.readUInt16LE(off + 10), rate: b.readUInt32LE(off + 12), bits: b.readUInt16LE(off + 22) };
  if (id === 'data') pcm = b.subarray(off + 8, off + 8 + size);
  off += 8 + size + (size % 2);
}
const frameMs = 20, per = Math.round(fmt.rate * frameMs / 1000), step = fmt.ch * fmt.bits / 8;
const n = Math.floor(pcm.length / step / per);
const loud = [];
for (let f = 0; f < n; f++) {
  let e = 0;
  for (let i = 0; i < per; i++) { const v = pcm.readInt16LE((f * per + i) * step) / 32768; e += v * v; }
  loud.push(Math.sqrt(e / per) > 0.01);
}
let segs = [], start = -1, lastLoud = -1;
for (let f = 0; f < n; f++) {
  if (loud[f]) { if (start < 0) start = f; lastLoud = f; }
  else if (start >= 0 && (f - lastLoud) * frameMs > 700) { segs.push([start * frameMs, (lastLoud + 1) * frameMs]); start = -1; }
}
if (start >= 0) segs.push([start * frameMs, (lastLoud + 1) * frameMs]);
// A sentence pause inside one utterance can split it: merge the shortest gaps until segments match utterances.
while (segs.length > utts.length) {
  let k = 0;
  for (let i = 1; i < segs.length - 1; i++) if (segs[i + 1][0] - segs[i][1] < segs[k + 1][0] - segs[k][1]) k = i;
  segs.splice(k, 2, [segs[k][0], segs[k + 1][1]]);
}
console.log('segments (s): ' + segs.map((s) => (s[0] / 1000).toFixed(1) + '-' + (s[1] / 1000).toFixed(1)).join(', '));
if (segs.length !== utts.length) console.log(`warning: ${segs.length} speech segments for ${utts.length} utterances`);

const norm = (s) => s.toLowerCase().replace(/[^a-z0-9 ]/g, ' ').split(/\s+/).filter(Boolean);
const paraFor = (u) => { const a = norm(u.text).slice(0, 4).join(' '); return data.paragraphs.findIndex((p) => norm(data.words.slice(p.start, p.end + 1).join(' ')).slice(0, 4).join(' ') === a); };
const lat = [], perUtt = [];
utts.forEach((u, i) => {
  const [s0, s1] = segs[i] || [u.startMs, u.endMs];
  const scale = (s1 - s0) / Math.max(1, u.endMs - u.startMs);
  const at = (ms) => playStart + s0 + (ms - u.startMs) * scale;
  const p = paraFor(u);
  if (p < 0) {
    const moves = data.posLog.filter((m) => m.t >= playStart + s0 && m.t <= playStart + s1 + 1000);
    const before = [...data.posLog].reverse().find((m) => m.t < playStart + s0);
    const base = before ? before.pos : 0;
    perUtt.push({ text: u.text, kind: 'off-script', moves: moves.length, maxDistanceFromStart: Math.max(0, ...moves.map((m) => Math.abs(m.pos - base))) });
    return;
  }
  const para = data.paragraphs[p];
  const words = para.end - para.start + 1, got = [];
  for (let k = 0; k < Math.min(words, u.words.length); k++) {
    const hit = data.posLog.find((m) => m.pos > para.start + k && m.t >= playStart + s0 - 300);
    if (hit) { const d = hit.t - at(u.words[k].endMs); got.push(d); lat.push(d); }
  }
  got.sort((x, y) => x - y);
  perUtt.push({ text: u.text.slice(0, 48), kind: 'script', para: p, words, wordsReached: got.length, medianLagMs: got.length ? got[Math.floor(got.length / 2)] : null, spokenSec: +((s1 - s0) / 1000).toFixed(1) });
});
lat.sort((x, y) => x - y);
const q = (p) => lat.length ? lat[Math.min(lat.length - 1, Math.floor(p * lat.length))] : null;
const silence = segs[0] && segs[1] ? { from: playStart + segs[0][1] + 1500, to: playStart + segs[1][0] - 100 } : null;
const result = {
  kind: 'ACOUSTIC: Windows TTS through the laptop speakers, picked up by the real microphone, Chrome on-device speech recognition (processLocally), ScriptTracker',
  speechToScrollLagMs: { words: lat.length, p10: q(0.1), median: q(0.5), p90: q(0.9), max: lat.at(-1) ?? null },
  // Catch-up moves right after speech are normal (recognition lags); advancing PAST what was said is not.
  silenceOvershootWords: silence ? Math.max(0, ...data.posLog.filter((m) => m.t > silence.from && m.t < silence.to).map((m) => m.pos - (data.paragraphs[0].end + 1))) : null,
  movesDuringSilence: silence ? data.posLog.filter((m) => m.t > silence.from && m.t < silence.to).map((m) => m.pos) : null,
  silenceSeconds: silence ? +((silence.to - silence.from) / 1000).toFixed(1) : null,
  perUtterance: perUtt,
  skippedParagraphReacquired: data.posLog.some((m) => m.para === 3),
  reachedEnd: data.final >= data.words.length - 1,
  finalRecognized: data.heard.filter((h) => h.h.startsWith('heard')).map((h) => h.h.replace(/^heard: /, '')),
};
writeFileSync(outPath, JSON.stringify(result, null, 2));
console.log(JSON.stringify(result, null, 1));
