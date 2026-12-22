import { test } from 'node:test';
import assert from 'node:assert/strict';
import { TunConnection, assertSystemTunStartBlocked } from '../../entry/src/main/ets/vpn/TunConnection.ts';

function deferred() {
  let resolve, reject;
  const promise = new Promise((a, b) => { resolve = a; reject = b; });
  return { promise, resolve, reject };
}

test('safety gate rejects before any system operation', async () => {
  let calls = 0;
  const lease = new TunConnection(() => { throw Error('not verified'); }, {
    async create() { calls++; return 7; }, async destroy() { calls++; }
  });
  await assert.rejects(lease.create(), /authorization denied/);
  assert.equal(lease.state, 'idle');
  assert.equal(calls, 0);
});

test('caller cannot replace instance authorization, backend, or state to bypass the gate', async () => {
  let calls = 0;
  const lease = new TunConnection(() => { throw Error('not verified'); }, {
    async create() { calls++; return 7; }, async destroy() { calls++; }
  });
  Reflect.set(lease, 'authorize', () => {});
  Reflect.set(lease, 'backend', { async create() { return 7; } });
  Reflect.set(lease, 'current', 'active');
  Reflect.set(lease, 'createTask', Promise.resolve(7));
  assert.equal(Reflect.set(lease, 'state', 'active'), false);
  assert.equal(lease.createInternal, undefined);
  await assert.rejects(lease.create(), /authorization denied/);
  assert.equal(lease.state, 'idle');
  assert.equal(calls, 0);
});

test('system TUN floor proceeds after device evidence and still runs the authorize callback first', async () => {
  let creates = 0; let authorized = 0;
  const lease = new TunConnection(() => assertSystemTunStartBlocked(() => { authorized++; }), {
    async create() { creates++; return 7; }, async destroy() {}
  });
  assert.equal(await lease.create(), 7);
  assert.equal(authorized, 1); assert.equal(creates, 1);
  await lease.destroy();
});

test('base operations remain usable in a subclass', async () => {
  class Adapter extends TunConnection {}
  const lease = new Adapter(() => {}, { async create() { return 7; }, async destroy() {} });
  assert.equal(await lease.create(), 7);
  await lease.destroy();
  assert.equal(lease.state, 'closed');
});

test('reentrant authorization cannot start a second create', async () => {
  let calls = 0;
  let nested;
  let lease;
  lease = new TunConnection(() => { nested = lease.create(); }, {
    async create() { calls++; return 7; }, async destroy() {}
  });
  assert.equal(await lease.create(), 7);
  await assert.rejects(nested, /not idle/);
  assert.equal(calls, 1);
  await lease.destroy();
});

test('only a successful create establishes destroy ownership', async () => {
  let destroys = 0;
  const lease = new TunConnection(() => {}, {
    async create() { throw Error('system'); }, async destroy() { destroys++; }
  });
  await assert.rejects(lease.create(), /reconciliation/);
  assert.equal(lease.state, 'uncertain');
  await assert.rejects(lease.destroy(), /not confirmed/);
  await assert.rejects(lease.create(), /not idle/);
  assert.equal(destroys, 0);
});

test('creation and destruction are serialized and destruction may be retried', async () => {
  const creating = deferred();
  let attempts = 0;
  const lease = new TunConnection(() => {}, {
    create: () => creating.promise,
    async destroy() { attempts++; if (attempts === 1) throw Error('system'); }
  });
  const start = lease.create();
  await assert.rejects(lease.create(), /not idle/);
  await assert.rejects(lease.destroy(), /not confirmed/);
  creating.resolve(7);
  assert.equal(await start, 7);
  await assert.rejects(lease.destroy(), /failed/);
  assert.equal(lease.state, 'active');
  await lease.destroy();
  await lease.destroy();
  assert.equal(attempts, 2);
  assert.equal(lease.state, 'closed');
});

test('a resolved but invalid descriptor is never returned and still permits cleanup', async () => {
  let destroys = 0;
  const lease = new TunConnection(() => {}, {
    async create() { return -1; }, async destroy() { destroys++; }
  });
  await assert.rejects(lease.create(), /invalid/);
  assert.equal(lease.state, 'active');
  await lease.destroy();
  assert.equal(destroys, 1);
});

