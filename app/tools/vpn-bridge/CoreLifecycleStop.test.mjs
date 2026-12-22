import { test } from 'node:test';
import assert from 'node:assert/strict';
import { CoreLifecycleStop } from '../../entry/src/main/ets/vpn/CoreLifecycleStop.ts';
import { VpnSession } from './VpnSession.ts';

function deferred() {
  let resolve, reject;
  const promise = new Promise((a, b) => { resolve = a; reject = b; });
  return { promise, resolve, reject };
}

test('cancel requests coalesce and checked stop waits for the returned exact epoch', async () => {
  const pending = deferred(), events = [];
  const core = new CoreLifecycleStop(async () => { events.push('cancel'); return pending.promise; },
    async (epoch, timeout) => { events.push(`stop:${epoch}:${timeout}`); return 2; }, 10);
  core.requestCancel(); core.requestCancel();
  const first = core.stop(), second = core.stop();
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(events, ['cancel']);
  pending.resolve('9007199254740993');
  await assert.rejects(first, /not verified/);
  await assert.rejects(second, /not verified/);
  assert.deepEqual(events, ['cancel', 'stop:9007199254740993:10']);
  await assert.rejects(core.stop(), /not verified/);
  assert.equal(events.filter(event => event === 'cancel').length, 1);
  assert.equal(events.filter(event => event.startsWith('stop:')).length, 2);
});

test('failed or invalid cancellation never calls checked stop; a retry must cancel first', async () => {
  const events = [];
  let attempt = 0;
  const core = new CoreLifecycleStop(async () => {
    events.push('cancel'); attempt++;
    if (attempt === 1) throw Error('native failure');
    if (attempt === 2) return '18446744073709551616';
    return '7';
  }, async epoch => { events.push(`stop:${epoch}`); return 0; }, 30);
  await assert.rejects(core.stop(), /cancellation unverified/);
  await assert.rejects(core.stop(), /invalid core lifecycle epoch/);
  assert.deepEqual(events, ['cancel', 'cancel']);
  await core.stop();
  assert.deepEqual(events, ['cancel', 'cancel', 'cancel', 'stop:7']);
});

test('late cancel and unverified stop retain TUN until checked stop succeeds', async () => {
  const pending = deferred();
  const events = [];
  let calls = 0;
  const core = new CoreLifecycleStop(async () => { events.push('cancel'); return pending.promise; },
    async epoch => { events.push(`stop:${epoch}`); return ++calls === 1 ? 2 : 0; }, 20);
  const engine = { async prepare() {}, async attach() {}, requestCancel: () => core.requestCancel(), stop: () => core.stop() };
  const system = { async create() { return 8; }, async destroy() { events.push('destroy'); } };
  const session = new VpnSession(system, engine);
  await session.start();
  await assert.rejects(session.stop(5), /still pending/);
  assert.deepEqual(events, ['cancel']);
  await assert.rejects(session.start(), /not idle/);
  const joined = session.stop(1000);
  pending.resolve('42');
  await assert.rejects(joined, /cleanup.*required/);
  assert.deepEqual(events, ['cancel', 'stop:42']);
  await session.stop();
  assert.deepEqual(events, ['cancel', 'stop:42', 'stop:42', 'destroy']);
});

test('caller cannot replace cancellation or stop tasks to spoof success', async () => {
  let stops = 0, destroys = 0;
  const core = new CoreLifecycleStop(async () => '9', async () => { stops++; return 2; }, 20);
  for (const [name, value] of [['stopTask', Promise.resolve()], ['cancelTask', Promise.resolve('9')],
    ['epoch', '9'], ['checked', { stop: async () => {} }]]) {
    Reflect.set(core, name, value);
  }
  assert.equal(core.beginCancel, undefined);
  const engine = { async prepare() {}, async attach() {}, requestCancel: () => core.requestCancel(), stop: () => core.stop() };
  const session = new VpnSession({ async create() { return 8; }, async destroy() { destroys++; } }, engine);
  await session.start();
  await assert.rejects(session.stop(), /cleanup.*required/);
  assert.equal(stops, 1);
  assert.equal(destroys, 0);
});
