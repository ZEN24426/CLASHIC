import test from 'node:test';
import assert from 'node:assert/strict';
import { VpnExtensionControl } from '../../entry/src/main/ets/vpn/VpnExtensionControl.ts';
import { parseVpnCommand, parseVpnStatus } from '../../entry/src/main/ets/vpn/VpnControlProtocol.ts';
class TestControl extends VpnExtensionControl { constructor(ports) { super({ async claimListenerGeneration(){ return true; }, async dispatchListenerGeneration(_request, isCurrent, dispatch){ if (!isCurrent()) throw Error('stopped'); return await dispatch(); }, ...ports }); } }

const id = '1234567890abcdef1234567890abcdef';
const command = (action = 'start', generation = id) => ({ version: 2, id: generation, action, groupIndex: 1, timeoutMs: 1000, listenerConsent: false });
function deferred() { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; }
async function until(fn) { for (let i = 0; i < 100 && !fn(); i++) await new Promise(resolve => setImmediate(resolve)); assert.ok(fn()); }
function fixture(session) {
  let current = command(); const statuses = [];
  const control = new TestControl({
    async readCommand() { return current; }, async writeStatus(status) { statuses.push(status); },
    async readDisabled() { return ['hk']; }, makeSession() { return session; }
  });
  return { control, statuses, set(value) { current = value; } };
}

test('canonical journal parsing rejects duplicate keys, malformed values and alternate ordering', () => {
  const encoded = JSON.stringify(command());
  assert.deepEqual(parseVpnCommand(encoded), command());
  assert.equal(parseVpnCommand(encoded.replace('"version":2,', '"version":2,"version":2,')), undefined);
  assert.equal(parseVpnCommand(JSON.stringify({ id, version: 1, action: 'start', groupIndex: 1, timeoutMs: 1000 })), undefined);
  assert.equal(parseVpnStatus(JSON.stringify({ version: 1, id, phase: 'active' })).phase, 'active');
  assert.equal(parseVpnStatus(JSON.stringify({ version: 1, id, phase: 'not-real' })), undefined);
});

test('legacy canonical journal is read as explicit false without accepting malformed data', () => {
  const legacy = JSON.stringify({ version: 1, id, action: 'start', groupIndex: 1, timeoutMs: 1000 });
  assert.deepEqual(parseVpnCommand(legacy), command());
  assert.equal(parseVpnCommand(legacy.replace('"version":1,', '"version":1,"version":1,')), undefined);
  assert.equal(parseVpnCommand(JSON.stringify({ version: 1, id, action: 'start', groupIndex: 1, timeoutMs: 1000, listenerConsent: true })), undefined);
  assert.equal(parseVpnCommand(JSON.stringify({ ...command(), listenerConsent: 'true' })), undefined);
});

test('approved listener choice is copied to this session start', async () => {
  let made = 0; let choice;
  const statuses = [];
  const control = new TestControl({
    async readCommand() { return { ...command(), listenerConsent: true }; },
    async writeStatus(value) { statuses.push(value); },
    async readDisabled() { return []; },
    async claimListenerGeneration(request) { return request.id === id; },
    makeSession() { made++; return { async start(_index, _timeout, _disabled, approved) { choice = approved; return 'uncertain'; }, async cancel() { return 'cancelled'; } }; }
  });
  control.hint();
  await until(() => statuses.some(value => value.phase === 'uncertain'));
  assert.equal(made, 1); assert.equal(choice, true);
  control.close();
});

test('approved choice cannot dispatch without durable generation proof', async () => {
  const statuses = []; let made = 0;
  const control = new TestControl({
    async readCommand() { return { ...command(), listenerConsent: true }; },
    async writeStatus(value) { statuses.push(value); }, async readDisabled() { return []; },
    claimListenerGeneration: undefined,
    makeSession() { made++; throw new Error('unexpected'); }
  });
  control.hint(); await until(() => statuses.some(value => value.phase === 'unavailable'));
  assert.equal(made, 0); control.close();
});

