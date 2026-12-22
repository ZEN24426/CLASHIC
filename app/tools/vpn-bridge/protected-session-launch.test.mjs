import test from 'node:test';
import assert from 'node:assert/strict';
import { ProtectedSessionLaunch } from '../../entry/src/main/ets/vpn/ProtectedSessionLaunch.ts';

const pending = () => { let resolve, reject; const promise = new Promise((a, b) => { resolve = a; reject = b; }); return { promise, resolve, reject }; };
function harness(overrides = {}) {
  const events = [];
  const session = { start: async () => { events.push('start'); return 'active'; }, cancel: async () => { events.push('cancel'); return 'cancelled'; } };
  const ports = {
    prepare: async () => { events.push('protect'); },
    assertLoadAllowed: () => { events.push('authorize'); },
    loadFactory: async () => { events.push('load'); return () => { events.push('construct'); return session; }; },
    invalidate: () => events.push('invalidate'),
    ...overrides
  };
  return { events, session, launch: new ProtectedSessionLaunch(ports) };
}

test('protection and authorization strictly precede module load and session start', async () => {
  const h = harness();
  assert.equal(await h.launch.start(0, 100, []), 'active');
  assert.deepEqual(h.events, ['protect', 'authorize', 'load', 'construct', 'start']);
  assert.equal(await h.launch.cancel(), 'uncertain');
  assert.deepEqual(h.events.slice(-2), ['invalidate', 'cancel']);
});

test('the immutable listener choice reaches the session constructor', async () => {
  let choice;
  const h = harness({ loadFactory: async () => approved => { choice = approved; return h.session; } });
  assert.equal(await h.launch.start(0, 100, [], true), 'active');
  assert.equal(choice, true);
});

test('a failed protection or closed loading gate never loads the core', async () => {
  for (const override of [
    { prepare: async () => { throw Error('unavailable'); } },
    { assertLoadAllowed: () => { throw Error('closed'); } }
  ]) {
    const h = harness(override);
    assert.equal(await h.launch.start(0, 100, []), 'uncertain');
    assert.equal(h.events.includes('load'), false);
    assert.equal(h.events.includes('invalidate'), true);
  }
});

test('cancellation during protection prevents loading, and a late result stays uncertain', async () => {
  const gate = pending(); const h = harness({ prepare: () => gate.promise });
  const start = h.launch.start(0, 100, []);
  assert.equal(await h.launch.cancel(), 'uncertain');
  gate.resolve();
  assert.equal(await start, 'uncertain');
  assert.equal(h.events.includes('load'), false);
});

test('cancellation during module load prevents construction and start', async () => {
  const gate = pending(); const h = harness({ loadFactory: () => gate.promise });
  const start = h.launch.start(0, 100, []);
  await Promise.resolve();
  assert.equal(await h.launch.cancel(), 'uncertain');
  gate.resolve(() => { h.events.push('construct'); return h.session; });
  assert.equal(await start, 'uncertain');
  assert.equal(h.events.includes('construct'), false);
  assert.equal(h.events.includes('start'), false);
});

test('load failure and construction failure remain uncertain and cannot retry', async () => {
  for (const loadFactory of [async () => { throw Error('failed'); }, async () => () => { throw Error('failed'); }]) {
    const h = harness({ loadFactory });
    assert.equal(await h.launch.start(0, 100, []), 'uncertain');
    assert.equal(await h.launch.start(0, 100, []), 'cancelled');
    assert.equal(await h.launch.cancel(), 'uncertain');
  }
});

test('cancel before start dispatches no protection or core load', async () => {
  const h = harness();
  assert.equal(await h.launch.cancel(), 'cancelled');
  assert.equal(await h.launch.start(0, 100, []), 'cancelled');
  assert.deepEqual(h.events, ['invalidate']);
});

test('a late active result after cancel remains uncertain', async () => {
  const started = pending(); const h = harness();
  h.session.start = () => started.promise;
  const start = h.launch.start(0, 100, []);
  await Promise.resolve(); await Promise.resolve();
  assert.equal(await h.launch.cancel(), 'uncertain');
  started.resolve('active');
  assert.equal(await start, 'uncertain');
});

test('non-active result after module load does not claim clean cancellation', async () => {
  const h = harness();
  h.session.start = async () => 'cancelled';
  assert.equal(await h.launch.start(0, 100, []), 'uncertain');
  assert.equal(h.events.includes('invalidate'), true);
});
