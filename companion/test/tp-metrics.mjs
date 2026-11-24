// Teleprompter evaluation helpers, shared by the deterministic replay tests and the live-voice harness.
//
// Three different things, never merged into one "reached" number:
//   crossed    the highlight got past the paragraph's last word (says nothing about how it got there)
//   followed   share of the paragraph's word positions the highlight actually stood on while it was read
//   reacquired the highlight arrived in the paragraph by a jump (not by stepping through the paragraph before it);
//              "correctly" only when the speaker really was reading that paragraph (needs ground truth)

// posLog: [{ pos, why? }] in time order. paragraphs: [{ start, end }].
// spoken (optional ground truth): indexes of the paragraphs the speaker actually read, in order.
export function paragraphVerdicts(paragraphs, posLog, spoken = null) {
  const out = paragraphs.map((p, i) => {
    const n = p.end - p.start + 1;
    const inside = new Set(posLog.filter((m) => m.pos > p.start && m.pos <= p.end).map((m) => m.pos));
    const crossed = posLog.some((m) => m.pos >= p.end + 1);
    const followed = +(inside.size / Math.max(1, n - 1)).toFixed(2);
    // How the highlight first entered this paragraph.
    let entry = null;
    for (let k = 0; k < posLog.length; k++) {
      const m = posLog[k];
      if (m.pos > p.start && m.pos <= p.end + 1) { entry = { k, from: k ? posLog[k - 1].pos : 0, to: m.pos, why: m.why || null }; break; }
    }
    const jumpedIn = !!entry && !(entry.from >= p.start - 2 && entry.from <= p.end + 1) && Math.abs(entry.to - entry.from) > 8;
    const wasRead = spoken ? spoken.includes(i) : null;
    let verdict;
    if (!crossed && inside.size === 0) verdict = 'not reached';
    else if (inside.size === 0) verdict = 'crossed without following (jumped over)';
    else if (followed < 0.3) verdict = 'crossed, barely followed';
    else verdict = 'followed';
    return {
      para: i, words: n, positionsInside: inside.size, followed, crossed, verdict,
      reacquired: jumpedIn, reacquiredCorrectly: jumpedIn && wasRead === null ? null : jumpedIn ? wasRead : null,
      wasRead,
    };
  });
  return out;
}

// Single moves longer than `min` words: delayed recognition shows up as these.
export function bigJumps(posLog, min = 8) {
  const j = [];
  for (let k = 0; k < posLog.length; k++) {
    const from = k ? posLog[k - 1].pos : 0, to = posLog[k].pos;
    if (Math.abs(to - from) > min) j.push({ from, to, why: posLog[k].why || null });
  }
  return j;
}

// The live page logs only the last 120 characters of each recognition result ("hearing: ..." interim,
// "heard: ..." final). Rebuild each utterance's full text: a shorter-than-120 entry is complete; a 120-character
// entry is the tail of a longer one, so append what is new after the overlap with the text so far.
export function rebuildResults(heardLog) {
  const events = [];
  let full = '';
  for (const e of heardLog) {
    const m = /^(hearing|heard): "(.*)" -> .*$/s.exec(e.h);
    if (!m) continue;
    const isFinal = m[1] === 'heard';
    let txt = m[2];
    if (txt.length >= 120 && full) {
      let k = Math.min(full.length, txt.length);
      while (k > 0 && !full.endsWith(txt.slice(0, k))) k--;
      txt = k > 0 ? full + txt.slice(k) : full + ' ' + txt;
    }
    full = txt;
    events.push({ t: e.t, text: txt, isFinal });
    if (isFinal) full = '';
  }
  return events;
}

// Replays recognition events into a tracker. mode "legacy": every result through feed(), as the page did before
// (cumulative interims re-fed in full). mode "segment": interim/final through hear(). Returns the position log.
export function replay(tracker, events, mode = 'segment') {
  const posLog = [];
  let last = tracker.pos;
  for (const e of events) {
    if (e.restart && tracker.endSegment) { tracker.endSegment(); continue; }
    const r = mode === 'legacy' ? tracker.feed(e.text) : tracker.hear(e.text, e.isFinal);
    if (tracker.pos !== last) { posLog.push({ t: e.t, pos: tracker.pos, why: r.why }); last = tracker.pos; }
  }
  return posLog;
}
