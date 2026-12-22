import { test } from 'node:test';
import assert from 'node:assert/strict';
import { CorePacketEngine } from '../../entry/src/main/ets/vpn/CorePacketEngine.ts';
import { VpnSession } from './VpnSession.ts';

function deferred() {
  let resolve;
  const promise = new Promise(r => { resolve = r; });
  return { promise, resolve };
}
function bindings(overrides = {}) {
  const calls = [];
  const operations = {
    assertReady() { calls.push('guard'); },
    async lifecycleEpoch() { calls.push('epoch'); return '9007199254740993'; },
    async launch(epoch) { calls.push(`launch:${epoch}`); return 1; },
    async startTun(fd, epoch) { calls.push(`attach:${fd}:${epoch}`); return 1; },
    async cancelLifecycle() { calls.push('cancel'); return '9007199254740994'; },
    async stopChecked(epoch) { calls.push(`stop:${epoch}`); return 0; },
    ...overrides
  };
  return { calls, operations };
}
function system(calls) {
  return { async create() { calls.push('create'); return 12; }, async destroy() { calls.push('destroy'); } };
}

test('readiness gate rejects before native calls or creating a system VPN', async () => {
  const x = bindings({ assertReady() { x.calls.push('guard'); throw Error('private'); } });
  const session = new VpnSession(system(x.calls), new CorePacketEngine(x.operations, 100));
  await assert.rejects(session.start(), /^Error: core preparation failed$/);
  assert.deepEqual(x.calls, ['guard']);
});

test('preserves exact epoch for launch and borrowed attach and destroys after verified stop', async () => {
  const x = bindings();
  const session = new VpnSession(system(x.calls), new CorePacketEngine(x.operations, 100));
  await session.start();
  assert.equal(session.state, 'active');
  assert.deepEqual(x.calls, ['guard','epoch','launch:9007199254740993','create','attach:12:9007199254740993']);
  await session.stop();
  assert.deepEqual(x.calls.slice(-3), ['cancel','stop:9007199254740994','destroy']);
  assert.equal(session.state, 'idle');
});

test('cancel while epoch snapshot pending never dispatches launch or creates VPN', async () => {
  const pending = deferred();
  const x = bindings({ async lifecycleEpoch() { x.calls.push('epoch'); return pending.promise; } });
  const session = new VpnSession(system(x.calls), new CorePacketEngine(x.operations, 100));
  const starting = session.start();
  await new Promise(resolve => setImmediate(resolve));
  const stopping = session.stop();
  pending.resolve('2');
  await assert.rejects(starting, /preparation failed/);
  await stopping;
  assert.deepEqual(x.calls, ['guard','epoch']);
});

test('cancel concurrent with a dispatched launch checks core stop without creating a TUN', async () => {
  const pending = deferred();
  const x = bindings({ async launch(epoch) { x.calls.push(`launch:${epoch}`); return pending.promise; } });
  const session = new VpnSession(system(x.calls), new CorePacketEngine(x.operations, 100));
  const starting = session.start();
  await new Promise(resolve => setImmediate(resolve));
  const stopping = session.stop();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(x.calls.includes('cancel'), true);
  pending.resolve(1);
  await assert.rejects(starting, /preparation failed/);
  await stopping;
  assert.deepEqual(x.calls.slice(-2), ['cancel','stop:9007199254740994']);
  assert.equal(x.calls.includes('create'), false);
  assert.equal(x.calls.includes('destroy'), false);
});

test('cancel during TUN attach cannot destroy before a verified stop', async () => {
  const pending = deferred();
  const x = bindings({ async startTun(fd, epoch) { x.calls.push(`attach:${fd}:${epoch}`); return pending.promise; } });
  const session = new VpnSession(system(x.calls), new CorePacketEngine(x.operations, 100));
  const starting = session.start();
  await new Promise(resolve => setImmediate(resolve));
  const stopping = session.stop();
  assert.equal(x.calls.includes('destroy'), false);
  pending.resolve(1);
  await assert.rejects(starting, /attachment failed/);
  await stopping;
  assert.deepEqual(x.calls.slice(-3), ['cancel','stop:9007199254740994','destroy']);
});

test('invalid or failing epoch and launch hide underlying details', async () => {
  for (const replacement of [
    { lifecycleEpoch: async () => '01' },
    { launch: async () => { throw Error('private sensitive input'); } },
    { launch: async () => 0 },
  ]) {
    const x = bindings(replacement);
    const engine = new CorePacketEngine(x.operations, 100);
    await assert.rejects(engine.prepare(), /^Error: core preparation failed$/);
  }
});
