import test from 'node:test';
import assert from 'node:assert/strict';
import { RegionPreferenceStore } from '../../entry/src/main/ets/subscription/RegionPreferenceStore.ts';

function backend(initial) {
  let value = initial, reads = 0;
  const writes = [];
  return { get value() { return value; }, get reads() { return reads; }, writes,
    async read() { reads++; return value; },
    async write(next) { writes.push(next); value = next; } };
}
function deferred() { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; }

test('fresh settings, persisted disable and reload contain region IDs only', async () => {
  const data = backend(); const store = new RegionPreferenceStore(data);
  assert.deepEqual(await store.load(), []);
  assert.deepEqual(await store.setEnabled('sg', false), ['sg']);
  assert.deepEqual(await store.setEnabled('hk', false), ['hk', 'sg']);
  assert.equal(data.value, '{"version":1,"disabled":["hk","sg"]}');
  assert.deepEqual(await new RegionPreferenceStore(data).load(), ['hk','sg']);
  const value = await store.load(); value.push('us');
  assert.deepEqual(await store.load(), ['hk','sg']);
});

test('concurrent operations serialize and preserve both choices', async () => {
  const writes = [], first = deferred(), started = deferred();
  const store = new RegionPreferenceStore({
    async read() { return undefined; },
    async write(v) { writes.push(v); if (writes.length === 1) { started.resolve(); await first.promise; } }
  });
  const one = store.setEnabled('sg', false);
  await started.promise;
  const two = store.setEnabled('hk', false);
  const inspect = store.load();
  assert.equal(writes.length, 1);
  first.resolve();
  assert.deepEqual(await one, ['sg']);
  assert.deepEqual(await two, ['hk','sg']);
  assert.deepEqual(await inspect, ['hk','sg']);
  assert.equal(writes.length, 2);
});

test('bad persisted data fails closed and remains failed', async () => {
  for (const raw of ['', '[]', '{"version":2,"disabled":[]}', '{"version":1,"disabled":["invalid"]}',
    '{"version":1,"disabled":["hk","hk"]}', '{"version":1,"disabled":[],"nodes":[]}',
    '{"version":1,"disabled":["hk"],"disabled":[]}', '{"version":1,"disabled":["sg","hk"]}',
    '{ "version":1,"disabled":[]}', 'x'.repeat(1025)]) {
    const data = backend(raw); const store = new RegionPreferenceStore(data);
    await assert.rejects(store.load(), { message: 'region settings unavailable' });
    await assert.rejects(store.setEnabled('hk', true), { message: 'region settings unavailable' });
    assert.equal(data.writes.length, 0);
  }
});

test('read or uncertain write failures never return success and block later operations', async () => {
  let writes = 0;
  const missing = new RegionPreferenceStore({ async read() { throw Error('secret'); }, async write() { writes++; } });
  await assert.rejects(missing.load(), { message: 'region settings unavailable' });
  await assert.rejects(missing.setEnabled('hk', false), { message: 'region settings unavailable' });
  assert.equal(writes, 0);
  const dirty = new RegionPreferenceStore({ async read() { return undefined; }, async write() { writes++; throw Error('flush failed'); } });
  await assert.rejects(dirty.setEnabled('hk', false), { message: 'region settings unavailable' });
  await assert.rejects(dirty.load(), { message: 'region settings unavailable' });
  assert.equal(writes, 1);
});

test('failure in first concurrent write makes queued updates fail without issuing them', async () => {
  const started = deferred(), release = deferred(); let count = 0;
  const store = new RegionPreferenceStore({ async read() { return undefined; }, async write() { count++; started.resolve(); await release.promise; throw Error('failed'); } });
  const first = store.setEnabled('hk', false); await started.promise;
  const second = store.setEnabled('sg', false); release.resolve();
  await assert.rejects(first, { message: 'region settings unavailable' });
  await assert.rejects(second, { message: 'region settings unavailable' });
  assert.equal(count, 1);
});
