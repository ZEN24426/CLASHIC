import { test } from 'node:test';
import assert from 'node:assert/strict';
import { OfflineConfigInspection } from './OfflineConfigInspection.ts';

function deferred() {
  let resolve;
  const promise = new Promise(r => { resolve = r; });
  return { promise, resolve };
}
function readerFor(bytes, step = 16384) {
  let offset = 0;
  let closed = 0;
  const buffers = [];
  return {
    buffers,
    get closed() { return closed; },
    async read(buffer) {
      buffers.push(buffer);
      const count = Math.min(bytes.length - offset, buffer.length, step);
      buffer.set(bytes.subarray(offset, offset + count));
      offset += count;
      return count;
    },
    async close() { closed++; },
  };
}

test('inspects bounded bytes and erases borrowed buffers before returning', async () => {
  const input = new Uint8Array([0x61, 0x62, 0x63]);
  const reader = readerFor(input, 2);
  let borrowed;
  const result = await new OfflineConfigInspection().inspect({
    async open() { return reader; },
    async check(bytes) { assert.deepEqual(bytes, input); borrowed = bytes; return true; },
  });
  assert.equal(result, 'structure-only');
  assert.deepEqual(borrowed, new Uint8Array(3));
  assert.ok(reader.buffers.every(b => b.every(v => v === 0)));
  assert.equal(reader.closed, 1);
});

test('accepts limit and rejects oversized, empty, malformed read counts or incomplete streams', async () => {
  const inspection = new OfflineConfigInspection();
  for (const size of [0, 256 * 1024, 256 * 1024 + 1]) {
    const reader = readerFor(new Uint8Array(size).fill(9));
    let checks = 0;
    const result = await inspection.inspect({
      async open() { return reader; }, async check() { checks++; return true; },
    });
    assert.equal(result, size === 256 * 1024 ? 'structure-only' : 'rejected');
    assert.equal(checks, size === 256 * 1024 ? 1 : 0);
    assert.equal(reader.closed, 1);
  }
  for (const n of [-1, NaN, Infinity, 16385, 0.5]) {
    const reader = { async read() { return n; }, async close() {} };
    assert.equal(await inspection.inspect({ async open() { return reader; }, async check() { throw Error(); } }), 'rejected');
  }
  const reader = { async read(buffer) { buffer[0] = 1; return 1; }, async close() {} };
  assert.equal(await inspection.inspect({ async open() { return reader; }, async check() { throw Error(); } }), 'rejected');
});

test('errors are fixed and cleanup runs on read or checker failure', async () => {
  const inspection = new OfflineConfigInspection();
  for (const stage of ['open', 'read', 'check', 'close']) {
    let copied;
    let closed = 0;
    const reader = {
      async read(buffer) { if (stage === 'read') throw Error('private'); if (copied) return 0; copied = buffer; buffer[0] = 1; return 1; },
      async close() { closed++; if (stage === 'close') throw Error('private'); },
    };
    const result = await inspection.inspect({
      async open() { if (stage === 'open') throw Error('private'); return reader; },
      async check() { if (stage === 'check') throw Error('private'); return false; },
    });
    assert.equal(result, 'rejected');
    assert.equal(closed, stage === 'open' ? 0 : 1);
    if (copied) assert.ok(copied.every(v => v === 0));
  }
});

test('cancellation invalidates late operations and blocks concurrent work until cleanup', async () => {
  const inspection = new OfflineConfigInspection();
  const pending = deferred();
  const reader = readerFor(new Uint8Array([1]));
  let checks = 0;
  const first = inspection.inspect({ open: () => pending.promise, async check() { checks++; return true; } });
  inspection.cancel();
  assert.equal(await inspection.inspect({ async open() { throw Error(); }, async check() { return true; } }), 'busy');
  pending.resolve(reader);
  assert.equal(await first, 'cancelled');
  assert.equal(reader.closed, 1);
  assert.equal(checks, 0);

  const checking = deferred();
  let borrowed;
  const secondReader = readerFor(new Uint8Array([1]));
  const second = inspection.inspect({ async open() { return secondReader; }, check(bytes) { borrowed = bytes; return checking.promise; } });
  while (!borrowed) await new Promise(resolve => setImmediate(resolve));
  inspection.cancel();
  checking.resolve(true);
  assert.equal(await second, 'cancelled');
  assert.equal(borrowed[0], 0);
  assert.equal(secondReader.closed, 1);
});

test('cancellation during close invalidates result and close failure cannot report success', async () => {
  const inspection = new OfflineConfigInspection();
  const closing = deferred();
  const reader = readerFor(new Uint8Array([1]));
  reader.close = () => closing.promise;
  const task = inspection.inspect({ async open() { return reader; }, async check() { return true; } });
  while (reader.buffers.length < 2) await new Promise(resolve => setImmediate(resolve));
  inspection.cancel();
  assert.equal(await inspection.inspect({ async open() { throw Error(); }, async check() { return true; } }), 'busy');
  closing.resolve();
  assert.equal(await task, 'cancelled');
  const failing = readerFor(new Uint8Array([1]));
  failing.close = async () => { throw Error('private'); };
  assert.equal(await inspection.inspect({ async open() { return failing; }, async check() { return true; } }), 'rejected');
});
