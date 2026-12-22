import { test } from 'node:test';
import assert from 'node:assert/strict';
import { ConfigInspectionWorkflow } from '../../entry/src/main/ets/subscription/ConfigInspectionWorkflow.ts';
import { ConfigSaveWorkflow } from '../../entry/src/main/ets/vault/ConfigSaveWorkflow.ts';
import { MAX_SAVED_PROFILE_BYTES } from '../../entry/src/main/ets/vault/VaultTransaction.ts';

const result = { code: 5, counts: [1] };
function deferred() { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; }
function adapters(data = new Uint8Array([1,2,3])) {
  let offset = 0, closed = false;
  return {
    get closed() { return closed; },
    async open() { return { async read(buffer) { const n = Math.min(buffer.length, data.length-offset); buffer.set(data.subarray(offset,offset+n)); offset += n; return n; }, async close() { closed = true; } }; },
    async check() { return result; },
  };
}

test('closes the selected file before locking and saving; clears borrowed bytes', async () => {
  const flow = new ConfigSaveWorkflow(new ConfigInspectionWorkflow()), source = adapters(); let copy; let released = false;
  let checks = 0;
  source.check = async () => { checks++; return result; };
  const lock = { async acquire() { assert.equal(source.closed, true); return true; }, async release() { released = true; return true; } };
  const store = { async save(bytes) { copy=bytes; assert.deepEqual([...bytes], [1,2,3]); return {status:'saved'}; } };
  const outcome = await flow.save(source, lock, store);
  assert.deepEqual(outcome, {status:'saved', inspection:result}); assert.equal(released, true);
  assert.equal(checks, 1);
  assert.ok(copy.every(v => v === 0));
});

test('does not lock or save when file is too large or fails checks', async () => {
  const closeFailure = adapters();
  const originalOpen = closeFailure.open;
  closeFailure.open = async () => { const r = await originalOpen(); r.close = async () => { throw Error('close'); }; return r; };
  for (const [source, expected] of [
    [adapters(new Uint8Array(MAX_SAVED_PROFILE_BYTES + 1)), 'too-large'],
    [{...adapters(), async check() { return {code:0, counts:[]}; }}, 'invalid-content'],
    [closeFailure, 'unavailable']
  ]) {
    const flow = new ConfigSaveWorkflow(new ConfigInspectionWorkflow()); let locks = 0, writes = 0;
    const outcome = await flow.save(source, { async acquire(){ locks++; return true; }, async release(){ return true; } }, { async save(){ writes++; return {status:'saved'}; } });
    assert.equal(outcome.status, expected); assert.equal(locks,0); assert.equal(writes,0);
  }
});

test('cancels before commit and reports uncertainty if cancelled during commit', async () => {
  for (const phase of ['lock', 'save']) {
    const flow = new ConfigSaveWorkflow(new ConfigInspectionWorkflow()), gate = deferred(); let entered = false, writes = 0, released = false;
    const lock = { async acquire() { if (phase === 'lock') { entered=true; await gate.promise; } return true; }, async release() { released=true; return true; } };
    const store = { async save() { writes++; if (phase === 'save') { entered=true; await gate.promise; } return {status:'saved'}; } };
    const action = flow.save(adapters(), lock, store);
    while (!entered) await new Promise(resolve => setImmediate(resolve));
    assert.equal(flow.commitInProgress, phase === 'save');
    flow.cancel(); gate.resolve(); const result = await action;
    assert.equal(result.status, phase === 'lock' ? 'cancelled' : 'uncertain');
    assert.equal(writes, phase === 'lock' ? 0 : 1); assert.equal(released, true);
    assert.equal(flow.commitInProgress, false);
  }
});

test('key loss and release failure never report successful save', async () => {
  const flow = new ConfigSaveWorkflow(new ConfigInspectionWorkflow());
  assert.equal((await flow.save(adapters(), { async acquire(){return true;}, async release(){return true;} }, { async save(){return {status:'key-missing'};} })).status, 'key-missing');
  assert.equal((await flow.save(adapters(), { async acquire(){return true;}, async release(){return false;} }, { async save(){return {status:'saved'};} })).status, 'uncertain');
});

test('cancellation while releasing the lock after a commit reports uncertainty', async () => {
  const flow = new ConfigSaveWorkflow(new ConfigInspectionWorkflow());
  const releaseGate = deferred(); let releasing = false; let borrowed;
  const lock = {
    async acquire() { return true; },
    async release() { releasing = true; await releaseGate.promise; return true; }
  };
  const action = flow.save(adapters(), lock, { async save(bytes) { borrowed = bytes; return { status: 'saved' }; } });
  while (!releasing) await new Promise(resolve => setImmediate(resolve));
  flow.cancel(); releaseGate.resolve();
  assert.equal((await action).status, 'uncertain');
  assert.ok(borrowed.every(v => v === 0));
  assert.equal(flow.commitInProgress, false);
});
