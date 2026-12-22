import test from 'node:test';
import assert from 'node:assert/strict';
import { VpnControlClient } from '../../entry/src/main/ets/vpn/VpnControlClient.ts';

const id = '0123456789abcdef0123456789abcdef';
const stale = 'ffffffffffffffffffffffffffffffff';
const status = (phase, request = id) => ({ version: 1, id: request, phase });
function deferred() { let resolve, reject; const promise = new Promise((yes, no) => { resolve = yes; reject = no; }); return { promise, resolve, reject }; }
function fixture(overrides = {}) {
  const calls = []; let reported;
  const ports = {
    newId: () => id,
    async reconcileStart() { return true; },
    async reconcileStop() { return true; },
    async writeCommand(value) { calls.push(value.action); },
    async startExtension() { calls.push('startExtension'); },
    async confirmListenerGeneration(_command, isCurrent) { return isCurrent(); },
    async signalStop() { calls.push('signalStop'); },
    async readStatus() { return reported; },
    ...overrides
  };
  return { client: new VpnControlClient(ports), calls, report(value) { reported = value; } };
}

test('start publishes a bounded command first, then accepts only matching fixed status', async () => {
  const f = fixture();
  assert.equal(await f.client.start(2, 5000), 'starting');
  assert.deepEqual(f.calls, ['start', 'startExtension']);
  assert.equal(f.client.currentId, id);
  f.report(status('active', stale)); assert.equal(await f.client.refresh(), 'starting');
  f.report({ ...status('active', stale), unexpected: true }); assert.equal(await f.client.refresh(), 'starting');
  f.report(status('active')); assert.equal(await f.client.refresh(), 'reported-active');
  f.report(status('starting')); assert.equal(await f.client.refresh(), 'reported-active');
  assert.equal(await f.client.start(2, 5000), 'reported-active');
  assert.deepEqual(f.calls, ['start', 'startExtension']);
});

test('cold recovery rejects a changed journal or platform VPN even if the extension answered', async () => {
  const original = { version: 2, id, action: 'start', groupIndex: 2, timeoutMs: 1000, listenerConsent: true };
  for (const change of ['id', 'action', 'listenerConsent', 'cancelled', 'uncertain', 'foreignVPN', 'ambiguousVPN', 'missingVPN']) {
    let reads = 0;
    let probes = 0;
    let samples = 0;
    let statusReads = 0;
    const f = fixture({
      async readCommand() {
        if (++reads === 2) {
          if (change === 'id') return { ...original, id: stale };
          if (change === 'action') return { ...original, action: 'stop' };
          if (change === 'listenerConsent') return { ...original, listenerConsent: false };
        }
        return original;
      },
      async probeActiveSession(request) { assert.equal(request, id); probes++; return true; },
      async readStatus() {
        return ++statusReads === 2 && (change === 'cancelled' || change === 'uncertain') ? status(change) : status('active');
      },
      async observeVpnNetId() {
        if (++samples === 2) {
          if (change === 'foreignVPN') return 567;
          if (change === 'ambiguousVPN') return 'unknown';
          if (change === 'missingVPN') return 'absent';
        }
        return 345;
      }
    });
    await f.client.recoverActive();
    assert.equal(probes, 1);
    assert.equal(f.client.currentId, undefined);
    assert.equal(f.client.state, change === 'missingVPN' ? 'idle' : 'uncertain');
    assert.deepEqual(f.calls, []);
  }
});

test('a stalled initial read releases cold recovery at the deadline and ignores late completion', async context => {
  context.mock.timers.enable({ apis: ['setTimeout'] });
  const read = deferred();
  const entered = deferred();
  const f = fixture({
    async readCommand() { entered.resolve(); return read.promise; },
    async probeActiveSession() { assert.fail('expired recovery must not send a query'); },
    async observeVpnNetId() { return 123; }
  });
  f.report(status('active'));
  const recovered = f.client.recoverActive();
  await entered.promise;
  context.mock.timers.tick(5000);
  await recovered;
  assert.equal(f.client.recoveryPending, false);
  assert.equal(f.client.state, 'uncertain');
  assert.equal(f.client.currentId, undefined);
  read.resolve({ version: 2, id, action: 'start', groupIndex: 2, timeoutMs: 1000, listenerConsent: true });
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(f.client.currentId, undefined);
  assert.equal(f.client.state, 'uncertain');
});

