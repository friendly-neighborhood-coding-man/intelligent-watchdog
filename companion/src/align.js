// Script position tracking for the teleprompter.
//
// Adapted from promptme-ai by Lars Baunwall (https://github.com/larsbaunwall/promptme-ai, src/app.js),
// licensed under the Apache License 2.0. Reused ideas and code: Double Metaphone token normalisation with
// ASR overrides, word-level banded Levenshtein similarity, the inverted token index for candidate windows,
// locality-weighted scoring and ASR noise reduction (dedup + phantom-token removal). See THIRD_PARTY_NOTICES.md.
// Changes for Watchdog: packaged as a DOM-free class so it runs in Node tests; the beam/creep/WPM layers are
// replaced by a simpler confirm-on-two rule for far jumps; a bounded global search reacquires the position after a
// skipped paragraph; the position never moves without new speech (silence = hold).
import { doubleMetaphone } from 'double-metaphone';

const ASR_OVERRIDES = { a: 'hw_art', the: 'hw_art', an: 'hw_and', and: 'hw_and' };

export function normTok(w) {
  const s = w.toLowerCase().replace(/[^a-z0-9'-]/gi, '').trim();
  const s2 = s.replace(/'/g, '');
  if (!s2) return '';
  if (ASR_OVERRIDES[s]) return ASR_OVERRIDES[s];
  if (ASR_OVERRIDES[s2]) return ASR_OVERRIDES[s2];
  if (/^[0-9]+$/.test(s2)) return s2;
  const dm = doubleMetaphone(s2);
  return dm[0] || s2;
}

export function tokenize(text) {
  return (text || '').toLowerCase().replace(/[^a-z0-9' -]/g, ' ').split(/\s+/).map(normTok).filter(Boolean);
}

// Word-level banded Levenshtein similarity in [0,1] (promptme-ai _bandedSimRange).
function simRange(s, t, tOff, tWinLen, maxEdits) {
  const sLen = s.length, tLen = Math.min(tWinLen, t.length - tOff);
  if (sLen === 0 || tLen <= 0) return 0;
  const maxLen = Math.max(sLen, tLen);
  if (Math.abs(sLen - tLen) > maxEdits) return Math.max(0, 1 - Math.abs(sLen - tLen) / maxLen);
  let prev = new Int16Array(tLen + 1), curr = new Int16Array(tLen + 1);
  for (let j = 0; j <= tLen; j++) prev[j] = j;
  for (let i = 1; i <= sLen; i++) {
    curr[0] = i;
    const jStart = Math.max(1, i - maxEdits), jEnd = Math.min(tLen, i + maxEdits);
    if (jStart > 1) curr[jStart - 1] = maxEdits + 1;
    if (jEnd < tLen) curr[jEnd + 1] = maxEdits + 1;
    let rowMin = maxEdits + 1;
    for (let j = jStart; j <= jEnd; j++) {
      curr[j] = s[i - 1] === t[tOff + j - 1] ? prev[j - 1] : 1 + Math.min(prev[j - 1], prev[j], curr[j - 1]);
      if (curr[j] < rowMin) rowMin = curr[j];
    }
    if (rowMin > maxEdits) return Math.max(0, 1 - (maxEdits + 1) / maxLen);
    const r = prev; prev = curr; curr = r;
  }
  return Math.max(0, 1 - prev[tLen] / maxLen);
}

function scoreWindow(spoken, toks, start) {
  const sLen = spoken.length;
  const slack = Math.min(2, Math.ceil(sLen * 0.25));
  const maxEdits = Math.ceil((sLen + slack) * 0.55);
  let best = 0, len = sLen;
  for (let d = -slack; d <= slack; d++) {
    const w = Math.max(1, sLen + d);
    const sc = simRange(spoken, toks, start, w, maxEdits);
    if (sc > best) { best = sc; len = w; if (sc >= 0.98) break; }
  }
  return { score: best, len };
}

export const CFG = {
  ACCEPT: 0.45,          // locality-adjusted score needed to move nearby
  WINDOW: 30,            // words ahead searched locally
  LOOKBACK: 8,           // words behind still considered (repeats, ASR lag)
  HALVING: 20,           // locality factor 0.5 at this many words ahead
  GLOBAL_MIN_TOKENS: 5,  // a far jump (skipped paragraph) needs at least this much speech
  GLOBAL_ACCEPT: 0.72,   // and this raw similarity
  CONFIRM_RADIUS: 6,     // a far jump must be seen twice within this many words
  SPOKEN_TAIL: 12,       // words of recent speech used for matching
  MIN_KNOWN: 0.6,        // share of spoken words that must exist in the script to count as on-script
  SHORT_MOVE: 4,         // a move further ahead than this needs at least two spoken words as evidence
};

export class ScriptTracker {
  constructor(text) {
    this.paragraphs = [];
    this.words = [];
    const paras = (text || '').split(/\n\s*\n/).map((p) => p.trim()).filter(Boolean);
    for (const p of paras) {
      const start = this.words.length;
      for (const raw of p.split(/\s+/)) {
        const tok = normTok(raw);
        if (tok) this.words.push({ text: raw, tok, para: this.paragraphs.length });
      }
      if (this.words.length > start) this.paragraphs.push({ start, end: this.words.length - 1 });
    }
    this.toks = this.words.map((w) => w.tok);
    this.index = new Map();
    this.toks.forEach((t, i) => { if (!this.index.has(t)) this.index.set(t, []); this.index.get(t).push(i); });
    this.pos = 0;              // index of the next word to say
    this.heard = [];           // recent spoken tokens
    this.pendingFar = null;    // unconfirmed far jump
    this.seg = [];             // tokens of the recognition result in progress (interim), not yet in heard
  }

  setPosition(i) { this.pos = Math.max(0, Math.min(this.words.length, i)); this.heard = []; this.seg = []; this.pendingFar = null; return this.pos; }

  // The recognizer restarted (or the result in progress was abandoned): forget the unfinished interim.
  endSegment() { this.seg = []; }
  paraOf(i) { return this.words[Math.min(i, this.words.length - 1)]?.para ?? 0; }

  // Collapse stutters and drop words the script never uses (ASR phantoms). If most of what was said is not
  // in the script at all, it is off-script talk: report that instead of matching the few common words left.
  clean(spokenText) {
    const s = tokenize(spokenText);
    const d = s.filter((t, i) => i === 0 || t !== s[i - 1]);
    const known = d.filter((t) => this.index.has(t));
    if (d.length >= 3 && known.length / d.length < CFG.MIN_KNOWN) return { toks: [], offScript: true };
    return { toks: known.length >= 2 ? known : d, offScript: false };
  }

  candidates(spoken, from, to) {
    const set = new Set();
    for (const tok of spoken) for (const p of this.index.get(tok) || []) if (p >= from && p <= to) for (let k = -3; k <= 1; k++) set.add(p + k);
    return [...set].filter((c) => c >= 0 && c < this.words.length).sort((a, b) => a - b);
  }

  best(spoken, from, to, locality) {
    let best = null;
    for (const start of this.candidates(spoken, from, to)) {
      const { score, len } = scoreWindow(spoken, this.toks, start);
      const ahead = Math.max(0, start - this.pos);
      const adj = locality ? score / (1 + ahead / CFG.HALVING) : score;
      if (!best || adj > best.adj) best = { start, end: Math.min(start + len, this.words.length), raw: score, adj };
    }
    return best;
  }

  // One complete utterance (simulated speaker, tests). Same as a final recognition result.
  feed(spokenText) { return this.hear(spokenText, true); }

  // A recognition result. Chrome's interim results are cumulative: each one repeats the whole utterance so far,
  // and the final repeats it once more. Each spoken word must enter the recent-speech buffer once, so an interim
  // replaces the previous interim of the same utterance instead of being appended again (appending made the buffer
  // a stack of copies of the same words). Returns { pos, moved, why }. Nothing moves without new speech.
  hear(spokenText, isFinal = false) {
    const { toks, offScript } = this.clean(spokenText);
    if (offScript) { this.heard = []; this.seg = []; return { pos: this.pos, moved: false, why: 'off-script' }; }
    let k = 0;
    while (k < toks.length && k < this.seg.length && toks[k] === this.seg[k]) k++;
    const isNew = toks.length > k;           // words beyond what this utterance already contributed
    const view = [...this.heard, ...toks].slice(-CFG.SPOKEN_TAIL);
    if (isFinal) { this.heard = view; this.seg = []; } else this.seg = toks;
    if (toks.length === 0) return { pos: this.pos, moved: false, why: 'empty' };
    if (!isNew) return { pos: this.pos, moved: false, why: 'no-new-words' };
    return this.step(toks.slice(-CFG.SPOKEN_TAIL), view);
  }

  step(utt, view) {
    let local = null;
    for (const sp of [utt, view]) {
      const m = this.best(sp, Math.max(0, this.pos - CFG.LOOKBACK), this.pos + CFG.WINDOW, true);
      if (m && (!local || m.adj > local.adj)) local = m;
    }
    if (local && local.adj >= CFG.ACCEPT && local.end >= this.pos) {
      // One recognised word is weak evidence: it may move the highlight a little, not jump it ahead.
      if (local.end - this.pos > CFG.SHORT_MOVE && utt.length < 2) return { pos: this.pos, moved: false, why: 'needs-more-words', score: +local.adj.toFixed(2) };
      this.pendingFar = null;
      const moved = local.end !== this.pos;
      this.pos = local.end;
      return { pos: this.pos, moved, why: 'local', score: +local.adj.toFixed(2) };
    }
    // Reacquire after a skipped paragraph (or a jump back): only with enough speech, and confirmed twice.
    if (utt.length >= CFG.GLOBAL_MIN_TOKENS || view.length >= CFG.GLOBAL_MIN_TOKENS + 2) {
      const sp = utt.length >= CFG.GLOBAL_MIN_TOKENS ? utt : view;
      const g = this.best(sp, 0, this.words.length - 1, false);
      // Far = outside what the local search can reach. Going back further than LOOKBACK (the speaker repeats an
      // earlier passage) used to fall between the two searches and was never reacquired.
      const far = g && (g.end - this.pos > CFG.WINDOW / 2 || g.end < this.pos - CFG.LOOKBACK);
      if (g && g.raw >= CFG.GLOBAL_ACCEPT && far) {
        if (this.pendingFar && Math.abs(this.pendingFar - g.end) <= CFG.CONFIRM_RADIUS + sp.length) {
          this.pos = g.end; this.pendingFar = null;
          this.heard = this.seg.length ? [] : sp;   // an interim in progress already holds these words
          return { pos: this.pos, moved: true, why: 'reacquired', score: +g.raw.toFixed(2) };
        }
        this.pendingFar = g.end;
        return { pos: this.pos, moved: false, why: 'far-candidate', score: +g.raw.toFixed(2) };
      }
    }
    return { pos: this.pos, moved: false, why: 'off-script' };
  }
}
