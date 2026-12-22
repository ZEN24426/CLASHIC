import { test } from 'node:test';
import assert from 'node:assert/strict';
import { CoreStop, isValidStopEpoch } from '../../entry/src/main/ets/vpn/CoreStop.ts';
import { VpnSession } from './VpnSession.ts';

function deferred() {
  let resolve;
  const promise = new Promise((r) => { resolve = r; });
  return { promise, resolve };
}

test('epoch is canonical uint64 without unsafe numeric conversion', () => {
  for (const value of ['0', '1', '9007199254740993', '18446744073709551615']) assert.equal(isValidStopEpoch(value), true);
  for (const value of ['', '00', '-1', '+1', ' 1', '1e1', '18446744073709551616']) assert.equal(isValidStopEpoch(value), false);
  assert.throws(() => new CoreStop('1', 0, async () => 0), /timeout/);
});

test('nonzero statuses and malformed responses remain unverified', async () => {
  for (const code of [1, 2, 3, 4, 5, 6, 7, -1, NaN, Infinity, 0.5, '0', null]) {
    const core = new CoreStop('5', 100, async () => code);
    await assert.rejects(core.stop(), /not verified/);
    assert.equal(core.state, 'unverified');
  }
});

test('ordinary properties cannot replace the private stop operation or state', async () => {
  const core = new CoreStop('5', 100, async () => 2);
  Reflect.set(core, 'pending', Promise.resolve());
  Reflect.set(core, 'current', 'ready');
  await assert.rejects(core.stop(), /not verified/);
  assert.equal(core.state, 'unverified');
});

test('pending calls coalesce and a late verified result completes both callers', async () => {
  const pending = deferred();
  let calls = 0;
  const core = new CoreStop('9007199254740993', 50, async (epoch, timeout) => {
    calls++;
    assert.equal(epoch, '9007199254740993'); assert.equal(timeout, 50);
    return pending.promise;
  });
  const first = core.stop(), second = core.stop();
  await Promise.resolve(); assert.equal(calls, 1); assert.equal(core.state, 'waiting');
  pending.resolve(0);
  await Promise.all([first, second]);
  assert.equal(core.state, 'ready'); assert.equal(calls, 1);
});

test('pending and native failure retain TUN until verified stop', async () => {
  let count = 0, destroys = 0;
  const core = new CoreStop('4', 50, async () => { count++; if (count === 1) return 2; if (count === 2) throw Error('native'); return 0; });
  const engine = { async prepare() {}, async attach() {}, requestCancel() {}, stop: () => core.stop() };
  const system = { async create() { return 8; }, async destroy() { destroys++; } };
  const session = new VpnSession(system, engine);
  await session.start();
  await assert.rejects(session.stop(), /cleanup.*required/); assert.equal(destroys, 0);
  await assert.rejects(session.start(), /not idle/);
  await assert.rejects(session.stop(), /cleanup.*required/); assert.equal(destroys, 0);
  await session.stop();
  assert.equal(destroys, 1); assert.equal(session.state, 'idle');
});

test('caller timeout and late unverified result retain TUN until verified retry', async () => {
  const pending = deferred();
  let calls = 0, destroys = 0;
  const core = new CoreStop('4', 50, async () => { calls++; return calls === 1 ? pending.promise : 0; });
  const engine = { async prepare() {}, async attach() {}, requestCancel() {}, stop: () => core.stop() };
  const system = { async create() { return 8; }, async destroy() { destroys++; } };
  const session = new VpnSession(system, engine);
  await session.start();
  await assert.rejects(session.stop(5), /still pending/);
  assert.equal(destroys, 0);
  await assert.rejects(session.start(), /not idle/);
  const joined = session.stop(1000);
  pending.resolve(2);
  await assert.rejects(joined, /cleanup.*required/);
  assert.equal(destroys, 0);
  await session.stop();
  assert.equal(destroys, 1);
});
