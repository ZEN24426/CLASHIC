import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  PlatformNotImplementedError,
  getPlatformRuntime,
  hasPlatformRuntime,
  registerPlatformRuntime,
  resetPlatformRuntimeForTest
} from '../../entry/src/main/ets/platform/PlatformRuntime.ts';
import { createSingleKeyBackend } from '../../entry/src/main/ets/platform/PlatformStorageAdapter.ts';
import {
  CLASHIC_BRIDGE_CHANNEL,
  createBridgeRequest
} from '../../entry/src/main/ets/platform/PlatformBridgeContract.ts';
import { AndroidPlatformRuntimeStub } from '../../entry/src/main/ets/platform/android/AndroidPlatformAdapters.ts';

test('getPlatformRuntime fails explicitly before registration', () => {
  resetPlatformRuntimeForTest();
  assert.equal(hasPlatformRuntime(), false);
  assert.throws(
    () => getPlatformRuntime(),
    (err) => err instanceof PlatformNotImplementedError && err.platform === 'unknown'
  );
});

test('registerPlatformRuntime dispatches to active runtime and resets cleanly', async () => {
  resetPlatformRuntimeForTest();
  const data = new Map();
  const store = {
    async has(key) { return data.has(key); },
    async getString(key, def) { return data.has(key) ? data.get(key) : def; },
    async putString(key, value) { data.set(key, value); },
    async remove(key) { data.delete(key); },
    async flush() {}
  };
  const mockRuntime = {
    id: 'ohos',
    capabilities: {
      vpnExtension: true,
      sharedPreferencesGskv: true,
      documentPicker: true,
      hardwareKeystore: true,
      nativeCoreInfo: true,
      configInspection: true
    },
    storage: { async openKeyValueStore() { return store; } },
    filePicker: {
      async pickAndReadBytes() { return new Uint8Array([1, 2, 3]); },
      async pickAndOpenReader() { return null; }
    },
    vpn: {
      async prepareProtection() {},
      async start() { return { accepted: true, sessionId: 's1', reason: 'ok' }; },
      async stop() { return { requested: true, verifiedStopped: true, reason: 'stopped' }; },
      async status() { return { state: 'stopped', detail: 'idle' }; }
    },
    getHostPaths() { return { filesDir: '/f', cacheDir: '/c', configDir: '/cfg' }; }
  };

  registerPlatformRuntime(mockRuntime);
  assert.equal(hasPlatformRuntime(), true);
  assert.equal(getPlatformRuntime().id, 'ohos');
  assert.deepEqual(await getPlatformRuntime().filePicker.pickAndReadBytes(16), new Uint8Array([1, 2, 3]));

  const opened = await getPlatformRuntime().storage.openKeyValueStore('test', true);
  const backend = createSingleKeyBackend(opened, 'k1');
  assert.equal(await backend.read(), undefined);
  await backend.write('hello');
  assert.equal(await backend.read(), 'hello');

  resetPlatformRuntimeForTest();
  assert.equal(hasPlatformRuntime(), false);
});

test('AndroidPlatformRuntimeStub throws explicit not-implemented errors instead of faking success', async () => {
  const stub = new AndroidPlatformRuntimeStub();
  assert.equal(stub.id, 'android');
  assert.equal(stub.capabilities.vpnExtension, false);
  assert.equal(stub.capabilities.sharedPreferencesGskv, false);

  const expectNotImpl = (err, expectedMethod) =>
    err instanceof PlatformNotImplementedError &&
    err.platform === 'android' &&
    err.bridgeMethod === `${CLASHIC_BRIDGE_CHANNEL}/${expectedMethod}`;

  assert.throws(() => stub.getHostPaths(), (err) => expectNotImpl(err, 'host.getPaths'));
  await assert.rejects(() => stub.storage.openKeyValueStore('s', true), (err) => expectNotImpl(err, 'storage.open'));
  await assert.rejects(() => stub.filePicker.pickAndReadBytes(1024), (err) => expectNotImpl(err, 'picker.openDocumentBytes'));
  await assert.rejects(() => stub.filePicker.pickAndOpenReader(), (err) => expectNotImpl(err, 'picker.openDocumentBytes'));
  await assert.rejects(() => stub.vpn.prepareProtection(), (err) => expectNotImpl(err, 'vpn.prepare'));
  await assert.rejects(() => stub.vpn.start('{}'), (err) => expectNotImpl(err, 'vpn.start'));
  await assert.rejects(() => stub.vpn.stop(), (err) => expectNotImpl(err, 'vpn.stop'));
  await assert.rejects(() => stub.vpn.status(), (err) => expectNotImpl(err, 'vpn.status'));
});

test('createBridgeRequest produces versioned envelope', () => {
  const req = createBridgeRequest('core.launch', '{"embedMode":true}');
  assert.equal(req.protocolVersion, 1);
  assert.equal(req.method, 'core.launch');
  assert.equal(req.payloadJson, '{"embedMode":true}');
});
