// Node tests for the companion's pure modules: teleprompter alignment and intent parsing / schema.
// Run: cd companion; npm test
import test from 'node:test';
import assert from 'node:assert/strict';
import { ScriptTracker } from '../src/align.js';
import { paragraphVerdicts, bigJumps, rebuildResults } from './tp-metrics.mjs';
import { parseIntent, toJsonSchema, intentSchema, buildPrompt, onDeviceApiPresent, ACTIONS } from '../src/classifier.js';
import { extractGrounding, runWebSearch, ensureAppCheck } from '../src/web.js';
import { InferenceMode } from 'firebase/ai';

const SCRIPT = `Good morning everyone and thank you for joining this quarterly review.

Revenue for the third quarter came in slightly above plan, driven by strong renewals in the enterprise segment.

Operating costs were flat compared with the second quarter, although energy prices remain a risk for next year.

We plan to hire twelve engineers in the first half, mostly for the platform team in Lisbon.

Finally, the board approved the new travel policy, which takes effect in January.

Thank you, and let's open the floor for questions.`;

const wordsOf = (t, i, n) => t.words.slice(i, i + n).map((w) => w.text).join(' ');
const paraStart = (t, p) => t.paragraphs[p].start;

test('sequential speech advances through the script', () => {
  const t = new ScriptTracker(SCRIPT);
  let r = t.feed('good morning everyone and thank you');
  assert.ok(r.moved && t.pos >= 5 && t.pos <= 8, `pos ${t.pos}`);
  r = t.feed('for joining this quarterly review');
  assert.ok(t.pos >= 11 && t.pos <= 13, `pos ${t.pos}`);
  r = t.feed('revenue for the third quarter came in slightly above plan');
  assert.equal(t.paraOf(t.pos), 1);
  assert.ok(t.pos > paraStart(t, 1) + 6);
});

test('ASR errors and homophones still match (phonetic tokens)', () => {
  const t = new ScriptTracker(SCRIPT);
  t.setPosition(paraStart(t, 1));
  t.feed('revenue four the 3rd quarter came in slightly a bove plan');
  assert.ok(t.pos > paraStart(t, 1) + 5, `pos ${t.pos}`);
});

test('silence holds the position', () => {
  const t = new ScriptTracker(SCRIPT);
  t.feed('good morning everyone and thank you for joining');
  const p = t.pos;
  for (let i = 0; i < 5; i++) assert.equal(t.feed('').moved, false);
  assert.equal(t.pos, p);
});

test('off-script speech does not move the script', () => {
  const t = new ScriptTracker(SCRIPT);
  t.feed('good morning everyone and thank you for joining this quarterly review');
  const p = t.pos;
  for (const s of ['sorry my camera froze for a second', 'can everyone hear me okay', 'let me share my screen']) {
    const r = t.feed(s);
    assert.equal(r.moved && Math.abs(t.pos - p) > 3, false, `moved to ${t.pos} on "${s}" (${r.why})`);
  }
  assert.ok(Math.abs(t.pos - p) <= 3);
});

test('a skipped paragraph is reacquired', () => {
  const t = new ScriptTracker(SCRIPT);
  t.feed('revenue for the third quarter came in slightly above plan');
  assert.equal(t.paraOf(t.pos), 1);
  // Speaker skips paragraphs 2 and 3 and goes straight to the travel policy.
  t.feed('finally the board approved the new travel policy');
  t.feed('which takes effect in january');
  assert.equal(t.paraOf(Math.max(0, t.pos - 1)), 4, `pos ${t.pos} "${wordsOf(t, t.pos - 3, 6)}"`);
});

test('a single keyword never causes a far jump', () => {
  const t = new ScriptTracker(SCRIPT);
  t.feed('good morning everyone');
  const p = t.pos;
  t.feed('january');
  t.feed('questions');
  assert.ok(t.pos - p < 10, `jumped to ${t.pos}`);
});

test('manual repositioning, then tracking continues from there', () => {
  const t = new ScriptTracker(SCRIPT);
  t.setPosition(paraStart(t, 3));
  assert.equal(t.pos, paraStart(t, 3));
  t.feed('we plan to hire twelve engineers in the first half');
  assert.equal(t.paraOf(t.pos), 3);
  assert.ok(t.pos > paraStart(t, 3) + 6);
});

// ---- recognition-event handling (Chrome interim results are cumulative), replayed deterministically
const cumulative = (s) => { const w = s.split(' '); return w.map((_, i) => w.slice(0, i + 1).join(' ')); };
function say(t, utterances) {   // interim per word, then the final, as Chrome delivers them; returns the position log
  const log = [];
  for (const u of utterances) {
    for (const x of cumulative(u)) { const r = t.hear(x, false); if (r.moved) log.push({ pos: t.pos, why: r.why }); }
    const r = t.hear(u, true); if (r.moved) log.push({ pos: t.pos, why: r.why });
  }
  return log;
}

