import test from 'node:test';
import assert from 'node:assert/strict';
import { initializeRegionAndProfile, RetryableAsyncCache } from '../../entry/src/main/ets/subscription/RegionStartup.ts';

function deferred() { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; }

test('preference migration releases shared nonblocking lock before profile restore acquires it', async () => {
  let held = false; const calls = []; const gate = deferred();
  const acquire = name => { if (held) { calls.push(`${name}:busy`); return false; } held = true; calls.push(`${name}:acquired`); return true; };
  const run = initializeRegionAndProfile(async () => {
    if (!acquire('preferences')) return false;
    await gate.promise; held = false; calls.push('preferences:released'); return true;
  }, async () => {
    assert.equal(acquire('profile'), true); held = false; calls.push('profile:released');
  }, () => true);
  await Promise.resolve(); assert.deepEqual(calls, ['preferences:acquired']);
  gate.resolve(); await run;
  assert.deepEqual(calls, ['preferences:acquired', 'preferences:released', 'profile:acquired', 'profile:released']);
});

test('does not restore on failed or cancelled preference initialization', async () => {
  let restored = false;
  await initializeRegionAndProfile(async () => false, async () => { restored = true; }, () => true);
  assert.equal(restored, false);
  const gate = deferred(); let current = true;
  const run = initializeRegionAndProfile(async () => { await gate.promise; return true; }, async () => { restored = true; }, () => current);
  current = false; gate.resolve(); await run; assert.equal(restored, false);
});

test('a failed cached initialization can be retried; concurrent callers share one attempt', async () => {
  const cache = new RetryableAsyncCache(); const gate = deferred(); let calls = 0;
  const first = cache.get(async () => { calls++; await gate.promise; throw new Error('lock busy'); });
  const second = cache.get(async () => { calls++; return 'wrong'; });
  assert.equal(first, second); gate.resolve();
  await assert.rejects(first); await assert.rejects(second);
  const third = cache.get(async () => { calls++; return 'ready'; });
  assert.equal(await third, 'ready'); assert.equal(calls, 2);
  assert.equal(await cache.get(async () => { calls++; return 'wrong'; }), 'ready'); assert.equal(calls, 2);
});

test('evicts only the exact store whose subsequent read failed', async () => {
  const cache = new RetryableAsyncCache(); const old = {}; const other = {}; let calls = 0;
  assert.equal(await cache.get(async () => { calls++; return old; }), old);
  await cache.invalidate(other);
  assert.equal(await cache.get(async () => { calls++; return other; }), old);
  await cache.invalidate(old);
  assert.equal(await cache.get(async () => { calls++; return other; }), other);
  await cache.invalidate(old);
  assert.equal(await cache.get(async () => { calls++; return old; }), other);
  assert.equal(calls, 2);
});
