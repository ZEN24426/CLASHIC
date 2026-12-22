import { test } from 'node:test';
import assert from 'node:assert/strict';
import { VpnPanelController } from '../../entry/src/main/ets/vpn/VpnPanelController.ts';
import { VpnControlClient } from '../../entry/src/main/ets/vpn/VpnControlClient.ts';
import { startWithListenerChoice } from '../../entry/src/main/ets/vpn/ListenerConsentStart.ts';
import { ListenerConsentStore } from '../../entry/src/main/ets/subscription/ListenerConsentStore.ts';

const id = '0123456789abcdef0123456789abcdef';
const nextId = 'fedcba9876543210fedcba9876543210';
function deferred() { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; }
function fixture({ ready = true, dispatch, reconcileStop = true } = {}) {
  let status;
  let newRequests = 0;
  let storedChoice = '{"version":1,"approved":true}';
  const calls = [];
  const commands = [];
  const client = new VpnControlClient({
    newId: () => newRequests++ === 0 ? id : nextId,
    async reconcileStart() { calls.push('reconcile'); return true; },
    async reconcileStop() { return reconcileStop; },
    async writeCommand(value) { calls.push(value.action); commands.push(value); },
    async startExtension() { calls.push('extension'); if (dispatch) await dispatch.promise; },
    async confirmListenerGeneration(_command, current) { return current(); },
    async signalStop() { calls.push('signal'); },
    async readStatus() { calls.push('read'); return status; }
  });
  const store = new ListenerConsentStore({ async read() { return storedChoice; }, async write(value) { storedChoice = value; } });
  const panel = new VpnPanelController({ client, dispatchAllowed: () => ready,
    startWithSavedChoice: (index, timeout, isCurrent) => startWithListenerChoice(store, client, index, timeout, isCurrent) });
  return { panel, client, store, calls, commands, report(value) { status = value; } };
}

test('closed UI gate and missing group never read or lock consent or dispatch', async () => {
  const f = fixture({ ready: false });
  assert.equal(f.panel.phase, 'unverified');
  assert.equal(await f.panel.start(true, 0, 5000), 'unverified');
  assert.equal(await f.panel.refresh(), 'unverified');
  assert.equal(f.store.lockedForStart, false);
  assert.deepEqual(f.calls, []);
  const g = fixture();
  assert.equal(await g.panel.start(true, -1, 5000), 'unverified');
  assert.equal(await g.panel.start(false, 0, 5000), 'unverified');
  assert.equal(g.store.lockedForStart, false);
  assert.deepEqual(g.calls, []);
});

test('same consent snapshot is used, stale reports cannot claim activation', async () => {
  const f = fixture();
  assert.equal(await f.panel.start(true, 3, 5000), 'starting');
  assert.equal(f.store.lockedForStart, true);
  assert.deepEqual(f.calls.slice(0, 3), ['reconcile', 'start', 'extension']);
  f.report({ version: 1, id: 'ffffffffffffffffffffffffffffffff', phase: 'active' });
  assert.equal(await f.panel.refresh(), 'starting');
  f.report({ version: 1, id, phase: 'active' });
  assert.equal(await f.panel.refresh(), 'reported-active');
  assert.equal(f.panel.canStop(), true);
});

test('stop is not blocked behind a pending start and late active cannot revive it', async () => {
  const dispatch = deferred(); const f = fixture({ dispatch });
  const start = f.panel.start(true, 2, 5000);
  while (!f.calls.includes('extension')) await new Promise(resolve => setImmediate(resolve));
  const stop = f.panel.stop();
  assert.equal(await stop, 'stopping');
  assert.ok(f.calls.includes('stop'));
  dispatch.resolve(); await start;
  f.report({ version: 1, id, phase: 'active' });
  assert.notEqual(await f.panel.refresh(), 'reported-active');
});

