// Network guard for cloud AI. Firebase AI Logic 13.4.0 sends a request to the cloud even in ONLY_ON_DEVICE mode
// when `LanguageModel` is missing at the moment the model is created (chromeAdapterFactory returns no adapter, and
// callCloudOrDevice then calls the cloud). The companion checks for that first, but this guard stops any such
// request before it leaves the page: a request to a cloud Gemini endpoint is refused unless it is the one
// approved cloud web search in progress, with that search's own model name in the URL.
const CLOUD_AI = [/^https:\/\/firebasevertexai\.googleapis\.com\//, /^https:\/\/generativelanguage\.googleapis\.com\//, /^https:\/\/[a-z0-9-]*aiplatform\.googleapis\.com\//];
// The on-device classifier's cloud parameters name this model: any cloud fallback of the classifier carries it in
// its URL and is always blocked, even while a web search is running.
export const NEVER_CLOUD_MODEL = 'watchdog-on-device-only';

let allowance = null;   // { model, left } while one approved web search runs
export const blocked = [];

export function urlOf(input) { return typeof input === 'string' ? input : input && input.url ? input.url : String(input); }

export function isCloudAI(url) { return CLOUD_AI.some((r) => r.test(url)); }

export function decide(url) {
  if (!isCloudAI(url)) return null;
  if (url.includes(NEVER_CLOUD_MODEL)) return 'on-device classifier tried to reach the cloud';
  if (!allowance || allowance.left <= 0) return 'no approved cloud web search in progress';
  if (!url.includes('/models/' + allowance.model + ':')) return 'not the approved web search model';
  allowance.left--;
  return null;
}

export function installNetGuard(g = globalThis, log = () => {}) {
  if (g.__wdNetGuard) return;
  const orig = g.fetch.bind(g);
  g.fetch = (input, init) => {
    const url = urlOf(input);
    const why = decide(url);
    if (why) {
      blocked.push({ t: Date.now(), why });
      log('Blocked a cloud AI request before it left this page: ' + why, 'bad');
      return Promise.reject(new Error('blocked by Watchdog: ' + why));
    }
    return orig(input, init);
  };
  g.__wdNetGuard = true;
}

// Runs fn with exactly one cloud call to `model` allowed.
export async function withCloudSearch(model, fn) {
  if (allowance) throw new Error('another cloud web search is in progress');
  allowance = { model, left: 1 };
  try { return await fn(); } finally { allowance = null; }
}