test('out-of-range native descriptors are rejected while preserving confirmed cleanup', async () => {
  for (const fd of [2147483648, 4294967303, Number.MAX_SAFE_INTEGER, -1, 1.5, NaN, Infinity]) {
    let destroys = 0;
    const lease = new TunConnection(() => {}, {
      async create() { return fd; }, async destroy() { destroys++; }
    });
    await assert.rejects(lease.create(), /invalid/);
    assert.equal(lease.state, 'active');
    await lease.destroy();
    assert.equal(destroys, 1);
    assert.equal(lease.state, 'closed');
  }
});

test('native descriptor integer endpoints remain representable', async () => {
  for (const fd of [0, 2147483647]) {
    const lease = new TunConnection(() => {}, {
      async create() { return fd; }, async destroy() {}
    });
    assert.equal(await lease.create(), fd);
    await lease.destroy();
  }
});

test('shutdown immediately invalidates a queued create before authorization or system calls', async () => {
  let calls = 0;
  const lease = new TunConnection(() => { calls++; }, {
    async create() { calls++; return 7; }, async destroy() { calls++; }
  });
  const starting = lease.create();
  const rejected = assert.rejects(starting, /closing/);
  await lease.shutdown();
  await rejected;
  await assert.rejects(lease.create(), /not idle/);
  assert.equal(lease.state, 'closed');
  assert.equal(calls, 0);
});

test('shutdown during create never exposes late fd and destroys confirmed ownership once', async () => {
  const creating = deferred();
  let creates = 0, destroys = 0;
  const lease = new TunConnection(() => {}, {
    create() { creates++; return creating.promise; }, async destroy() { destroys++; }
  });
  const starting = lease.create();
  const rejected = assert.rejects(starting, /shutdown/);
  await Promise.resolve();
  assert.equal(creates, 1);
  const first = lease.shutdown();
  const second = lease.shutdown();
  assert.equal(first, second);
  await assert.rejects(lease.create(), /not idle/);
  assert.equal(destroys, 0);
  creating.resolve(7);
  await rejected;
  await first;
  assert.equal(destroys, 1);
  assert.equal(lease.state, 'closed');
});

test('shutdown after a rejected create keeps unknown ownership without destroying', async () => {
  const creating = deferred();
  let destroys = 0;
  const lease = new TunConnection(() => {}, {
    create: () => creating.promise, async destroy() { destroys++; }
  });
  const starting = lease.create();
  const rejectedStart = assert.rejects(starting, /reconciliation/);
  await Promise.resolve();
  const stopping = lease.shutdown();
  const rejectedStop = assert.rejects(stopping, /reconciliation/);
  creating.reject(Error('system'));
  await rejectedStart;
  await rejectedStop;
  await assert.rejects(lease.shutdown(), /reconciliation/);
  await assert.rejects(lease.create(), /not idle/);
  assert.equal(lease.state, 'uncertain');
  assert.equal(destroys, 0);
});

test('shutdown after destroy failure permits cleanup retry but never permits restart', async () => {
  let destroys = 0;
  const lease = new TunConnection(() => {}, {
    async create() { return 7; },
    async destroy() { destroys++; if (destroys === 1) throw Error('system'); }
  });
  await lease.create();
  await assert.rejects(lease.shutdown(), /destroy failed/);
  assert.equal(lease.state, 'active');
  await assert.rejects(lease.create(), /not idle/);
  await lease.shutdown();
  assert.equal(destroys, 2);
  assert.equal(lease.state, 'closed');
});

test('shutdown joins an already pending destruction', async () => {
  const destroying = deferred();
  let destroys = 0;
  const lease = new TunConnection(() => {}, {
    async create() { return 7; },
    destroy() { destroys++; return destroying.promise; }
  });
  await lease.create();
  const stop = lease.destroy();
  const shutdown = lease.shutdown();
  await Promise.resolve();
  assert.equal(destroys, 1);
  destroying.resolve();
  await stop;
  await shutdown;
  assert.equal(destroys, 1);
  assert.equal(lease.state, 'closed');
});

test('reentrant shutdown from authorization prevents backend creation', async () => {
  let lease, shutdown;
  let creates = 0;
  lease = new TunConnection(() => { shutdown = lease.shutdown(); }, {
    async create() { creates++; return 7; }, async destroy() {}
  });
  await assert.rejects(lease.create(), /closing/);
  await shutdown;
  assert.equal(creates, 0);
  assert.equal(lease.state, 'closed');
});
