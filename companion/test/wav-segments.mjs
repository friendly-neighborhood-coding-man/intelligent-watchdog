// Prints the speech segments of a 16-bit PCM WAV as JSON [[startMs, endMs], ...], merged down to <count> if given.
// Usage: node test/wav-segments.mjs <wav> [count]
import { readFileSync } from 'node:fs';
const [wavPath, countArg] = process.argv.slice(2);
const b = readFileSync(wavPath);
let off = 12, fmt = null, pcm = null;
while (off < b.length) {
  const id = b.toString('ascii', off, off + 4), size = b.readUInt32LE(off + 4);
  if (id === 'fmt ') fmt = { ch: b.readUInt16LE(off + 10), rate: b.readUInt32LE(off + 12), bits: b.readUInt16LE(off + 22) };
  if (id === 'data') pcm = b.subarray(off + 8, off + 8 + size);
  off += 8 + size + (size % 2);
}
const frameMs = 20, per = Math.round(fmt.rate * frameMs / 1000), step = fmt.ch * fmt.bits / 8, n = Math.floor(pcm.length / step / per);
const segs = []; let start = -1, last = -1;
for (let f = 0; f < n; f++) {
  let e = 0; for (let i = 0; i < per; i++) { const v = pcm.readInt16LE((f * per + i) * step) / 32768; e += v * v; }
  if (Math.sqrt(e / per) > 0.01) { if (start < 0) start = f; last = f; }
  else if (start >= 0 && (f - last) * frameMs > 700) { segs.push([start * frameMs, (last + 1) * frameMs]); start = -1; }
}
if (start >= 0) segs.push([start * frameMs, (last + 1) * frameMs]);
const want = Number(countArg) || segs.length;
while (segs.length > want) {
  let k = 0; for (let i = 1; i < segs.length - 1; i++) if (segs[i + 1][0] - segs[i][1] < segs[k + 1][0] - segs[k][1]) k = i;
  segs.splice(k, 2, [segs[k][0], segs[k + 1][1]]);
}
console.log(JSON.stringify(segs));
