// Google Drive Picker wiring, against a test double of the google.picker namespace. No network, no Google.
import test from 'node:test';
import assert from 'node:assert/strict';
import { buildPicker, pickedFiles, DRIVE_FILE_SCOPE } from '../src/drive.js';

function fakeGoogle() {
  const calls = [];
  class DocsView {
    constructor(id) { calls.push(['view', id]); }
    setIncludeFolders(v) { calls.push(['includeFolders', v]); return this; }
    setSelectFolderEnabled(v) { calls.push(['selectFolder', v]); return this; }
    setMode(m) { calls.push(['mode', m]); return this; }
  }
  class PickerBuilder {
    addView(v) { calls.push(['addView']); return this; }
    enableFeature(f) { calls.push(['feature', f]); return this; }
    setAppId(a) { calls.push(['appId', a]); return this; }
    setDeveloperKey(k) { calls.push(['key', k]); return this; }
    setOAuthToken(t) { calls.push(['token', t]); return this; }
    setTitle() { return this; }
    setCallback(cb) { this.cb = cb; return this; }
    build() { const cb = this.cb; return { setVisible() {}, fire: (d) => cb(d) }; }
  }
  const picker = {
    DocsView, PickerBuilder, ViewId: { DOCS: 'all' }, DocsViewMode: { LIST: 'list' }, Feature: { MULTISELECT_ENABLED: 'multi' },
    Response: { ACTION: 'action', DOCUMENTS: 'docs' }, Action: { PICKED: 'picked', CANCEL: 'cancel' },
    Document: { ID: 'id', NAME: 'name', MIME_TYPE: 'mimeType' },
  };
  return { google: { picker }, calls };
}

const cfg = { enabled: true, webClientId: 'web.apps.googleusercontent.com', apiKey: 'AIza-test', appId: '123456789012' };

test('Picker: drive.file scope, files only (folders visible but not selectable), multi-select, app id = project number', () => {
  const { google, calls } = fakeGoogle();
  buildPicker(google, cfg, 'tok', () => {});
  assert.equal(DRIVE_FILE_SCOPE, 'https://www.googleapis.com/auth/drive.file');
  assert.deepEqual(calls.find((c) => c[0] === 'selectFolder'), ['selectFolder', false]);
  assert.deepEqual(calls.find((c) => c[0] === 'includeFolders'), ['includeFolders', true]);
  assert.deepEqual(calls.find((c) => c[0] === 'feature'), ['feature', 'multi']);
  assert.deepEqual(calls.find((c) => c[0] === 'appId'), ['appId', '123456789012']);
  assert.deepEqual(calls.find((c) => c[0] === 'key'), ['key', 'AIza-test']);
  assert.deepEqual(calls.find((c) => c[0] === 'token'), ['token', 'tok']);
});

test('Picker: only picked files are passed on; folders, bad ids and cancel are dropped', () => {
  const { google } = fakeGoogle();
  let got = null;
  const p = buildPicker(google, cfg, 'tok', (f) => { got = f; });
  p.fire({ action: 'cancel' });
  assert.equal(got, null, 'cancel passes nothing');
  p.fire({ action: 'picked', docs: [
    { id: '1AbCdEfGhIjKlMnOp', name: 'Watchdog test plan', mimeType: 'application/vnd.google-apps.document' },
    { id: '1FolderIdXyz12345', name: 'A folder', mimeType: 'application/vnd.google-apps.folder' },
    { id: 'bad id!', name: 'x', mimeType: 'text/plain' },
  ] });
  assert.deepEqual(got, [{ id: '1AbCdEfGhIjKlMnOp', name: 'Watchdog test plan', mimeType: 'application/vnd.google-apps.document' }]);
});

test('Picker results carry ids, names and types only (no token, no content)', () => {
  const { google } = fakeGoogle();
  const f = pickedFiles({ docs: [{ id: '1AbCdEfGhIjKlMnOp', name: 'n', mimeType: 'm', url: 'https://docs.google.com/x', description: 'd' }] }, google.picker);
  assert.deepEqual(Object.keys(f[0]).sort(), ['id', 'mimeType', 'name']);
});
