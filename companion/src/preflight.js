// Conservative local preflight for transcript lines.
// The Windows IntentPolicy cannot authorize an action unless one of its FileCue/WebCue
// expressions matches the utterance. This *overinclusive* list contains every possible
// lead word used by those cue expressions. If none appears, Nano cannot produce an
// action that the policy would allow, so we can skip inference entirely.
// Keep this list in sync with FileCue/WebCue in src/TrialCore.cs. When in doubt, infer.
const POSSIBLE_CUE = /\b(?:pull|bring|open|find|show|share|where|do|can|look|dig|locate|have|put|screen|search|google|check|what|latest|current|recent|today|forecast|news|how|who|when)\b/i;

export function needsOnDeviceInference(text) {
  // Fail open: unexpected inputs go to the model rather than being silently dropped.
  if (typeof text !== 'string') return true;
  if (!text.trim()) return false;
  return POSSIBLE_CUE.test(text);
}
