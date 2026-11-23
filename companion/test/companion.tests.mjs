// Node tests for the companion's pure modules: teleprompter alignment and intent parsing / schema.
// Run: cd companion; npm test
import test from 'node:test';
import assert from 'node:assert/strict';
import { ScriptTracker } from '../src/align.js';
import { parseIntent, toJsonSchema, intentSchema, buildPrompt, onDeviceApiPresent, ACTIONS } from '../src/classifier.js';
import { extractGrounding } from '../src/web.js';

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
