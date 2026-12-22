import test from 'node:test';
import assert from 'node:assert/strict';
import { VpnControlClient } from '../../entry/src/main/ets/vpn/VpnControlClient.ts';
import { VpnExtensionControl } from '../../entry/src/main/ets/vpn/VpnExtensionControl.ts';
import { VpnPanelController } from '../../entry/src/main/ets/vpn/VpnPanelController.ts';

const id = '1234567890abcdef1234567890abcdef';
const status = (phase) => ({ version: 1, id, phase });
async function until(fn) { for (let i = 0; i < 200 && !fn(); i++) await new Promise(resolve => setImmediate(resolve)); assert.ok(fn()); }
function deferred() { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; }
function fixture(options = {}) {
  let command; let status; let made = 0; let started = 0; let cancelled = 0; let consent;
  const extension = new VpnExtensionControl({
    async readCommand() { return command; }, async writeStatus(value) { status = value; },
    async claimListenerGeneration(request) { return request.id === id; },
    async dispatchListenerGeneration(_request, isCurrent, dispatch) { if (!isCurrent()) throw Error('stopped'); return await dispatch(); },
    async readDisabled() { return ['hk']; }, makeSession() {
      made++;
      return {
        async start(index, timeout, disabled, approved) { started++; consent = approved; assert.deepEqual([index, timeout, disabled], [2, 1000, ['hk']]); return options.start ? options.start() : 'active'; },
        async cancel() { cancelled++; return options.cancel ? options.cancel() : 'cancelled'; }
      };
    }
  });
  const client = new VpnControlClient({
    newId() { return id; }, async reconcileStart() { return true; }, async reconcileStop() { return options.reconcileStop ? options.reconcileStop() : true; },
    async writeCommand(value) { command = value; }, async startExtension() { if (options.dispatch) await options.dispatch(); extension.hint(); },
    async confirmListenerGeneration(_command, isCurrent) { return isCurrent(); },
    async signalStop(request) { assert.equal(request, id); extension.hint(request); }, async readStatus() { return status; }
  });
  const makeRecoveredClient = (probe = async (request) => extension.activeSessionId() === request) => new VpnControlClient({
    newId() { assert.fail('recovery must not create a generation'); },
    async reconcileStart() { assert.fail('recovery must not initiate a new start'); },
    async reconcileStop() { return cancelled === 1; },
    async observeSystemVpn() { return cancelled === 0 ? 'present' : 'absent'; },
    async observeVpnNetId() { return cancelled === 0 ? 789 : 'absent'; },
    async readCommand() { return command; }, async readStatus() { return status; }, probeActiveSession: probe,
    async writeCommand(value) { assert.equal(value.action, 'stop'); command = value; },
    async startExtension() { assert.fail('recovery must not start any extension'); },
    async signalStop(request) { assert.equal(request, id); extension.hint(request); }
  });
  return { client, extension, makeRecoveredClient, get command() { return command; }, get status() { return status; }, setStatus(value) { status = value; }, get consent() { return consent; }, get counts() { return [made, started, cancelled]; } };
}

test('UI command, extension status, stop request and confirmed cleanup share one generation', async () => {
  const f = fixture(); assert.equal(await f.client.start(2, 1000), 'starting');
  await until(() => f.status?.phase === 'active'); assert.equal(await f.client.refresh(), 'reported-active');
  assert.equal(await f.client.stop(), 'stopping'); await until(() => f.status?.phase === 'cancelled');
  assert.equal(await f.client.refresh(), 'cancelled'); assert.deepEqual(f.counts, [1, 1, 1]);
  assert.deepEqual(Object.keys(f.command), ['version', 'id', 'action', 'groupIndex', 'timeoutMs', 'listenerConsent']);
  assert.deepEqual(Object.keys(f.status), ['version', 'id', 'phase']); f.extension.close();
});