test('foreground loss after VPN presence stops only the matching generation and reconciles independently', async () => {
  const commands = [], events = [], samples = ['present', 'absent', 'absent'];
  const f = fixture({
    async observeSystemVpn() { const sample = samples.shift(); events.push(sample); return sample; },
    async writeCommand(command) { commands.push(command); events.push(command.action); },
    async signalStop() { events.push('signal'); },
    async reconcileStop() { events.push('independent stop reconciliation'); return true; }
  });
  await f.client.reconcileForeground();
  await f.client.start(2, 5000, true);
  f.report(status('active', stale));
  assert.equal(await f.client.refresh(), 'starting');
  f.report(status('active'));
  assert.equal(await f.client.refresh(), 'reported-active');
  await f.client.refresh();
  assert.deepEqual(events, ['start', 'present']);
  await f.client.reconcileForeground();
  assert.deepEqual(events, ['start', 'present', 'absent', 'absent', 'signal', 'stop', 'signal', 'independent stop reconciliation']);
  assert.deepEqual(commands[1], { ...commands[0], action: 'stop' });
  assert.equal(f.client.state, 'cancelled');
});

test('foreground keeps an active generation when presence is unproven or either fresh sample is not absent', async () => {
  const cases = [
    ['absent', 'absent'], ['unknown', 'unknown'], [Error('first visibility unavailable'), 'absent'],
    ['present', 'present'], ['present', 'unknown'], ['present', 'absent', 'present'], ['present', 'absent', 'unknown'],
    ['present', 'absent', Error('second visibility unavailable')]
  ];
  for (const samples of cases) {
    const f = fixture({
      async observeSystemVpn() {
        const sample = samples.shift();
        if (sample instanceof Error) throw sample;
        return sample;
      },
      async reconcileStop() { assert.fail('stop reconciliation must not be called'); }
    });
    await f.client.start(0, 1000);
    f.report(status('active'));
    assert.equal(await f.client.refresh(), 'reported-active');
    await f.client.refresh();
    await f.client.reconcileForeground();
    assert.equal(samples.length, 0);
    assert.equal(f.client.state, 'reported-active');
    assert.deepEqual(f.calls, ['start', 'startExtension']);
  }
});

test('a later foreground can establish previously unknown VPN presence before a subsequent loss', async () => {
  const samples = ['unknown', 'present', 'absent', 'absent'];
  const f = fixture({ async observeSystemVpn() { return samples.shift(); } });
  await f.client.start(0, 1000);
  f.report(status('active'));
  await f.client.refresh();
  await f.client.refresh();
  await f.client.reconcileForeground();
  assert.equal(f.client.state, 'reported-active');
  assert.deepEqual(samples, ['absent', 'absent']);
  assert.deepEqual(f.calls, ['start', 'startExtension']);
  await f.client.reconcileForeground();
  assert.equal(f.client.state, 'cancelled');
});

test('foreground checks coalesce and a late sample cannot stop a manually replaced generation', async () => {
  const oldSample = deferred(), entered = deferred(), commands = [];
  let reads = 0, generation = id;
  const f = fixture({
    newId: () => generation,
    async observeSystemVpn() {
      reads++;
      if (reads === 2) return 'absent';
      if (reads !== 3) return 'present';
      entered.resolve();
      return await oldSample.promise;
    },
    async writeCommand(command) { commands.push(command); }
  });
  await f.client.start(0, 1000);
  f.report(status('active'));
  await f.client.refresh();
  await f.client.refresh();
  const checking = f.client.reconcileForeground();
  await entered.promise;
  await f.client.reconcileForeground();
  assert.equal(reads, 3);
  await f.client.stop();
  f.report(status('cancelled'));
  assert.equal(await f.client.refresh(), 'cancelled');
  assert.equal(f.client.reset(), true);
  generation = stale;
  await f.client.start(1, 2000);
  f.report(status('active', stale));
  assert.equal(await f.client.refresh(), 'reported-active');
  oldSample.resolve('absent');
  await checking;
  assert.equal(f.client.state, 'reported-active');
  assert.deepEqual(commands.map(({ id, action }) => [id, action]), [[id, 'start'], [id, 'stop'], [stale, 'start']]);
});

