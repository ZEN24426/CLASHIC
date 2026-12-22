import { test } from 'node:test';
import assert from 'node:assert/strict';
import { VpnSession } from './VpnSession.ts';
import { TunConnection } from '../../entry/src/main/ets/vpn/TunConnection.ts';

function fixtures() {
  const calls = [];
  const system = {
    async create() { calls.push('create'); return 9; },
    async destroy() { calls.push('destroy'); }
  };
  const engine = {
    async prepare() { calls.push('prepare'); },
    async attach(fd) { calls.push(`attach:${fd}`); },
    requestCancel() { calls.push('cancel'); },
    async stop() { calls.push('engine-stop'); }
  };
  return { calls, system, engine };
}

function deferred() {
  let resolve, reject;
  const promise = new Promise((a, b) => { resolve = a; reject = b; });
  return { promise, resolve, reject };
}

async function invalidFdErrorFromAnotherAdapter() {
  const other = new TunConnection(() => {}, { async create() { return -1; }, async destroy() {} });
  try { await other.create(); } catch (error) { return error; }
  throw Error('expected invalid descriptor failure');
}

test('missing engine refuses to create a VPN', async () => {
  const { calls, system } = fixtures();
  const session = new VpnSession(system, null);
  await assert.rejects(session.start(), /no verified/);
  assert.deepEqual(calls, []);
  assert.equal(session.state, 'idle');
});

test('prepares before creating and tears down both sides', async () => {
  const { calls, system, engine } = fixtures();
  const session = new VpnSession(system, engine);
  await session.start();
  assert.equal(session.state, 'active');
  assert.deepEqual(calls, ['prepare', 'create', 'attach:9']);
  await session.stop();
  assert.equal(session.state, 'idle');
  assert.ok(calls.includes('engine-stop') && calls.includes('destroy'));
});

test('a session using the one-shot TUN cannot restart after successful cleanup', async () => {
  const x = fixtures();
  const tun = new TunConnection(() => {}, {
    async create() { x.calls.push('create'); return 9; },
    async destroy() { x.calls.push('destroy'); }
  });
  const session = new VpnSession(tun, x.engine);
  await session.start();
  await session.stop();
  assert.equal(tun.state, 'closed');
  assert.equal(session.state, 'closed');
  const callsAfterStop = [...x.calls];
  await assert.rejects(session.start(), /not idle/);
  assert.deepEqual(x.calls, callsAfterStop);
});

test('failed prepare avoids VPN; failed create does not destroy unknown ownership', async () => {
  const a = fixtures();
  a.engine.prepare = async () => { throw Error('prepare'); };
  const first = new VpnSession(a.system, a.engine);
  await assert.rejects(first.start(), /prepare/);
  assert.ok(!a.calls.includes('create') && !a.calls.includes('destroy'));
  assert.equal(first.state, 'idle');

  const b = fixtures();
  b.system.create = async () => { b.calls.push('create'); throw Error('uncertain'); };
  const second = new VpnSession(b.system, b.engine);
  await assert.rejects(second.start(), /cleanup is required/);
  assert.ok(!b.calls.includes('destroy') && b.calls.includes('engine-stop'));
  assert.equal(second.state, 'cleanup-required');
  await assert.rejects(second.stop(), /ownership requires reconciliation/);
  await assert.rejects(second.start(), /not idle/);
});

test('invalid fd and attachment failure clean up both sides', async () => {
  for (const invalid of [true, false]) {
    const x = fixtures();
    if (invalid) x.system.create = async () => -1;
    else x.engine.attach = async () => { throw Error('attach'); };
    const session = new VpnSession(x.system, x.engine);
    await assert.rejects(session.start());
    assert.ok(x.calls.includes('destroy') && x.calls.includes('engine-stop'));
    assert.equal(session.state, 'idle');
  }
});

test('an out-of-range descriptor never reaches the engine and confirmed ownership is cleaned', async () => {
  for (const fd of [2147483648, 4294967303, Number.MAX_SAFE_INTEGER]) {
    const x = fixtures();
    const tun = new TunConnection(() => {}, {
      async create() { x.calls.push('create'); return fd; },
      async destroy() { x.calls.push('destroy'); }
    });
    const session = new VpnSession(tun, x.engine);
    await assert.rejects(session.start(), /invalid TUN fd/);
    assert.equal(session.state, 'closed');
    assert.equal(tun.state, 'closed');
    assert.equal(x.calls.filter(c => c === 'destroy').length, 1);
    assert.ok(!x.calls.some(c => c.startsWith('attach')));
  }
});

