import test from 'node:test';
import assert from 'node:assert/strict';
import { SavedProfileInspection } from '../../entry/src/main/ets/subscription/SavedProfileInspection.ts';

function deferred() { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; }
function makeLock(releaseResult = true) {
  return { calls: [], async acquire() { this.calls.push('acquire'); return true; },
    async release() { this.calls.push('release'); return releaseResult; } };
}
const inspection = { code: 7, counts: [1], names: ['fixture'] };

test('reads under lock, inspects after release and clears both plaintext buffers', async () => {
  const lock = makeLock(); const bytes = new Uint8Array([1, 2, 3]); let inspected;
  const vault = { async load() { assert.deepEqual(lock.calls, ['acquire']); return { status: 'ready', data: bytes }; } };
  const result = await new SavedProfileInspection().inspect(lock, vault, async data => {
    assert.deepEqual(lock.calls, ['acquire', 'release']); assert.deepEqual([...data], [1, 2, 3]); inspected = data;
    return inspection;
  });
  assert.equal(result.status, 'checked'); assert.equal(result.value, inspection);
  assert.deepEqual([...bytes], [0, 0, 0]); assert.deepEqual([...inspected], [0, 0, 0]);
});

test('empty and release failure do not inspect; failed release clears plaintext', async () => {
  let calls = 0; const check = async () => { calls++; return inspection; };
  assert.equal((await new SavedProfileInspection().inspect(makeLock(), { async load() { return { status: 'empty' }; } }, check)).status, 'empty');
  const bytes = new Uint8Array([1]);
  assert.equal((await new SavedProfileInspection().inspect(makeLock(false), { async load() { return { status: 'ready', data: bytes }; } }, check)).status, 'unavailable');
  assert.equal(calls, 0); assert.deepEqual([...bytes], [0]);
});

test('cancelling a pending load prevents stale result and permits later work', async () => {
  const flow = new SavedProfileInspection(); const d = deferred(); const bytes = new Uint8Array([2]); let checked = false;
  const lock = makeLock();
  const pending = flow.inspect(lock, { async load() { return d.promise; } }, async () => { checked = true; return inspection; });
  await Promise.resolve(); flow.cancel(); d.resolve({ status: 'ready', data: bytes });
  assert.equal((await pending).status, 'cancelled'); assert.equal(checked, false);
  assert.deepEqual(lock.calls, ['acquire', 'release']); assert.deepEqual([...bytes], [0]);
  assert.equal((await flow.inspect(makeLock(), { async load() { return { status: 'empty' }; } }, async () => inspection)).status, 'empty');
});

test('cancelling pending native inspection discards late result and clears bytes', async () => {
  const flow = new SavedProfileInspection(); const d = deferred(); const started = deferred(); let plaintext;
  const pending = flow.inspect(makeLock(), { async load() { return { status: 'ready', data: new Uint8Array([4]) }; } }, async data => {
    plaintext = data; started.resolve(); return d.promise;
  });
  await started.promise; flow.cancel(); d.resolve(inspection);
  assert.equal((await pending).status, 'cancelled'); assert.deepEqual([...plaintext], [0]);
});

test('rejects unsupported or oversized saved profiles and allows retry after failed acquisition', async () => {
  const flow = new SavedProfileInspection(); let called = 0;
  const check = async () => { called++; return { code: 0, counts: [] }; };
  assert.equal((await flow.inspect({ async acquire() { return false; }, async release() { throw new Error('unexpected'); } }, {}, check)).status, 'unavailable');
  const tooLarge = new Uint8Array(48 * 1024 + 1).fill(8);
  assert.equal((await flow.inspect(makeLock(), { async load() { return { status: 'ready', data: tooLarge }; } }, check)).status, 'unavailable');
  assert.equal(tooLarge[0], 0); assert.equal(called, 0);
  assert.equal((await flow.inspect(makeLock(), { async load() { return { status: 'ready', data: new Uint8Array([1]) }; } }, check)).status, 'unavailable');
});