test('same panel reconnects only after a confirmed stop and snapshots the updated choice', async () => {
  const f = fixture();
  await f.panel.start(true, 2, 5000);
  await f.panel.stop();
  assert.equal(f.panel.canStart(true, 2, 5000), false);
  assert.equal(f.panel.releaseListenerChoice(f.store), false);
  f.report({ version: 1, id, phase: 'cancelled' });
  assert.equal(await f.panel.refresh(), 'cancelled');
  assert.equal(f.panel.releaseListenerChoice(f.store), true);
  assert.equal(await f.store.setApproved(false), false);
  assert.equal(f.client.currentId, id);
  assert.equal(f.panel.canStart(true, 3, 6000), true);
  assert.equal(await f.panel.start(true, 3, 6000), 'starting');
  assert.equal(f.client.currentId, nextId);
  assert.equal(f.calls.filter(call => call === 'reconcile').length, 2);
  assert.deepEqual(f.commands.map(command => [command.id, command.action, command.groupIndex, command.listenerConsent]),
    [[id, 'start', 2, true], [id, 'stop', 2, true], [nextId, 'start', 3, false]]);
  f.report({ version: 1, id, phase: 'active' });
  assert.equal(await f.panel.refresh(), 'starting');
  f.report({ version: 1, id: nextId, phase: 'active' });
  assert.equal(await f.panel.refresh(), 'reported-active');
});

test('unconfirmed system stop keeps the listener choice locked and start gated behind recovery', async () => {
  const f = fixture({ reconcileStop: false });
  await f.panel.start(true, 0, 5000);
  await f.panel.stop();
  f.report({ version: 1, id, phase: 'cancelled' });
  assert.equal(await f.panel.refresh(), 'uncertain');
  assert.equal(f.panel.releaseListenerChoice(f.store), false);
  // uncertain 状态允许「尝试启动」——panel.start 会先走显式恢复；恢复无法
  // 确认停止（reconcileStop=false）时不得写新 command、不得离开 uncertain。
  assert.equal(f.panel.canStart(true, 0, 5000), true);
  assert.equal(await f.panel.start(true, 0, 5000), 'uncertain');
  assert.equal(f.store.lockedForStart, true);
  assert.deepEqual(f.commands.map(command => command.action), ['start', 'stop']);
});

test('a fresh page has no authority to infer an old session is stopped', async () => {
  const f = fixture();
  assert.equal(await f.panel.stop(), 'unverified');
  assert.equal(await f.panel.refresh(), 'unverified');
  assert.deepEqual(f.calls, []);
});

test('stop while reading consent prevents later start dispatch', async () => {
  const gate = deferred(); const calls = [];
  const client = new VpnControlClient({ newId: () => id, async reconcileStart() { calls.push('reconcile'); return true; },
    async reconcileStop() { return false; }, async writeCommand(value) { calls.push(value.action); },
    async startExtension() { calls.push('extension'); }, async signalStop() {}, async readStatus() {} });
  const store = new ListenerConsentStore({ async read() { await gate.promise; return undefined; }, async write() {} });
  const panel = new VpnPanelController({ client, dispatchAllowed: () => true,
    startWithSavedChoice: (index, timeout, current) => startWithListenerChoice(store, client, index, timeout, current) });
  const starting = panel.start(true, 0, 5000);
  assert.equal(panel.canStop(), true);
  assert.equal(panel.releaseListenerChoice(store), false);
  assert.equal(await panel.stop(), 'unverified');
  gate.resolve(); await starting;
  assert.deepEqual(calls, []);
  assert.equal(panel.releaseListenerChoice(store), true);
  assert.equal(await store.load(), false);
});

test('leaving the page cancels an undispatched consent read', async () => {
  const gate = deferred(); const calls = [];
  const client = new VpnControlClient({ newId: () => id, async reconcileStart() { calls.push('reconcile'); return true; },
    async reconcileStop() { return false; }, async writeCommand(value) { calls.push(value.action); },
    async startExtension() { calls.push('extension'); }, async signalStop() {}, async readStatus() {} });
  const store = new ListenerConsentStore({ async read() { await gate.promise; return undefined; }, async write() {} });
  const panel = new VpnPanelController({ client, dispatchAllowed: () => true,
    startWithSavedChoice: (index, timeout, current) => startWithListenerChoice(store, client, index, timeout, current) });
  const starting = panel.start(true, 0, 5000);
  panel.cancelUndispatched(); gate.resolve(); await starting;
  assert.deepEqual(calls, []);
});