test('a direct adapter cannot pass an out-of-range descriptor to the engine', async () => {
  const x = fixtures();
  x.system.create = async () => 4294967303;
  const session = new VpnSession(x.system, x.engine);
  await assert.rejects(session.start(), /invalid TUN fd/);
  assert.ok(x.calls.includes('destroy') && x.calls.includes('engine-stop'));
  assert.ok(!x.calls.some(c => c.startsWith('attach')));
});

test('real TUN wrapper reports resolved invalid fd as owned and session cleans it up', async () => {
  const x = fixtures();
  const tun = new TunConnection(() => {}, {
    async create() { x.calls.push('create'); return -1; },
    async destroy() { x.calls.push('destroy'); }
  });
  const session = new VpnSession(tun, x.engine);
  await assert.rejects(session.start(), /invalid TUN fd/);
  assert.equal(tun.state, 'closed');
  assert.equal(session.state, 'closed');
  assert.equal(x.calls.filter(c => c === 'destroy').length, 1);
  assert.ok(!x.calls.some(c => c.startsWith('attach')));
});

test('backend cannot claim TUN ownership via a forged invalid-fd error', async () => {
  const x = fixtures();
  const forged = await invalidFdErrorFromAnotherAdapter();
  const tun = new TunConnection(() => {}, {
    async create() { throw forged; },
    async destroy() { x.calls.push('destroy'); }
  });
  const session = new VpnSession(tun, x.engine);
  await assert.rejects(session.start(), /cleanup is required/);
  assert.equal(tun.state, 'uncertain');
  assert.equal(session.state, 'cleanup-required');
  assert.ok(!x.calls.includes('destroy'));
});

test('authorization cannot claim TUN ownership via a forged invalid-fd error', async () => {
  const x = fixtures();
  const forged = await invalidFdErrorFromAnotherAdapter();
  const tun = new TunConnection(() => { throw forged; }, {
    async create() { x.calls.push('create'); return 9; },
    async destroy() { x.calls.push('destroy'); }
  });
  const session = new VpnSession(tun, x.engine);
  await assert.rejects(session.start(), /TUN authorization denied/);
  assert.equal(tun.state, 'idle');
  assert.equal(session.state, 'idle');
  assert.ok(!x.calls.includes('create') && !x.calls.includes('destroy'));
});

test('direct VpnSystem cannot reuse another adapter ownership proof', async () => {
  const x = fixtures();
  const forged = await invalidFdErrorFromAnotherAdapter();
  x.system.create = async () => { throw forged; };
  const session = new VpnSession(x.system, x.engine);
  await assert.rejects(session.start(), /cleanup is required/);
  assert.equal(session.state, 'cleanup-required');
  assert.ok(!x.calls.includes('destroy'));
});

test('stop during pending create prevents attach and destroys late result', async () => {
  const x = fixtures();
  const pending = deferred();
  x.system.create = async () => { x.calls.push('create'); return pending.promise; };
  const session = new VpnSession(x.system, x.engine);
  const starting = session.start();
  await new Promise(resolve => setImmediate(resolve));
  const stopping = session.stop();
  pending.resolve(9);
  await assert.rejects(starting, /cancelled/);
  await stopping;
  assert.ok(!x.calls.includes('attach:9'));
  assert.ok(x.calls.includes('destroy') && x.calls.includes('engine-stop'));
  assert.equal(session.state, 'idle');
});

