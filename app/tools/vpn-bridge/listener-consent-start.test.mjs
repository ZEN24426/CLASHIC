import { test } from 'node:test';
import assert from 'node:assert/strict';
import { ListenerConsentStore } from '../../entry/src/main/ets/subscription/ListenerConsentStore.ts';
import { startWithListenerChoice } from '../../entry/src/main/ets/vpn/ListenerConsentStart.ts';

test('captures stored approval into the same start call', async () => {
  let raw;
  const store = new ListenerConsentStore({ async read() { return raw; }, async write(value) { raw = value; } });
  await store.setApproved(true);
  let call;
  const result = await startWithListenerChoice(store, { async start(...args) { call = args; return 'starting'; } }, 7, 1200);
  assert.equal(result, 'starting');
  assert.deepEqual(call, [7, 1200, true]);
});

test('missing choice is false and a failed read does not dispatch', async () => {
  const calls = [];
  const target = { async start(...args) { calls.push(args); return 'starting'; } };
  const fresh = new ListenerConsentStore({ async read() { return undefined; }, async write() {} });
  await startWithListenerChoice(fresh, target, 2, 1200);
  assert.deepEqual(calls, [[2, 1200, false]]);
  const broken = new ListenerConsentStore({ async read() { throw new Error('unavailable'); }, async write() {} });
  await assert.rejects(startWithListenerChoice(broken, target, 2, 1200));
  assert.equal(calls.length, 1);
});

test('withdrawal queued before start is persisted before snapshot and dispatch', async () => {
  let raw = '{"version":1,"approved":true}';
  let release;
  const gate = new Promise(resolve => { release = resolve; });
  const store = new ListenerConsentStore({ async read() { return raw; }, async write(value) { await gate; raw = value; } });
  await store.load();
  const withdrawal = store.setApproved(false);
  let choice;
  const start = startWithListenerChoice(store, { async start(_g, _t, value) { choice = value; } }, 1, 1000);
  release();
  await withdrawal;
  await start;
  assert.equal(choice, false);
});

test('start locks choice before asynchronous snapshot and rejects withdrawal until reconciliation exists', async () => {
  const raw = '{"version":1,"approved":true}';
  let release;
  const gate = new Promise(resolve => { release = resolve; });
  let writes = 0;
  let dispatched;
  const store = new ListenerConsentStore({ async read() { await gate; return raw; }, async write() { writes++; } });
  const start = startWithListenerChoice(store, { async start(_g, _t, value) { dispatched = value; } }, 1, 1000);
  assert.equal(store.lockedForStart, true);
  await assert.rejects(store.setApproved(false), /locked/);
  assert.equal(writes, 0);
  release();
  await start;
  assert.equal(dispatched, true);
  await assert.rejects(store.setApproved(false), /locked/);
});

test('an uncertain failed dispatch stays locked and no second start is sent', async () => {
  const store = new ListenerConsentStore({ async read() { return undefined; }, async write() {} });
  let calls = 0;
  const target = { async start() { calls++; throw new Error('uncertain'); } };
  await assert.rejects(startWithListenerChoice(store, target, 1, 1000));
  await assert.rejects(store.setApproved(false), /locked/);
  await assert.rejects(startWithListenerChoice(store, target, 1, 1000), /locked/);
  assert.equal(calls, 1);
});
