import { test } from 'node:test';
import assert from 'node:assert/strict';
import { CoreSettingsStore, DEFAULT_CORE_SETTINGS, coreSettingsOverlayLines,
  formatCoreSettings, parseCoreSettings, patchCoreYamlOverlay } from '../../entry/src/main/ets/subscription/CoreSettingsOverlay.ts';

const ipv6On = { ...DEFAULT_CORE_SETTINGS, ipv6: true };

test('overlay lines never contain an explicit ipv6 key, even when the stored setting is true', () => {
  const lines = coreSettingsOverlayLines(ipv6On);
  assert.equal(lines.length, 3);
  for (const line of lines) assert.ok(!line.startsWith('ipv6:'));
});

test('overlay does not strip a document-owned top-level ipv6 line', () => {
  const doc = 'ipv6: false\nproxies: []\n';
  const patched = patchCoreYamlOverlay(doc, coreSettingsOverlayLines(DEFAULT_CORE_SETTINGS));
  assert.ok(patched.includes('ipv6: false'));
});

test('overlay replaces managed keys at the document head and drops old definitions', () => {
  const doc = 'log-level: silent\nunified-delay: false\ntcp-concurrent: false\nproxies: []\n';
  const patched = patchCoreYamlOverlay(doc, coreSettingsOverlayLines(DEFAULT_CORE_SETTINGS));
  const head = patched.split('\n').slice(0, 3);
  assert.deepEqual(head, ['log-level: info', 'unified-delay: true', 'tcp-concurrent: true']);
  assert.ok(!patched.includes('log-level: silent'));
  assert.ok(patched.includes('proxies: []'));
});

test('overlay inserts after a leading document separator', () => {
  const doc = '---\nproxies: []\n';
  const patched = patchCoreYamlOverlay(doc, coreSettingsOverlayLines(DEFAULT_CORE_SETTINGS));
  assert.equal(patched.split('\n')[0], '---');
  assert.equal(patched.split('\n')[1], 'log-level: info');
});

test('legacy stored payload with ipv6 true keeps parsing and round-trips canonically', () => {
  const legacy = '{"version":1,"logLevel":"info","ipv6":true,"unifiedDelay":true,"tcpConcurrent":true}';
  const settings = parseCoreSettings(legacy);
  assert.equal(settings.ipv6, true);
  assert.equal(formatCoreSettings(settings), legacy);
});

test('malformed stored payload is rejected, not defaulted', () => {
  assert.throws(() => parseCoreSettings('{"version":1}'));
  assert.throws(() => parseCoreSettings(''));
  assert.throws(() => parseCoreSettings('{"version":2,"logLevel":"info","ipv6":false,"unifiedDelay":true,"tcpConcurrent":true}'));
});

test('store save/load round-trips a legacy ipv6 true value unchanged', async () => {
  let written;
  const backend = { async read() { return written; }, async write(value) { written = value; } };
  const store = new CoreSettingsStore(backend);
  const saved = await store.save(ipv6On);
  assert.equal(saved.ipv6, true);
  const reloaded = await store.load();
  assert.equal(reloaded.ipv6, true);
  assert.deepEqual(reloaded, ipv6On);
});

test('store surfaces a malformed backend value instead of silently defaulting', async () => {
  const backend = { async read() { return 'not-json'; }, async write() {} };
  const store = new CoreSettingsStore(backend);
  await assert.rejects(() => store.load());
});