test('extension invalidation plus session close stops engine before late-owned TUN cleanup', async () => {
  const created = deferred();
  const stopped = deferred();
  const calls = [];
  const tun = new TunConnection(() => {}, {
    create() { calls.push('create'); return created.promise; },
    async destroy() { calls.push('destroy'); }
  });
  const engine = {
    async prepare() { calls.push('prepare'); },
    async attach() { calls.push('attach'); },
    requestCancel() { calls.push('cancel'); },
    stop() { calls.push('engine-stop'); return stopped.promise; }
  };
  const session = new VpnSession(tun, engine);
  const starting = session.start();
  const rejectedStart = assert.rejects(starting, /shutdown/);
  await new Promise(resolve => setImmediate(resolve));
  assert.ok(calls.includes('create'));
  // Mirrors the synchronous part of VpnExtensionAbility.onDestroy(). A future
  // coordinator must also call session.close(); that binding does not exist yet.
  tun.invalidate();
  const closing = session.close();
  created.resolve(9);
  await new Promise(resolve => setImmediate(resolve));
  assert.ok(calls.includes('engine-stop'));
  assert.ok(!calls.includes('destroy') && !calls.includes('attach'));
  await assert.rejects(session.start(), /not idle/);
  stopped.resolve();
  await rejectedStart;
  await closing;
  assert.equal(session.state, 'closed');
  assert.equal(tun.state, 'closed');
  await tun.shutdown();
  assert.equal(calls.filter(c => c === 'destroy').length, 1);
  await assert.rejects(session.start(), /not idle/);
});

test('timed-out close keeps restart blocked and becomes closed after late cleanup', async () => {
  const x = fixtures();
  const pendingStop = deferred();
  x.engine.stop = () => { x.calls.push('engine-stop'); return pendingStop.promise; };
  const session = new VpnSession(x.system, x.engine);
  await session.start();
  await assert.rejects(session.close(5), /still pending/);
  await assert.rejects(session.start(), /not idle/);
  assert.ok(!x.calls.includes('destroy'));
  pendingStop.resolve();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(session.state, 'closed');
  assert.equal(x.calls.filter(c => c === 'destroy').length, 1);
  await assert.rejects(session.start(), /not idle/);
});

test('rejects overlapping starts and shares concurrent stop', async () => {
  const x = fixtures();
  const pending = deferred();
  x.engine.prepare = async () => pending.promise;
  const session = new VpnSession(x.system, x.engine);
  const starting = session.start();
  await assert.rejects(session.start(), /not idle/);
  const one = session.stop(), two = session.stop();
  pending.resolve();
  await assert.rejects(starting, /cancelled/);
  await Promise.all([one, two]);
  assert.equal(x.calls.filter(c => c === 'engine-stop').length, 1);
  assert.ok(!x.calls.includes('create'));
});

test('a reentrant cancellation hook joins the same stop without recursion', async () => {
  const x = fixtures();
  let reentered;
  const session = new VpnSession(x.system, x.engine);
  x.engine.requestCancel = () => {
    x.calls.push('cancel');
    reentered = session.stop();
  };
  await session.start();
  await session.stop();
  await reentered;
  assert.equal(session.state, 'idle');
  assert.equal(x.calls.filter(c => c === 'cancel').length, 1);
  assert.equal(x.calls.filter(c => c === 'engine-stop').length, 1);
  assert.equal(x.calls.filter(c => c === 'destroy').length, 1);
});

test('an invalidation getter failure cannot bypass ordered engine and VPN cleanup', async () => {
  const x = fixtures();
  const system = { singleUse: true, create: x.system.create, destroy: x.system.destroy,
    get invalidate() { throw new Error('unavailable'); } };
  const session = new VpnSession(system, x.engine);
  await session.start(); await session.stop();
  assert.ok(x.calls.indexOf('engine-stop') < x.calls.indexOf('destroy'));
  assert.equal(session.state, 'closed'); await assert.rejects(session.start(), /not idle/);
});

test('a start cannot begin while an idle stop is waiting to run', async () => {
  const x = fixtures();
  const session = new VpnSession(x.system, x.engine);
  const stopping = session.stop();
  await assert.rejects(session.start(), /not idle/);
  await stopping;
  assert.equal(session.state, 'idle');
  assert.ok(!x.calls.includes('create'));
});

test('immediate stop before adapter work does not prepare or create', async () => {
  const x = fixtures();
  const session = new VpnSession(x.system, x.engine);
  const starting = session.start();
  const stopping = session.stop();
  await assert.rejects(starting, /cancelled/);
  await stopping;
  assert.ok(!x.calls.includes('prepare') && !x.calls.includes('create'));
  assert.equal(session.state, 'idle');
});

