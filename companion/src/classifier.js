// Intent classification for one short transcript event. Pure functions: tested in Node (tests/companion.tests.mjs).
// The model only proposes { action, query }; the Windows helper's deterministic policy decides what happens.
import { Schema } from 'firebase/ai';

export const ACTIONS = ['NO_ACTION', 'LOCAL_FILE_SEARCH', 'WEB_SEARCH'];

// Structured output for the on-device model (Chrome Prompt API responseConstraint, via Firebase AI Logic).
export const intentSchema = Schema.object({
  properties: {
    action: Schema.enumString({ enum: ACTIONS }),
    query: Schema.string({ description: 'Short search words taken from the utterance, or empty.' }),
  },
});

// Chrome expects plain JSON Schema; Firebase's Schema adds "nullable", which JSON Schema does not have.
export function toJsonSchema(schema) {
  const strip = (o) => {
    if (Array.isArray(o)) return o.map(strip);
    if (o && typeof o === 'object') {
      const out = {};
      for (const [k, v] of Object.entries(o)) if (k !== 'nullable') out[k] = strip(v);
      return out;
    }
    return o;
  };
  const js = strip(typeof schema.toJSON === 'function' ? schema.toJSON() : schema);
  js.additionalProperties = false;
  if (js.properties && js.properties.query) js.properties.query.maxLength = 80;
  return js;
}

export const SYSTEM_PROMPT = [
  'You label one line from a live English meeting transcript. Reply with JSON only.',
  'Choose LOCAL_FILE_SEARCH only when someone explicitly asks to open, pull up, find, show or share an existing file or document, or asks where a file was saved.',
  'Choose WEB_SEARCH only when someone explicitly asks to look up recent or public information that is not in their own files.',
  'Choose NO_ACTION for everything else: greetings, discussion, opinions, a report merely being mentioned, moving to the next slide, thanks.',
  'When unsure, choose NO_ACTION.',
  'query: for LOCAL_FILE_SEARCH or WEB_SEARCH, 2 to 6 words copied from the line that name the thing to find. For NO_ACTION, an empty string.',
  'Public facts, forecasts, prices, news or statistics from outside organisations are WEB_SEARCH, not LOCAL_FILE_SEARCH.',
  'Label only the line to label, not the previous line.',
  'Examples:',
  '"Can you open the vendor contract?" -> {"action":"LOCAL_FILE_SEARCH","query":"vendor contract"}',
  '"Could you look up today\'s euro exchange rate?" -> {"action":"WEB_SEARCH","query":"euro exchange rate today"}',
  '"Let\'s go through the budget next week." -> {"action":"NO_ACTION","query":""}',
  '"Give me a minute, I\'m looking for it." -> {"action":"NO_ACTION","query":""}',
].join('\n');

export function buildPrompt(event) {
  const ctx = (event.context || '').slice(0, 300);
  const line = (event.text || '').slice(0, 400);
  return (ctx ? `Previous line: ${ctx}\n` : '') + `Line to label (${event.speaker === 'Me' ? 'the user' : 'another participant'}): ${line}`;
}

// Strict parse of the model's text. Anything off-schema becomes NO_ACTION with a reason, never an action.
export function parseIntent(text) {
  if (typeof text !== 'string' || !text.trim()) return { ok: false, action: 'NO_ACTION', query: '', error: 'empty' };
  let s = text.trim();
  const fence = s.match(/^```(?:json)?\s*([\s\S]*?)\s*```$/);
  if (fence) s = fence[1];
  let o;
  try { o = JSON.parse(s); } catch (e) { return { ok: false, action: 'NO_ACTION', query: '', error: 'invalid json' }; }
  if (!o || typeof o !== 'object' || Array.isArray(o)) return { ok: false, action: 'NO_ACTION', query: '', error: 'not an object' };
  if (!ACTIONS.includes(o.action)) return { ok: false, action: 'NO_ACTION', query: '', error: 'unknown action' };
  if (o.query != null && typeof o.query !== 'string') return { ok: false, action: 'NO_ACTION', query: '', error: 'query not a string' };
  const query = (o.query || '').replace(/[\u0000-\u001f]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 80);
  return { ok: true, action: o.action, query };
}

// Privacy guard. firebase/ai sends ONLY_ON_DEVICE requests to the cloud when the browser has no
// LanguageModel global (no Chrome adapter is created), so this must hold before any inference call.
export function onDeviceApiPresent(globalObj) {
  return !!(globalObj && typeof globalObj.LanguageModel === 'function' || (globalObj && globalObj.LanguageModel && typeof globalObj.LanguageModel.availability === 'function'));
}
