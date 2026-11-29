// The network guard against the REAL installed Firebase AI Logic SDK (13.4.0), with no network: a recording fake
// fetch stands in for the network, so any request the SDK tries is seen (and must be refused) before it leaves.
import test from 'node:test';
import assert from 'node:assert/strict';

const sent = [];
globalThis.fetch = async (input) => { sent.push(String(input && input.url ? input.url : input)); return new Response('{}', { status: 500 }); };
const { installNetGuard, withCloudSearch, NEVER_CLOUD_MODEL, blocked } = await import('../src/netguard.js');
installNetGuard(globalThis);
const { initializeApp } = await import('firebase/app');
const { getAI, getGenerativeModel, GoogleAIBackend, InferenceMode } = await import('firebase/ai');
const app = initializeApp({ apiKey: 'synthetic-not-a-key', projectId: 'synthetic', appId: '1:1:web:1' }, 'guard-test');
const ai = getAI(app, { backend: new GoogleAIBackend() });

test('SDK behaviour (reproduced): ONLY_ON_DEVICE without LanguageModel tries the CLOUD; the guard refuses it before it leaves', async () => {
  delete globalThis.LanguageModel;
  const m = getGenerativeModel(ai, { mode: InferenceMode.ONLY_ON_DEVICE, inCloudParams: { model: NEVER_CLOUD_MODEL } });
  const before = sent.length;
  await assert.rejects(m.generateContent('Could you pull up the Q3 budget report?'), /blocked by Watchdog|on-device classifier/);
  assert.equal(sent.length, before, 'no request reached the network');
  assert.ok(blocked.at(-1).why.includes('on-device classifier'), JSON.stringify(blocked.at(-1)));
});

test('even during an approved web search, the classifier cloud fallback stays blocked', async () => {
  const m = getGenerativeModel(ai, { mode: InferenceMode.ONLY_ON_DEVICE, inCloudParams: { model: NEVER_CLOUD_MODEL } });
  const before = sent.length;
  await withCloudSearch('synthetic-web-model', async () => {
    await assert.rejects(m.generateContent('meeting line'), /blocked/);
  });
  assert.equal(sent.length, before);
});

test('cloud model calls without an approved search are refused; the approved one passes exactly once', async () => {
  const web = getGenerativeModel(ai, { mode: InferenceMode.ONLY_IN_CLOUD, inCloudParams: { model: 'synthetic-web-model' } });
  let before = sent.length;
  await assert.rejects(web.generateContent('latest IEA electricity forecast'), /blocked by Watchdog/);
  assert.equal(sent.length, before, 'refused without an approved search');
  before = sent.length;
  await withCloudSearch('synthetic-web-model', async () => {
    await assert.rejects(web.generateContent('latest IEA electricity forecast'));   // reaches the fake network (500)
    await assert.rejects(web.generateContent('second call'), /blocked by Watchdog/);
  });
  assert.equal(sent.length, before + 1, 'exactly one request let through');
  assert.ok(sent.at(-1).includes('/models/synthetic-web-model:generateContent'), sent.at(-1));
});

test('a different model name than the approved one is refused', async () => {
  const other = getGenerativeModel(ai, { mode: InferenceMode.ONLY_IN_CLOUD, inCloudParams: { model: 'other-model' } });
  const before = sent.length;
  await withCloudSearch('synthetic-web-model', async () => { await assert.rejects(other.generateContent('x'), /not the approved/); });
  assert.equal(sent.length, before);
});

test('non-AI requests (the helper bridge) are untouched', async () => {
  const before = sent.length;
  await fetch('http://localhost:47613/api/health');
  assert.equal(sent.length, before + 1);
});
