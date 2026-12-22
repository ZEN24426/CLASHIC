import { test } from 'node:test';
import assert from 'node:assert/strict';
import { ConfigInspectionWorkflow } from '../../entry/src/main/ets/subscription/ConfigInspectionWorkflow.ts';

function deferred() { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; }
function makeReader(bytes) {
  let pos = 0; let closes = 0; const borrowed = [];
  return {
    borrowed, get closes() { return closes; },
    async read(buffer) { borrowed.push(buffer); const n = Math.min(buffer.length, bytes.length - pos); buffer.set(bytes.subarray(pos, pos+n)); pos += n; return n; },
    async close() { closes++; },
  };
}
const result = { code: 7, counts: [1, 0, 1] };

test('checks selected bytes, closes the file and clears temporary buffers', async () => {
  const reader = makeReader(new Uint8Array([1,2,3])); let checked;
  const outcome = await new ConfigInspectionWorkflow().inspect({
    async open() { return reader; },
    async check(bytes) { checked = bytes; assert.deepEqual([...bytes], [1,2,3]); return result; },
  });
  assert.equal(outcome.status, 'checked'); assert.equal(outcome.value, result);
  assert.equal(reader.closes, 1); assert.ok(checked.every(x => x === 0));
  assert.ok(reader.borrowed.every(x => x.every(v => v === 0)));
});

test('handles empty and oversized input without invoking the checker', async () => {
  for (const [size, expected] of [[0, 'empty'], [256*1024, 'checked'], [256*1024+1, 'too-large']]) {
    const reader = makeReader(new Uint8Array(size).fill(7)); let checks = 0;
    const outcome = await new ConfigInspectionWorkflow().inspect({ async open() { return reader; }, async check() { checks++; return result; } });
    assert.equal(outcome.status, expected); assert.equal(checks, expected === 'checked' ? 1 : 0); assert.equal(reader.closes, 1);
  }
  const reader = makeReader(new Uint8Array(48*1024+1)); let called = false;
  const outcome = await new ConfigInspectionWorkflow().inspect({ async open() { return reader; }, async check() { called = true; return result; } }, 48*1024);
  assert.equal(outcome.status, 'too-large'); assert.equal(called, false); assert.equal(reader.closes, 1);
});

test('invalidates late open, read, checking and close, blocks re-entry until cleanup', async () => {
  for (const stage of ['open', 'read', 'check', 'close']) {
    const workflow = new ConfigInspectionWorkflow(); const pending = deferred(); let reached = false;
    const reader = makeReader(new Uint8Array([1]));
    const originalRead = reader.read; const originalClose = reader.close;
    if (stage === 'read') reader.read = async b => { reached = true; await pending.promise; return originalRead(b); };
    if (stage === 'close') reader.close = async () => { reached = true; await pending.promise; return originalClose(); };
    const op = workflow.inspect({
      async open() { if (stage === 'open') { reached = true; await pending.promise; } return reader; },
      async check() { if (stage === 'check') { reached = true; await pending.promise; } return result; },
    });
    while (!reached) await new Promise(resolve => setImmediate(resolve));
    workflow.cancel();
    assert.equal((await workflow.inspect({ async open() { throw Error(); }, async check() { return result; } })).status, 'busy');
    pending.resolve();
    assert.equal((await op).status, 'cancelled'); assert.equal(reader.closes, 1);
    assert.ok(reader.borrowed.every(x => x.every(v => v === 0)));
  }
});

test('suppresses underlying errors and never reports success if close fails', async () => {
  for (const stage of ['open', 'read', 'check', 'close']) {
    const reader = makeReader(new Uint8Array([1]));
    if (stage === 'read') reader.read = async () => { throw Error('private'); };
    if (stage === 'close') reader.close = async () => { throw Error('private'); };
    const outcome = await new ConfigInspectionWorkflow().inspect({
      async open() { if (stage === 'open') throw Error('private'); return reader; },
      async check() { if (stage === 'check') throw Error('private'); return result; },
    });
    assert.deepEqual(outcome, { status: stage === 'close' ? 'close-failed' : 'rejected' });
  }
});