test('stop while generation claim is pending prevents late session construction', async () => {
  const gate = deferred(); const statuses = []; let made = 0; let entered = false; let current = { ...command(), listenerConsent: true };
  const control = new TestControl({
    async readCommand() { return current; }, async writeStatus(value) { statuses.push(value); },
    async readDisabled() { return []; }, claimListenerGeneration() { entered = true; return gate.promise; },
    makeSession() { made++; throw new Error('unexpected'); }
  });
  control.hint(); await until(() => entered);
  current = { ...current, action: 'stop' }; control.hint(id);
  gate.resolve(true); await until(() => statuses.some(value => value.phase === 'cancelled'));
  assert.equal(made, 0); control.close();
});

test('listener choice cannot change within a running generation', async () => {
  let current = command(); let cancelled = 0; const statuses = [];
  const control = new TestControl({
    async readCommand() { return current; },
    async writeStatus(value) { statuses.push(value); },
    async readDisabled() { return []; },
    makeSession() { return { async start() { return 'active'; }, async cancel() { cancelled++; return 'cancelled'; } }; }
  });
  control.hint(); await until(() => statuses.some(value => value.phase === 'active'));
  current = { ...command('stop'), listenerConsent: true };
  control.hint(); await until(() => cancelled === 1);
  await until(() => statuses.at(-1)?.phase === 'uncertain');
  control.close();
});

test('dispatch uses an owned request snapshot after asynchronous region lookup', async () => {
  const current = command(); const gate = deferred(); const seen = [];
  const control = new TestControl({
    async readCommand() { return current; },
    async writeStatus(value) { seen.push(value); },
    async readDisabled() { return gate.promise; },
    makeSession() { return { async start(group, timeout) { seen.push([group, timeout]); return 'active'; },
      async cancel() { return 'cancelled'; } }; }
  });
  control.hint(); await until(() => seen.some(value => value.phase === 'starting'));
  current.groupIndex = 9; current.timeoutMs = 9999; current.listenerConsent = true;
  gate.resolve([]);
  await until(() => seen.some(value => Array.isArray(value)));
  assert.deepEqual(seen.find(value => Array.isArray(value)), [1, 1000]);
  control.close();
});

test('initial authoritative start dispatches exactly once; matching stop waits for cancel', async () => {
  let starts = 0; let cancels = 0;
  const f = fixture({ async start(index, timeout, disabled) { starts++; assert.deepEqual([index, timeout, disabled], [1, 1000, ['hk']]); return 'active'; },
    async cancel() { cancels++; return 'cancelled'; } });
  f.control.hint(); await until(() => f.statuses.some(x => x.phase === 'active'));
  f.control.hint(); await new Promise(resolve => setImmediate(resolve)); assert.equal(starts, 1);
  f.set(command('stop')); f.control.hint(); await until(() => f.statuses.at(-1)?.phase === 'cancelled');
  assert.equal(cancels, 1); f.control.close();
});

test('active publication retries on the matching start and wakes node status only once', async () => {
  let attempts = 0;
  let starts = 0;
  let active = 0;
  const published = [];
  const pending = deferred();
  const control = new TestControl({
    async readCommand() { return command(); },
    async writeStatus(value) {
      if (value.phase === 'active') {
        if (++attempts === 1) throw Error('journal busy');
        await pending.promise;
      }
      published.push(value.phase);
    },
    activeReady() { assert.equal(published.at(-1), 'active'); active++; },
    async readDisabled() { return []; },
    makeSession() { return { async start() { starts++; return 'active'; }, async cancel() { return 'cancelled'; } }; },
  });
  control.hint();
  await until(() => attempts === 1);
  assert.equal(active, 0);
  control.hint();
  await until(() => attempts === 2);
  control.hint();
  control.hint();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(attempts, 2);
  assert.equal(active, 0);
  pending.resolve();
  await until(() => active === 1);
  control.hint();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(attempts, 2);
  assert.equal(active, 1);
  assert.equal(starts, 1);
  control.close();
});