test('a cold panel recovers uninterrupted ownership and stops only the original generation', async () => {
  const f = fixture();
  await f.client.start(2, 1000, true);
  await until(() => f.status?.phase === 'active');
  const original = f.command;
  const gate = deferred();
  const cold = f.makeRecoveredClient(async request => { await gate.promise; return f.extension.activeSessionId() === request; });
  const panel = new VpnPanelController({ client: cold, dispatchAllowed: () => true,
    async startWithSavedChoice() { assert.fail('panel must not begin a start during recovery'); } });
  const recovery = cold.recoverActive();
  assert.equal(cold.recoverActive(), recovery);
  assert.equal(cold.recoveryPending, true);
  assert.equal(panel.canStart(true, 2, 1000), false);
  assert.equal(panel.canStop(), false);
  assert.equal(await cold.start(2, 1000), 'idle');
  assert.equal(await panel.stop(), 'unverified');
  assert.deepEqual(f.counts, [1, 1, 0]);

  gate.resolve();
  await recovery;
  assert.equal(cold.recoveryPending, false);
  assert.equal(cold.currentId, original.id);
  assert.equal(await panel.refresh(), 'reported-active');
  assert.equal(panel.canStop(), true);
  assert.equal(f.command, original);
  assert.deepEqual(f.counts, [1, 1, 0]);
  assert.equal(await panel.stop(), 'stopping');
  await until(() => f.status?.phase === 'cancelled');
  assert.equal(await panel.refresh(), 'cancelled');
  assert.deepEqual(f.command, { ...original, action: 'stop' });
  assert.deepEqual(f.counts, [1, 1, 1]);
  f.extension.close();
});

test('historical active plus a network VPN cannot substitute for a live same-generation proof', async () => {
  const f = fixture();
  await f.client.start(2, 1000);
  await until(() => f.status?.phase === 'active');
  const original = f.command;
  let response = false;
  const cold = f.makeRecoveredClient(async request => response && f.extension.activeSessionId() === request);
  await cold.reconcileForeground();
  assert.equal(cold.currentId, undefined);
  assert.equal(cold.state, 'uncertain');
  assert.equal(await cold.stop(), 'uncertain');
  assert.equal(f.command, original);
  response = true;
  await cold.reconcileForeground();
  assert.equal(cold.state, 'reported-active');
  assert.equal(cold.currentId, original.id);
  assert.deepEqual(f.counts, [1, 1, 0]);
  f.extension.close();
});

test('a late extension launch sees an already-written stop and never constructs a session', async () => {
  const gate = deferred(); const f = fixture({ dispatch: () => gate.promise });
  const start = f.client.start(2, 1000); await until(() => f.command?.action === 'start');
  assert.equal(await f.client.stop(), 'stopping'); gate.resolve(); await start;
  await until(() => f.status?.phase === 'cancelled'); assert.equal(await f.client.refresh(), 'cancelled');
  assert.deepEqual(f.counts, [0, 0, 0]); f.extension.close();
});

test('an approved listener choice reaches the exact extension session', async () => {
  const f = fixture({ start: () => 'uncertain' });
  assert.equal(await f.client.start(2, 1000, true), 'starting');
  await until(() => f.status?.phase === 'uncertain');
  assert.equal(f.command.listenerConsent, true);
  assert.deepEqual(f.counts, [1, 1, 0]); assert.equal(f.consent, true);
  assert.equal(await f.client.refresh(), 'uncertain');
  f.extension.close();
});

test('failed cleanup stays uncertain until reconciliation; late active never revives it', async () => {
  const gate = deferred(); let allow = false;
  const f = fixture({ start: () => gate.promise, cancel: async () => 'uncertain', reconcileStop: () => allow });
  await f.client.start(2, 1000); await until(() => f.counts[1] === 1);
  await f.client.stop(); await until(() => f.counts[2] === 1); gate.resolve('active');
  await until(() => f.status?.phase === 'uncertain');
  // Reconciliation unavailable: the failed cleanup stays uncertain.
  assert.equal(await f.client.refresh(), 'uncertain');
  // Independent reconciliation (stop this extension, inspect the system VPN)
  // is what may narrow the state to cancelled.
  allow = true;
  assert.equal(await f.client.refresh(), 'cancelled');
  // A late active report can never revive a cancelled request.
  f.setStatus(status('active'));
  assert.equal(await f.client.refresh(), 'cancelled');
  f.extension.close();
});