test('stop requests cancellation of a pending attach before cleanup', async () => {
  const x = fixtures();
  const pending = deferred();
  x.engine.attach = async () => { x.calls.push('attach'); await pending.promise; };
  x.engine.requestCancel = () => { x.calls.push('cancel'); pending.resolve(); };
  const session = new VpnSession(x.system, x.engine);
  const starting = session.start();
  await new Promise(resolve => setImmediate(resolve));
  const stopping = session.stop();
  await assert.rejects(starting, /cancelled/);
  await stopping;
  assert.ok(x.calls.indexOf('cancel') < x.calls.indexOf('destroy'));
  assert.equal(session.state, 'idle');
});

test('failed engine stop keeps the TUN until a successful retry', async () => {
  const x = fixtures();
  let failing = true;
  x.engine.stop = () => { x.calls.push('engine-stop'); if (failing) throw Error('failed'); return Promise.resolve(); };
  const session = new VpnSession(x.system, x.engine);
  await session.start();
  await assert.rejects(session.stop(), /cleanup.*required/);
  assert.equal(session.state, 'cleanup-required');
  assert.ok(!x.calls.includes('destroy'));
  await assert.rejects(session.start(), /not idle/);
  failing = false;
  await session.stop();
  assert.equal(session.state, 'idle');
  assert.equal(x.calls.filter(c => c === 'destroy').length, 1);
});

test('caller cannot overwrite state or cleanup guards to restart an unverified session', async () => {
  const x = fixtures();
  x.engine.stop = async () => { throw Error('still running'); };
  const session = new VpnSession(x.system, x.engine);
  await session.start();
  await assert.rejects(session.stop(), /cleanup.*required/);
  assert.equal(session.state, 'cleanup-required');
  assert.equal(Reflect.set(session, 'state', 'idle'), false);
  for (const name of ['closed', 'engineCleanup', 'vpnCleanup', 'stopTask', 'createOutcomeUnknown']) {
    Reflect.set(session, name, false);
  }
  assert.equal(session.startInternal, undefined);
  assert.equal(session.cleanup, undefined);
  await assert.rejects(session.start(), /not idle/);
  assert.equal(session.state, 'cleanup-required');
  assert.ok(!x.calls.includes('destroy'));
});

test('system destroy waits for packet engine stop to settle', async () => {
  const x = fixtures();
  const stopped = deferred();
  x.engine.stop = async () => { x.calls.push('engine-stop'); await stopped.promise; };
  const session = new VpnSession(x.system, x.engine);
  await session.start();
  const stopping = session.stop();
  await new Promise(resolve => setImmediate(resolve));
  assert.ok(x.calls.includes('engine-stop'));
  assert.ok(!x.calls.includes('destroy'));
  await assert.rejects(session.start(), /not idle/);
  stopped.resolve();
  await stopping;
  assert.ok(x.calls.indexOf('engine-stop') < x.calls.indexOf('destroy'));
  assert.equal(session.state, 'idle');
});

test('timed out stop remains pending, blocks restart, and cleans up after late completion', async () => {
  const x = fixtures();
  const stopped = deferred();
  x.engine.stop = async () => { x.calls.push('engine-stop'); await stopped.promise; };
  const session = new VpnSession(x.system, x.engine);
  await session.start();
  await assert.rejects(session.stop(5), /still pending/);
  assert.equal(session.state, 'stopping');
  assert.ok(!x.calls.includes('destroy'));
  await assert.rejects(session.start(), /not idle/);
  const joined = session.stop(1000);
  stopped.resolve();
  await joined;
  assert.equal(session.state, 'idle');
  assert.equal(x.calls.filter(c => c === 'destroy').length, 1);
});

test('timed out create does not destroy until its late result proves ownership', async () => {
  const x = fixtures();
  const created = deferred();
  x.system.create = async () => { x.calls.push('create'); return created.promise; };
  const session = new VpnSession(x.system, x.engine);
  const starting = session.start();
  const rejectedStart = assert.rejects(starting, /cancelled/);
  await new Promise(resolve => setImmediate(resolve));
  await assert.rejects(session.stop(5), /still pending/);
  assert.ok(!x.calls.includes('destroy'));
  await assert.rejects(session.start(), /not idle/);
  const joined = session.stop(1000);
  created.resolve(9);
  await rejectedStart;
  await joined;
  assert.ok(!x.calls.includes('attach:9'));
  assert.equal(x.calls.filter(c => c === 'destroy').length, 1);
  assert.equal(session.state, 'idle');
});