test('unknown confirmation outcome requests stop and never reports active', async () => {
  for (const confirm of [async () => false, async () => { throw Error('unknown'); }]) {
    const f = fixture({ confirmListenerGeneration: confirm });
    assert.equal(await f.client.start(1, 1000), 'stopping');
    for (let i=0; i<20 && !f.calls.includes('stop'); i++) await new Promise(resolve=>setImmediate(resolve));
    assert.ok(f.calls.includes('signalStop')); assert.ok(f.calls.includes('stop'));
    f.report(status('active')); assert.notEqual(await f.client.refresh(), 'reported-active');
  }
});

test('listener choice is snapshotted into both start and stop commands', async () => {
  const commands = [];
  const f = fixture({ async writeCommand(value) { commands.push(value); } });
  await f.client.start(2, 5000, true);
  await f.client.stop();
  assert.deepEqual(commands.map(value => value.listenerConsent), [true, true]);
  assert.equal(commands[0].id, commands[1].id);
  const defaults = [];
  const g = fixture({ async writeCommand(value) { defaults.push(value); } });
  await g.client.start(2, 5000);
  assert.equal(defaults[0].listenerConsent, false);
});

test('stop during pending start write is ordered afterward and prevents dispatch', async () => {
  const startWrite = deferred(), entered = deferred(), calls = [];
  const f = fixture({ async writeCommand(value) { calls.push(value.action); if (value.action === 'start') { entered.resolve(); await startWrite.promise; } },
    async startExtension() { calls.push('startExtension'); }, async signalStop() { calls.push('signalStop'); } });
  const starting = f.client.start(0, 1000); await entered.promise;
  const stopping = f.client.stop(); assert.equal(f.client.state, 'stopping');
  assert.deepEqual(calls, ['start']); startWrite.resolve();
  await starting; assert.equal(await stopping, 'uncertain');
  assert.deepEqual(calls, ['start', 'signalStop', 'stop', 'signalStop']);
  assert.equal(f.client.reset(), false);
  f.report(status('cancelled')); assert.equal(await f.client.refresh(), 'cancelled');
  f.report(status('active')); assert.equal(await f.client.refresh(), 'cancelled');
});

test('stop is not blocked on late extension start; late active never revives it', async () => {
  const dispatch = deferred(), entered = deferred();
  const f = fixture({ async startExtension() { entered.resolve(); await dispatch.promise; } });
  const starting = f.client.start(4, 2000); await entered.promise;
  assert.equal(await f.client.stop(), 'stopping'); assert.deepEqual(f.calls, ['start', 'signalStop', 'stop', 'signalStop']);
  f.report(status('active')); assert.equal(await f.client.refresh(), 'stopping');
  f.report(status('cancelled')); const confirming = f.client.refresh();
  await Promise.resolve(); assert.equal(f.client.state, 'stopping');
  dispatch.resolve(); await starting; assert.equal(await confirming, 'cancelled');
});

test('a matching active report can settle an exact completed stop after independent system reconciliation', async () => {
  const signal = deferred(), signaling = deferred();
  let signals = 0, reconciles = 0;
  const commands = [];
  const f = fixture({
    async writeCommand(command) { commands.push(command); },
    async signalStop() { if (++signals === 2) { signaling.resolve(); await signal.promise; } },
    async reconcileStop() { reconciles++; return true; }
  });
  await f.client.start(2, 5000, true);
  f.report(status('active'));
  assert.equal(await f.client.refresh(), 'reported-active');
  const stopping = f.client.stop();
  await signaling.promise;
  assert.deepEqual(commands[1], { ...commands[0], action: 'stop' });
  assert.equal(await f.client.refresh(), 'stopping');
  assert.equal(reconciles, 0);
  signal.resolve();
  assert.equal(await stopping, 'stopping');
  f.report(status('active', stale));
  assert.equal(await f.client.refresh(), 'stopping');
  assert.equal(reconciles, 0);
  f.report(status('active'));
  assert.equal(await f.client.refresh(), 'cancelled');
  assert.equal(reconciles, 1);
  assert.equal(f.client.reset(), true);
});

