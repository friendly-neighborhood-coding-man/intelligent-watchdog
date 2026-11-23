import test from 'node:test';
import assert from 'node:assert/strict';
import { needsOnDeviceInference as needs } from '../src/preflight.js';

const positive = [
  'Could you pull up the Q3 budget report?',
  'Where did I save the presentation from Friday?',
  'Can we find the latest IEA electricity forecast?',
  'Could you pull up the Q3 budget report again?',
  'Can you open the contract?',
  'What is the current exchange rate?',
  'Please screen share the plan.',
  'Can someone send the budget?',
  'Do we have the current deck?',
  'Please look up the latest news.',
  'Have it handy?',
  'Put it on the screen.',
];
const negative = [
  'Good morning, everyone.',
  'Morning. Thanks for joining on short notice.',
  "Let's review last quarter's performance.",
  'Sure. Revenue came in a little above plan, and costs were flat.',
  'The report was really well received by the board.',
  "Give me a second, I'm looking for it.",
  "I think it's in the shared decks folder.",
  'Good idea, that would help with the energy cost line.',
  "Thank you, let's move to the next slide.",
  'This slide shows the hiring plan for next year.',
  'Great. Let us wrap up and follow up by email.',
  '',
];
test('all explicitly actionable examples still reach Nano', () => {
  for (const line of positive) assert.equal(needs(line), true, line);
});
test('ordinary non-request transcript lines skip the expensive model', () => {
  for (const line of negative) assert.equal(needs(line), false, line);
});
test('unusual input fails open', () => {
  for (const value of [null, undefined, {}, 3]) assert.equal(needs(value), true);
});