test('an active write in progress cannot wake node status after a matching stop', async () => {
  const pending = deferred();
  let current = command();
  let active = 0;
  let attempts = 0;
  let cancels = 0;
  const phases = [];
  const control = new TestControl({
    async readCommand() { return current; },
    async writeStatus(value) {
      if (value.phase === 'active') { attempts++; await pending.promise; }
      phases.push(value.phase);
    },
    activeReady() { active++; },
    async readDisabled() { return []; },
    makeSession() { return { async start() { return 'active'; }, async cancel() { cancels++; return 'cancelled'; } }; },
  });
  control.hint();
  await until(() => attempts === 1);
  current = command('stop');
  control.hint(id);
  await until(() => cancels === 1);
  pending.resolve();
  await until(() => phases.at(-1) === 'cancelled');
  assert.equal(active, 0);
  assert.equal(attempts, 1);
  control.close();
});

test('a new authoritative generation prevents retry of an older active publication', async () => {
  let current = command();
  let attempts = 0;
  let cancels = 0;
  const statuses = [];
  const control = new TestControl({
    async readCommand() { return current; },
    async writeStatus(value) {
      if (value.phase === 'active') { attempts++; throw Error('journal busy'); }
      statuses.push(value);
    },
    activeReady() { assert.fail('older generation must not start publishing node state'); },
    async readDisabled() { return []; },
    makeSession() { return { async start() { return 'active'; }, async cancel() { cancels++; return 'cancelled'; } }; },
  });
  control.hint();
  await until(() => attempts === 1);
  current = command('start', 'f'.repeat(32));
  control.hint();
  await until(() => cancels === 1);
  control.hint();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(attempts, 1);
  assert.equal(control.activeSessionId(), undefined);
  assert.ok(statuses.every(value => value.id === id && value.phase !== 'active'));
  control.close();
});

test('retry waits for a fresh matching stop read after a new same-bundle signal', async () => {
  let current = command();
  let reads = 0;
  let cancels = 0;
  let blockedRead;
  const statuses = [];
  const retry = deferred();
  const control = new TestControl({
    async readCommand() {
      reads++;
      const pending = blockedRead;
      blockedRead = undefined;
      return pending === undefined ? current : pending.promise;
    },
    async writeStatus(value) { statuses.push(value); },
    async readDisabled() { return []; },
    makeSession() {
      return { async start() { return 'active'; }, async cancel() { return ++cancels === 1 ? 'uncertain' : retry.promise; } };
    }
  });
  control.hint();
  await until(() => statuses.at(-1)?.phase === 'active');

  current = command('stop');
  control.hint();
  await until(() => statuses.filter(value => value.phase === 'uncertain').length === 2);
  assert.equal(cancels, 1);

  const stale = deferred();
  blockedRead = stale;
  control.hint();
  await until(() => blockedRead === undefined);
  current = command();
  const oldReads = reads;
  control.hint(id);
  stale.resolve(command('stop'));
  await until(() => reads > oldReads);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(cancels, 1);

  current = command('stop');
  control.hint();
  await until(() => cancels === 2);
  control.hint(id);
  control.hint();
  retry.resolve('cancelled');
  await until(() => statuses.at(-1)?.phase === 'cancelled');
  assert.equal(cancels, 2);
  control.close();
});