test('failed stale-active reconciliation still waits for a later authoritative acknowledgement', async () => {
  for (const unknown of [false, true]) {
    let reconciles = 0;
    const f = fixture({
      async reconcileStop() {
        if (++reconciles > 1) return true;
        if (unknown) throw Error('system VPN status unavailable');
        return false;
      }
    });
    await f.client.start(0, 1000);
    await f.client.stop();
    f.report(status('active'));
    assert.equal(await f.client.refresh(), 'stopping');
    assert.equal(f.client.reset(), false);
    f.report(status('cancelled'));
    assert.equal(await f.client.refresh(), 'cancelled');
    assert.equal(reconciles, 2);
  }
});

test('a stop journal failure or a failed final signal prevents the stale-active fallback', async () => {
  for (const writeFails of [true, false]) {
    let signals = 0, reconciles = 0;
    const f = fixture({
      async writeCommand(command) {
        if (command.action === 'stop' && writeFails) throw Error('terminal write unavailable');
      },
      async signalStop() { if (++signals > 1) throw Error('final signal unavailable'); },
      async reconcileStop() { reconciles++; return true; }
    });
    await f.client.start(0, 1000);
    assert.equal(await f.client.stop(), 'uncertain');
    f.report(status('active'));
    assert.equal(await f.client.refresh(), 'uncertain');
    assert.equal(reconciles, 0);
  }
});

test('a failed or pending operation is never automatically retried or reported stopped', async () => {
  let writes = 0, starts = 0, signals = 0;
  const f = fixture({ async writeCommand(command) { writes++; if (command.action === 'start') throw Error('unknown commit'); },
    async startExtension() { starts++; }, async signalStop() { signals++; throw Error('unknown delivery'); } });
  assert.equal(await f.client.start(0, 2000), 'uncertain');
  assert.equal(await f.client.start(0, 2000), 'uncertain'); assert.equal(starts, 0); assert.equal(writes, 1);
  assert.equal(await f.client.stop(), 'uncertain'); assert.equal(signals, 2); assert.equal(writes, 2);
  f.report(status('starting')); assert.equal(await f.client.refresh(), 'uncertain');
  f.report(status('cancelled')); assert.equal(await f.client.refresh(), 'uncertain');
});

test('failed stop journal write still sends an early hint and permits explicit retry', async () => {
  let stopWrites = 0; const calls = [];
  const f = fixture({ async writeCommand(command) { calls.push(command.action); if (command.action === 'stop' && ++stopWrites === 1) throw Error('unknown'); },
    async signalStop() { calls.push('signalStop'); } });
  await f.client.start(1, 1); assert.equal(await f.client.stop(), 'uncertain');
  assert.deepEqual(calls, ['start', 'signalStop', 'stop']);
  assert.equal(await f.client.stop(), 'stopping');
  assert.deepEqual(calls, ['start', 'signalStop', 'stop', 'signalStop', 'stop', 'signalStop']);
  f.report(status('cancelled')); assert.equal(await f.client.refresh(), 'cancelled');
});

test('coalesces simultaneous stops and suppresses malformed or stale states', async () => {
  const gate = deferred(), began = deferred(); let signals = 0;
  const f = fixture({ async signalStop() { signals++; began.resolve(); await gate.promise; } });
  await f.client.start(0, 500);
  const a = f.client.stop(), b = f.client.stop(); assert.equal(a, b); await began.promise;
  f.report(status('cancelled', stale)); assert.equal(await f.client.refresh(), 'stopping');
  f.report({ ...status('active'), extra: 'unexpected' }); assert.equal(await f.client.refresh(), 'uncertain');
  gate.resolve(); await a; assert.equal(signals, 2);
  f.report(status('cancelled')); assert.equal(await f.client.refresh(), 'cancelled');
});

