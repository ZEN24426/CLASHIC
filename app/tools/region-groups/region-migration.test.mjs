import test from 'node:test';
import assert from 'node:assert/strict';
import { migrateRegionPreferences } from '../../entry/src/main/ets/subscription/RegionPreferenceMigration.ts';

const value = disabled => JSON.stringify({ version: 1, disabled });
function backend(initial) {
  let current = initial; let writes = 0;
  return { async read() { return current; }, async write(v) { writes++; current = v; }, get value() { return current; }, get writes() { return writes; } };
}
function lock() { let held = false; return { async acquire() { if (held) return false; held = true; return true; }, async release() { held = false; return true; } }; }

test('copies validated legacy selection without modifying it and leaves new data authoritative', async () => {
  const old = backend(value(['hk', 'sg'])), next = backend(undefined), lease = lock();
  await migrateRegionPreferences(old, next, lease);
  assert.equal(next.value, value(['hk', 'sg'])); assert.equal(old.writes, 0); assert.equal(next.writes, 1);
  await old.write(value([]));
  await migrateRegionPreferences(old, next, lease);
  assert.equal(next.value, value(['hk', 'sg'])); assert.equal(next.writes, 1);
});

test('fresh profile creates canonical empty selection; corrupt values never reset', async () => {
  const next = backend(undefined); await migrateRegionPreferences(backend(undefined), next, lock());
  assert.equal(next.value, value([]));
  for (const bad of ['', 'invalid', '{"version":1,"disabled":["hk"],"disabled":[]}']) {
    const a = backend(bad), b = backend(undefined);
    await assert.rejects(migrateRegionPreferences(a, b, lock()), { message: 'region settings unavailable' });
    assert.equal(b.writes, 0);
    const c = backend(bad);
    await assert.rejects(migrateRegionPreferences(backend(value(['hk'])), c, lock()), { message: 'region settings unavailable' });
    assert.equal(c.writes, 0);
  }
});

test('busy, read failure, uncertain write, confirmation and release failures do not report success', async () => {
  const old = backend(value(['hk']));
  await assert.rejects(migrateRegionPreferences(old, backend(undefined), { async acquire() { return false; }, async release() { throw Error('unexpected'); } }));
  await assert.rejects(migrateRegionPreferences({ async read() { throw Error('private'); }, async write() {} }, backend(undefined), lock()), { message: 'region settings unavailable' });
  const uncertain = { async read() { return undefined; }, async write() { throw Error('private'); } };
  await assert.rejects(migrateRegionPreferences(old, uncertain, lock()), { message: 'region settings unavailable' });
  const changed = { async read() { return undefined; }, async write() {} };
  await assert.rejects(migrateRegionPreferences(old, changed, lock()), { message: 'region settings unavailable' });
  await assert.rejects(migrateRegionPreferences(old, backend(value(['hk'])), { async acquire() { return true; }, async release() { return false; } }), { message: 'region settings unavailable' });
});