test('cumulative interim results enter the recent-speech buffer once', () => {
  const t = new ScriptTracker(SCRIPT);
  say(t, ['good morning everyone and thank you for joining this quarterly review']);
  assert.equal(new Set(t.heard).size, t.heard.length, `buffer has repeated copies: ${t.heard.join(' ')}`);
  assert.ok(t.pos >= 10, `pos ${t.pos}`);
  const r = t.hear('good morning everyone and thank you for joining this quarterly review', true);
  assert.equal(r.moved, false, 're-sending a result without new words never moves the highlight');
});

test('one recognised word cannot jump the highlight ahead', () => {
  const t = new ScriptTracker(SCRIPT);
  t.setPosition(paraStart(t, 4));                 // at "Finally ..."
  const p = t.pos;
  const r = t.hear('we', false);                  // first interim of a repeated earlier sentence
  assert.ok(t.pos - p <= 4, `moved ${t.pos - p} words on one word (${r.why})`);
});

test('going back further than the local look-back is reacquired (repeated passage)', () => {
  const t = new ScriptTracker(SCRIPT);
  t.setPosition(paraStart(t, 4));
  const log = say(t, ['we plan to hire twelve engineers in the first half']);
  assert.equal(t.paraOf(Math.max(0, t.pos - 1)), 3, `pos ${t.pos}`);
  assert.ok(log.some((m) => m.why === 'reacquired'), JSON.stringify(log));
});

test('a recognizer restart drops the unfinished interim; the next utterance tracks normally', () => {
  const t = new ScriptTracker(SCRIPT);
  t.setPosition(paraStart(t, 1));
  t.hear('revenue for the third', false);
  t.endSegment();                                  // onstart after Chrome's onend restart
  say(t, ['quarter came in slightly above plan driven by strong renewals']);
  assert.equal(t.paraOf(t.pos), 1);
  assert.ok(t.pos > paraStart(t, 1) + 12, `pos ${t.pos}`);
});

test('late start with ASR errors: the paragraph is followed word by word, not crossed in one jump', () => {
  const t = new ScriptTracker(SCRIPT);              // highlight at the top; reader starts at paragraph 2
  const log = say(t, ['revenue for the cert third quarter came in slightly of a plan driven by strong renewals and enterprise segment']);
  const v = paragraphVerdicts(t.paragraphs, log, [1]);
  assert.equal(v[1].crossed || t.pos >= t.paragraphs[1].end, true);
  assert.ok(v[1].followed >= 0.6, JSON.stringify(v[1]));
  assert.ok(bigJumps(log, 15).length === 0, JSON.stringify(bigJumps(log, 15)));
});

test('evaluation keeps crossed, followed and correctly reacquired apart', () => {
  const t = new ScriptTracker(SCRIPT);
  const log = say(t, [
    'good morning everyone and thank you for joining this quarterly review',
    'revenue for the third quarter came in slightly above plan driven by strong renewals in the enterprise segment',
    'we plan to hire twelve engineers in the first half mostly for the platform team in lisbon',   // paragraph 3 skipped
  ]);
  const v = paragraphVerdicts(t.paragraphs, log, [0, 1, 3]);
  assert.equal(v[1].verdict, 'followed');
  assert.equal(v[2].crossed, true, 'the skipped paragraph is crossed');
  // Known limit: the first words of the next paragraph can creep up to SHORT_MOVE words into the skipped one
  // before the reacquire, so it is 'crossed, barely followed', never 'followed'.
  assert.ok(v[2].followed < 0.3, JSON.stringify(v[2]));
  assert.notEqual(v[2].verdict, 'followed');
  assert.equal(v[3].reacquired, true);
  assert.equal(v[3].reacquiredCorrectly, true, JSON.stringify(v[3]));
  // The same moves judged against a reader who did NOT skip: reacquiring paragraph 4 is then not "correct".
  assert.equal(paragraphVerdicts(t.paragraphs, log, [0, 1, 2, 3])[2].wasRead, true);
});

test('rebuilding truncated recognition logs (live harness shows only the last 120 characters)', () => {
  const long = 'revenue for the third quarter came in slightly above plan driven by strong renewals in the enterprise segment operating costs were flat';
  const ev = rebuildResults([
    { t: 1, h: `hearing: "${long.slice(0, 100)}" -> local` },
    { t: 2, h: `hearing: "${long.slice(-120)}" -> local` },
    { t: 3, h: `heard: "${long.slice(-120)}" -> local` },
    { t: 4, h: 'hearing: "we plan" -> local' },
  ]);
  assert.equal(ev[1].text, long);
  assert.equal(ev[2].isFinal, true);
  assert.equal(ev[3].text, 'we plan');
});