test('stop during pending preparation prevents start, waits for preparation, and cannot be revived', async () => {
  const pending = deferred(); const reached = deferred(); let starts = 0; let cancels = 0; let current = command(); const statuses = [];
  const f = new TestControl({ async readCommand() { return current; }, async writeStatus(v) { statuses.push(v); },
    async readDisabled() { reached.resolve(); return pending.promise; },
    makeSession() { return { async start() { starts++; return 'active'; }, async cancel() { cancels++; return 'cancelled'; } }; } });
  f.hint(); await reached.promise; current = command('stop'); f.hint(id);
  await until(() => cancels === 1); assert.equal(starts, 0); pending.resolve([]);
  await until(() => statuses.at(-1)?.phase === 'cancelled');
  current = command(); f.hint(); await new Promise(resolve => setImmediate(resolve)); assert.equal(starts, 0);
  f.close();
});

test('mismatched generation cancels current session but never claims confirmed stop', async () => {
  let cancels = 0; const f = fixture({ async start() { return 'active'; }, async cancel() { cancels++; return 'cancelled'; } });
  f.control.hint(); await until(() => f.statuses.some(x => x.phase === 'active'));
  f.set(command('start', 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa')); f.control.hint();
  await until(() => cancels === 1); await until(() => f.statuses.at(-1)?.phase === 'uncertain');
  f.control.close();
});

test('region change cancels current session instead of silently retaining stale policy', async () => {
  let cancels = 0; const f = fixture({ async start() { return 'active'; }, async cancel() { cancels++; return 'cancelled'; } });
  f.control.hint(); await until(() => f.statuses.some(x => x.phase === 'active'));
  f.control.policyChanged(); await until(() => cancels === 1); await until(() => f.statuses.at(-1)?.phase === 'uncertain');
  f.control.close();
});

test('lost region event is detected by authoritative polling and fails closed', async () => {
  let regions = ['hk']; let cancels = 0; const statuses = [];
  const control = new TestControl({ async readCommand() { return command(); }, async writeStatus(v) { statuses.push(v); },
    async readDisabled() { return regions; }, makeSession() { return { async start() { return 'active'; }, async cancel() { cancels++; return 'cancelled'; } }; } });
  control.hint(); await until(() => statuses.some(x => x.phase === 'active'));
  regions = ['jp']; control.policyHint(); await until(() => cancels === 1);
  await until(() => statuses.at(-1)?.phase === 'uncertain'); control.close();
});

test('changed region poll cancels; concurrent polling remains single flight', async () => {
  const gate = deferred(); let reads = 0; let cancels = 0; const statuses = [];
  const control = new TestControl({ async readCommand() { return command(); }, async writeStatus(v) { statuses.push(v); },
    async readDisabled() { reads++; if (reads === 1) return []; return gate.promise; },
    makeSession() { return { async start() { return 'active'; }, async cancel() { cancels++; return 'cancelled'; } }; } });
  control.hint(); await until(() => statuses.some(x => x.phase === 'active'));
  control.policyHint(); control.policyHint(); await until(() => reads === 2);
  gate.resolve(['hk']); await until(() => cancels === 1); assert.equal(reads, 2); control.close();
});

test('unreadable authoritative region settings cancel the session', async () => {
  let reads = 0; let cancels = 0; const statuses = [];
  const control = new TestControl({ async readCommand() { return command(); }, async writeStatus(v) { statuses.push(v); },
    async readDisabled() { if (++reads === 1) return []; throw new Error('unavailable'); },
    makeSession() { return { async start() { return 'active'; }, async cancel() { cancels++; return 'cancelled'; } }; } });
  control.hint(); await until(() => statuses.some(x => x.phase === 'active')); control.policyHint();
  await until(() => cancels === 1); control.close();
});

test('same-bundle stop hint requests cancellation even if command read is hung', async () => {
  const blocked = deferred(); let reads = 0; let cancels = 0; const statuses = [];
  const control = new TestControl({ async readCommand() { return ++reads === 1 ? command() : blocked.promise; },
    async writeStatus(v) { statuses.push(v); }, async readDisabled() { return []; },
    makeSession() { return { async start() { return 'active'; }, async cancel() { cancels++; return 'cancelled'; } }; } });
  control.hint(); await until(() => statuses.some(x => x.phase === 'active'));
  control.hint(); await until(() => reads === 2); control.hint(id); await until(() => cancels === 1);
  await until(() => statuses.at(-1)?.phase === 'uncertain'); blocked.resolve(command('stop'));
  await until(() => statuses.at(-1)?.phase === 'cancelled'); control.close();
});

test('a stop hint during the first journal read cannot dispatch a stale start', async () => {
  const initial = deferred(); let reads = 0; let made = 0; const statuses = [];
  const control = new TestControl({ async readCommand() { return ++reads === 1 ? initial.promise : command('stop'); },
    async writeStatus(v) { statuses.push(v); }, async readDisabled() { return []; },
    makeSession() { made++; throw new Error('must not start'); } });
  control.hint(); await until(() => reads === 1); control.hint(id); initial.resolve(command());
  await until(() => statuses.at(-1)?.phase === 'cancelled'); assert.equal(made, 0); control.close();
});

test('a delayed hint for an older generation cannot cancel a new start or its active session', async () => {
  const initial = deferred();
  const previous = 'f'.repeat(32);
  const statuses = [];
  let reads = 0;
  let starts = 0;
  let cancels = 0;
  const control = new TestControl({
    async readCommand() { return ++reads === 1 ? initial.promise : command(); },
    async writeStatus(value) { statuses.push(value); },
    async readDisabled() { return []; },
    makeSession() {
      return { async start() { starts++; return 'active'; }, async cancel() { cancels++; return 'cancelled'; } };
    }
  });
  control.hint();
  await until(() => reads === 1);
  control.hint(previous);
  initial.resolve(command());
  await until(() => reads === 2 && statuses.at(-1)?.phase === 'active');
  control.hint(previous);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(starts, 1);
  assert.equal(cancels, 0);
  assert.equal(reads, 2);
  assert.equal(control.activeSessionId(), id);
  control.close();
});

test('an unscoped legacy hint only cancels after reading an authoritative stop', async () => {
  const statuses = [];
  let current = command();
  let reads = 0;
  let cancels = 0;
  const control = new TestControl({
    async readCommand() { reads++; return current; },
    async writeStatus(value) { statuses.push(value); },
    async readDisabled() { return []; },
    makeSession() {
      return { async start() { return 'active'; }, async cancel() { cancels++; return 'cancelled'; } };
    }
  });
  control.hint();
  await until(() => statuses.at(-1)?.phase === 'active');
  control.hint(undefined);
  await until(() => reads === 2);
  assert.equal(cancels, 0);
  current = command('stop');
  control.hint(undefined);
  await until(() => statuses.at(-1)?.phase === 'cancelled');
  assert.equal(cancels, 1);
  control.close();
});

test('runtime throw is uncertain and close requests cancellation without false completion', async () => {
  let cancels = 0; const f = fixture({ async start() { throw new Error('contains secret'); }, async cancel() { cancels++; return 'uncertain'; } });
  f.control.hint(); await until(() => f.statuses.some(x => x.phase === 'uncertain'));
  f.control.close(); await until(() => cancels >= 1);
  assert.ok(f.statuses.every(x => Object.keys(x).join(',') === 'version,id,phase'));
});

test('late active or busy start after cancellation never reports a confirmed stop', async () => {
  for (const late of ['active', 'busy']) {
    const started = deferred(); const began = deferred(); let cancels = 0;
    const f = fixture({ async start() { began.resolve(); return started.promise; }, async cancel() { cancels++; return 'cancelled'; } });
    f.control.hint(); await began.promise; f.set(command('stop')); f.control.hint(id);
    await until(() => cancels === 1); started.resolve(late);
    await until(() => f.statuses.at(-1)?.phase === 'uncertain');
    assert.equal(f.statuses.some(x => x.phase === 'cancelled'), false); f.control.close();
  }
});

test('uncertain session construction or busy runtime is never reported unavailable', async () => {
  const statuses = [];
  const first = new TestControl({ async readCommand() { return command(); }, async writeStatus(v) { statuses.push(v); },
    async readDisabled() { return []; }, makeSession() { throw new Error('unknown construction outcome'); } });
  first.hint(); await until(() => statuses.length === 1); assert.equal(statuses[0].phase, 'uncertain'); first.close();
  const f = fixture({ async start() { return 'busy'; }, async cancel() { return 'cancelled'; } });
  f.control.hint(); await until(() => f.statuses.some(x => x.phase === 'uncertain')); f.control.close();
});

test('a dispatched start rejection remains uncertain because publication may have occurred', async () => {
  const f = fixture({ async start() { return 'unavailable'; }, async cancel() { return 'cancelled'; } });
  f.control.hint(); await until(() => f.statuses.some(x => x.phase === 'uncertain'));
  f.set(command('stop')); f.control.hint(id);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(f.statuses.some(x => x.phase === 'unavailable' || x.phase === 'cancelled'), false); f.control.close();
});

test('construction failure remains uncertain after a subsequent matching stop', async () => {
  let current = command(); const statuses = [];
  const control = new TestControl({ async readCommand() { return current; }, async writeStatus(v) { statuses.push(v); },
    async readDisabled() { return []; }, makeSession() { throw new Error('partial construction may have happened'); } });
  control.hint(); await until(() => statuses.at(-1)?.phase === 'uncertain');
  current = command('stop'); control.hint(id); await new Promise(resolve => setImmediate(resolve));
  assert.equal(statuses.at(-1)?.phase, 'uncertain'); assert.equal(statuses.some(x => x.phase === 'cancelled'), false); control.close();
});

test('a start received as stop does not construct a session or claim OS state', async () => {
  let made = 0; const statuses = [];
  const control = new TestControl({ async readCommand() { return command('stop'); }, async writeStatus(v) { statuses.push(v); },
    async readDisabled() { throw new Error('unexpected'); }, makeSession() { made++; throw new Error('unexpected'); } });
  control.hint(); await until(() => statuses.length === 1); assert.equal(statuses[0].phase, 'cancelled'); assert.equal(made, 0); control.close();
});

test('a failed cancelled publication is retried only after reading the matching stop again', async () => {
  for (const initiallyActive of [false, true]) {
    let current = command(initiallyActive ? 'start' : 'stop');
    let cancels = 0;
    let attempted = 0;
    let reads = 0;
    const pending = deferred();
    const statuses = [];
    const control = new TestControl({
      async readCommand() { reads++; return current; },
      async writeStatus(value) {
        if (value.phase === 'cancelled') {
          if (++attempted === 1) throw new Error('journal busy');
          await pending.promise;
        }
        statuses.push(value);
      },
      async readDisabled() { return []; },
      makeSession() { return { async start() { return 'active'; }, async cancel() { cancels++; return 'cancelled'; } }; },
    });
    control.hint();
    if (initiallyActive) {
      await until(() => statuses.at(-1)?.phase === 'active');
      current = command('stop');
      control.hint();
    }
    await until(() => attempted === 1);
    current = { ...command('stop'), id: 'f'.repeat(32) };
    const nextRead = reads + 1;
    control.hint();
    await until(() => reads >= nextRead);
    assert.equal(attempted, 1);
    current = command('stop');
    control.hint();
    await until(() => attempted === 2);
    control.hint();
    control.hint(id);
    await new Promise(resolve => setImmediate(resolve));
    assert.equal(attempted, 2);
    pending.resolve();
    await until(() => statuses.at(-1)?.phase === 'cancelled');
    control.hint();
    await new Promise(resolve => setImmediate(resolve));
    assert.equal(attempted, 2);
    assert.equal(cancels, initiallyActive ? 1 : 0);
    assert.equal(statuses.at(-1).id, current.id);
    control.close();
  }
});