test('rejects invalid inputs and random identifiers without writing anything', async () => {
  for (const [group, timeout] of [[-1, 1000], [256, 1], [1, 0], [1, 60001], [NaN, 1]]) {
    const f = fixture(); assert.equal(await f.client.start(group, timeout), 'idle'); assert.deepEqual(f.calls, []);
  }
  const f = fixture({ newId() { return 'bad'; } });
  assert.equal(await f.client.start(0, 1), 'idle'); assert.deepEqual(f.calls, []);
});

test('unknown prior VPN or journal state prevents both new start and overwrite', async () => {
  for (const reconcile of [async () => false, async () => { throw Error('unknown'); }]) {
    const f = fixture({ reconcileStart: reconcile });
    assert.equal(await f.client.start(0, 1000), 'uncertain');
    assert.equal(await f.client.stop(), 'uncertain');
    assert.deepEqual(f.calls, []);
  }
});

test('a stale active journal entry is only a historical report, not a connected state', async () => {
  const f = fixture(); await f.client.start(2, 5000);
  f.report(status('active'));
  assert.equal(await f.client.refresh(), 'reported-active');
  // With no liveness proof a second read cannot upgrade the report.
  assert.equal(await f.client.refresh(), 'reported-active');
});

test('unavailable never clears uncertainty after a possibly committed start write', async () => {
  const f = fixture({ async writeCommand() { throw new Error('result unknown'); } });
  assert.equal(await f.client.start(0, 1000), 'uncertain');
  f.report(status('unavailable'));
  assert.equal(await f.client.refresh(), 'uncertain');
  assert.equal(f.client.reset(), false);
});

test('unavailable during stop does not claim reconciliation or allow reset', async () => {
  const gate = deferred(), entered = deferred();
  const f = fixture({ async startExtension() { entered.resolve(); return gate.promise; } });
  const starting = f.client.start(0, 1000); await entered.promise;
  await f.client.stop(); f.report(status('unavailable'));
  assert.equal(await f.client.refresh(), 'uncertain');
  gate.resolve(); await starting;
  assert.equal(f.client.state, 'uncertain');
  assert.equal(f.client.reset(), false);
});

test('unavailable while extension dispatch is pending prevents later approval', async () => {
  const gate = deferred(), entered = deferred(); let approvals = 0;
  const f = fixture({ async startExtension() { entered.resolve(); return gate.promise; },
    async confirmListenerGeneration() { approvals++; return true; } });
  const starting = f.client.start(0, 1000); await entered.promise;
  f.report(status('unavailable'));
  assert.equal(await f.client.refresh(), 'uncertain');
  gate.resolve(); await starting;
  await Promise.resolve();
  assert.equal(approvals, 0);
  assert.ok(f.calls.includes('stop'));
  assert.equal(f.client.reset(), false);
});

test('stop during preflight prevents writes and is reusable only after a positive reconciliation', async () => {
  for (const verified of [true, false, undefined]) {
    const gate = deferred(), entered = deferred();
    let stopReconciliations = 0;
    const f = fixture({
      async reconcileStart() { entered.resolve(); return gate.promise; },
      async reconcileStop() { stopReconciliations++; return true; }
    });
    const starting = f.client.start(0, 1000);
    await entered.promise;
    const stopping = f.client.stop();
    assert.equal(f.client.state, 'stopping');
    assert.equal(f.client.reset(), false);
    if (verified === undefined) gate.reject(Error('unknown prior state'));
    else gate.resolve(verified);
    await starting;
    const expected = verified === true ? 'cancelled' : 'uncertain';
    assert.equal(await stopping, expected);
    assert.equal(await f.client.start(0, 1000), expected);
    assert.deepEqual(f.calls, []);
    assert.equal(stopReconciliations, 0);
    assert.equal(f.client.reset(), verified === true);
  }
});