// ---- cloud web search, mocked: no Firebase project, no network, no paid call
test('cloud search: only the short approved query is sent, in-cloud mode with Google Search grounding', async () => {
  let seen = null, prompt = null;
  const fake = (ai, params) => { seen = params; return { generateContent: async (p) => { prompt = p; return { response: { text: () => 'About 3% growth.', candidates: [{ groundingMetadata: { groundingChunks: [{ web: { uri: 'https://www.iea.org/x', title: 'IEA' } }], groundingSupports: [{}] } }] } }; } }; };
  const r = await runWebSearch({}, 'latest IEA electricity forecast', 'some-model', fake);
  assert.equal(seen.mode, InferenceMode.ONLY_IN_CLOUD);
  assert.equal(seen.inCloudParams.model, 'some-model');
  assert.deepEqual(seen.inCloudParams.tools, [{ googleSearch: {} }]);
  assert.ok(prompt.endsWith('Question: latest IEA electricity forecast') && prompt.length < 140, prompt);
  assert.equal(r.grounded, true);
  assert.deepEqual(r.sources, [{ title: 'IEA', uri: 'https://www.iea.org/x' }]);
});

test('cloud search: no grounding metadata means no citations, and URLs in the answer text are not made into sources', async () => {
  const fake = () => ({ generateContent: async () => ({ response: { text: () => 'See https://made-up.example/report for details.', candidates: [{}] } }) });
  const r = await runWebSearch({}, 'q', 'm', fake);
  assert.equal(r.grounded, false);
  assert.deepEqual(r.sources, []);
  const partial = extractGrounding({ candidates: [{ groundingMetadata: { groundingChunks: [{ web: { uri: 'https://a.example', title: 'A' } }, { web: { uri: 'http://plain.example' } }] } }] });
  assert.equal(partial.grounded, false, 'sources without grounding supports are not "verified"');
  assert.deepEqual(partial.sources.map((s) => s.uri), ['https://a.example']);
});

test('cloud search: missing model, API errors and offline fail as errors (no fabricated result)', async () => {
  let called = false;
  await assert.rejects(runWebSearch({}, 'q', '', () => { called = true; }), /no web model configured/);
  assert.equal(called, false);
  const failing = () => ({ generateContent: async () => { throw new Error('[403] App Check token is invalid'); } });
  await assert.rejects(runWebSearch({}, 'q', 'm', failing), /App Check/);
  const offline = () => ({ generateContent: async () => { throw new TypeError('Failed to fetch'); } });
  await assert.rejects(runWebSearch({}, 'q', 'm', offline), /Failed to fetch/);
});

test('cloud search: App Check misconfiguration is reported clearly, before any network use', async () => {
  globalThis.self = globalThis;
  globalThis.location = { hostname: 'localhost' };
  await assert.rejects(ensureAppCheck({}, {}), /App Check is not configured/);
  await assert.rejects(ensureAppCheck({}, { recaptchaEnterpriseSiteKey: 'k' }), /debug provider/);
  delete globalThis.location;
});

test('intent parser: valid, fenced and malformed outputs', () => {
  assert.deepEqual(parseIntent('{"action":"LOCAL_FILE_SEARCH","query":"Q3 budget report"}'), { ok: true, action: 'LOCAL_FILE_SEARCH', query: 'Q3 budget report' });
  assert.equal(parseIntent('```json\n{"action":"NO_ACTION","query":""}\n```').ok, true);
  for (const bad of ['', 'Sure! LOCAL_FILE_SEARCH', '[]', '{"action":"DELETE","query":"x"}', '{"action":"WEB_SEARCH","query":42}', 'null']) {
    const r = parseIntent(bad);
    assert.equal(r.ok, false, bad);
    assert.equal(r.action, 'NO_ACTION', bad);
  }
  assert.equal(parseIntent('{"action":"WEB_SEARCH","query":"' + 'x'.repeat(200) + '"}').query.length, 80);
});

test('responseConstraint is plain JSON Schema with the three actions only', () => {
  const s = toJsonSchema(intentSchema);
  assert.equal(s.type, 'object');
  assert.deepEqual(s.properties.action.enum, ACTIONS);
  assert.deepEqual(new Set(s.required), new Set(['action', 'query']));
  assert.equal(s.additionalProperties, false);
  assert.equal(JSON.stringify(s).includes('nullable'), false);
});

test('prompt carries only the current line and one line of context', () => {
  const p = buildPrompt({ speaker: 'Them', text: 'Could you pull up the Q3 budget report?', context: 'Good morning.' + ' x'.repeat(500) });
  assert.ok(p.length < 800);
  assert.match(p, /another participant/);
});

test('privacy guard: no LanguageModel global means no inference', () => {
  assert.equal(onDeviceApiPresent({}), false);
  assert.equal(onDeviceApiPresent({ LanguageModel: { availability() {} } }), true);
});

test('grounding: sources need https and supports; otherwise not verified', () => {
  const g = extractGrounding({ candidates: [{ groundingMetadata: { groundingChunks: [{ web: { uri: 'https://example.org/a', title: 'A' } }, { web: { uri: 'javascript:alert(1)', title: 'bad' } }], groundingSupports: [{}], searchEntryPoint: { renderedContent: '<div>chips</div>' } } }] });
  assert.equal(g.grounded, true);
  assert.equal(g.sources.length, 1);
  assert.equal(g.searchEntryPointHtml, '<div>chips</div>');
  assert.equal(extractGrounding({ candidates: [{}] }).grounded, false);
});
