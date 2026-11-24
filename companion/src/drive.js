// Google Drive, milestone 1: the user picks individual Drive files with the Google Picker; the companion passes
// their ids and names to the helper (paired loopback bridge), which reads their metadata with its own drive.file
// sign-in. Nothing loads from Google until the user clicks "Add Drive files" (and only when the helper has Drive
// on and connected). The Picker's access token stays in this page's memory only. File selection only: folders
// are shown for navigation but cannot be selected (folder access under drive.file is not documented).
export const DRIVE_FILE_SCOPE = 'https://www.googleapis.com/auth/drive.file';
const FOLDER = 'application/vnd.google-apps.folder';

// Builds the Picker from a `google` namespace (the real one, or a test double) and the helper's public settings.
export function buildPicker(google, cfg, token, onPicked) {
  const P = google.picker;
  const view = new P.DocsView(P.ViewId.DOCS).setIncludeFolders(true).setSelectFolderEnabled(false).setMode(P.DocsViewMode.LIST);
  return new P.PickerBuilder()
    .addView(view)
    .enableFeature(P.Feature.MULTISELECT_ENABLED)
    .setAppId(cfg.appId)               // the Cloud project number: what lets the helper read the picked files
    .setDeveloperKey(cfg.apiKey)
    .setOAuthToken(token)
    .setTitle('Pick files for Meeting Supporter (read-only, names and dates only)')
    .setCallback((data) => { if (data[P.Response.ACTION] === P.Action.PICKED) onPicked(pickedFiles(data, P)); })
    .build();
}

// Only files: anything that is a folder, or has no usable id, is dropped.
export function pickedFiles(data, P) {
  return (data[P.Response.DOCUMENTS] || [])
    .map((d) => ({ id: String(d[P.Document.ID] || ''), name: String(d[P.Document.NAME] || '').slice(0, 200), mimeType: String(d[P.Document.MIME_TYPE] || '').slice(0, 100) }))
    .filter((f) => /^[A-Za-z0-9_-]{10,200}$/.test(f.id) && f.mimeType !== FOLDER);
}

function loadScript(src) {
  return new Promise((resolve, reject) => {
    const s = document.createElement('script');
    s.src = src; s.async = true; s.onload = resolve; s.onerror = () => reject(new Error('could not load ' + src));
    document.head.append(s);
  });
}

let pickerToken = null;   // memory only; never stored, never sent to the helper

export async function setupDrive({ api, log, el }) {
  let cfg;
  try { cfg = await api('/api/drive-config'); } catch { return; }
  if (!cfg || !cfg.enabled) { el.hidden = true; return; }
  el.hidden = false;
  const btn = el.querySelector('button');
  btn.onclick = async () => {
    btn.disabled = true;
    try {
      await loadScript('https://accounts.google.com/gsi/client');
      await loadScript('https://apis.google.com/js/api.js');
      await new Promise((resolve) => self.gapi.load('picker', resolve));
      const token = pickerToken || await new Promise((resolve, reject) => {
        const tc = self.google.accounts.oauth2.initTokenClient({
          client_id: cfg.webClientId, scope: DRIVE_FILE_SCOPE,
          callback: (r) => (r && r.access_token ? resolve(r.access_token) : reject(new Error(r && r.error ? r.error : 'no token'))),
          error_callback: (e) => reject(new Error(e && e.type ? e.type : 'sign-in closed')),
        });
        tc.requestAccessToken();
      });
      pickerToken = token;
      buildPicker(self.google, cfg, token, async (files) => {
        if (!files.length) { log('Drive: nothing added (folders cannot be picked; pick files).', 'warn'); return; }
        const r = await api('/api/drive-picked', { files });
        log(`Drive: ${files.length} file(s) picked, ${r.added} new. The helper reads their names and dates only.`, 'ok');
      }).setVisible(true);
    } catch (e) { log('Drive: ' + e.message, 'bad'); }
    finally { btn.disabled = false; }
  };
}