test('a cancelled report requires system reconciliation; failure stays uncertain', async () => {
  let calls = 0;
  const f = fixture({ async reconcileStop() { calls++; return false; } });
  await f.client.start(0, 1000); f.report(status('cancelled'));
  assert.equal(await f.client.refresh(), 'uncertain'); assert.equal(calls, 1);
  assert.equal(f.client.reset(), false);
});

test('cancelled waits for dispatched start and a rejection stays uncertain', async () => {
  const gate = deferred(), entered = deferred(); let reconciles = 0;
  const f = fixture({ async startExtension() { entered.resolve(); return gate.promise; },
    async reconcileStop() { reconciles++; return true; } });
  const starting = f.client.start(0, 1000); await entered.promise;
  await f.client.stop(); f.report(status('cancelled')); const confirming = f.client.refresh();
  await Promise.resolve(); assert.equal(f.client.state, 'stopping'); assert.equal(f.client.reset(), false);
  gate.reject(Error('dispatch uncertain'));
  await starting; assert.equal(await confirming, 'uncertain'); assert.equal(reconciles, 0);
});

test('concurrent cancelled reports coalesce reconciliation and require no active VPN', async () => {
  const gate = deferred(), entered = deferred(); let calls = 0;
  const f = fixture({ async reconcileStop() { calls++; entered.resolve(); return gate.promise; } });
  await f.client.start(0, 1000); await f.client.stop(); f.report(status('cancelled'));
  const first = f.client.refresh(), second = f.client.refresh(); await entered.promise;
  assert.equal(calls, 1); assert.equal(f.client.reset(), false);
  gate.resolve(true); assert.equal(await first, 'cancelled'); assert.equal(await second, 'cancelled');
});

test('reset is explicit, cannot race pending work, and next start reconciles again', async () => {
  let reconciles = 0;
  const f = fixture({ async reconcileStart() { reconciles++; return true; } });
  await f.client.start(0, 1000); await f.client.stop(); f.report(status('cancelled'));
  await f.client.refresh(); await Promise.resolve();
  assert.equal(f.client.reset(), true); assert.equal(f.client.state, 'idle'); assert.equal(f.client.currentId, undefined);
  assert.equal(await f.client.start(1, 2000), 'starting'); assert.equal(reconciles, 2);
});

test('an uncertain extension report after an explicit stop still requires reconciliation', async () => {
  let reconciles = 0;
  const f = fixture({ async reconcileStop() { reconciles++; return true; } });
  assert.equal(await f.client.start(0, 1000), 'starting');
  await f.client.stop();
  f.report(status('uncertain'));
  assert.equal(await f.client.refresh(), 'cancelled');
  assert.equal(reconciles, 1);
  assert.equal(f.client.reset(), true);
  assert.equal(f.client.state, 'idle');
});

test('uncertain without a stop request never reconciles or becomes reusable', async () => {
  let reconciles = 0;
  const f = fixture({ async reconcileStop() { reconciles++; return true; } });
  assert.equal(await f.client.start(0, 1000), 'starting');
  f.report(status('uncertain'));
  assert.equal(await f.client.refresh(), 'uncertain');
  assert.equal(reconciles, 0);
  assert.equal(f.client.reset(), false);
});

test('failed reconciliation after an uncertain stop stays uncertain', async () => {
  const f = fixture({ async reconcileStop() { return false; } });
  assert.equal(await f.client.start(0, 1000), 'starting');
  await f.client.stop();
  f.report(status('uncertain'));
  assert.equal(await f.client.refresh(), 'uncertain');
  assert.equal(f.client.reset(), false);
});

test('reconciliation waits for the ordered stop write before accepting uncertain', async () => {
  const stopWrite = deferred(); let reconciles = 0;
  const f = fixture({
    async writeCommand(value) { if (value.action === 'stop') return stopWrite.promise; },
    async reconcileStop() { reconciles++; return true; }
  });
  assert.equal(await f.client.start(0, 1000), 'starting');
  const stopping = f.client.stop();
  f.report(status('uncertain'));
  const confirming = f.client.refresh();
  await Promise.resolve(); assert.equal(reconciles, 0);
  stopWrite.resolve();
  await stopping;
  assert.equal(await confirming, 'cancelled');
  assert.equal(reconciles, 1);
});
