import { test } from 'node:test';
import assert from 'node:assert/strict';
import { ListenerConsentStore, parseListenerConsent } from '../../entry/src/main/ets/subscription/ListenerConsentStore.ts';

const yes = '{"version":1,"approved":true}';
const no = '{"version":1,"approved":false}';

function memory(initial) {
  let raw = initial;
  return { async read() { return raw; }, async write(value) { raw = value; }, value() { return raw; } };
}

test('a missing preference defaults to no approval without writing', async () => {
  const backend = memory(undefined);
  assert.equal(await new ListenerConsentStore(backend).load(), false);
  assert.equal(backend.value(), undefined);
});

test('explicit user choice survives a fresh store and can be withdrawn', async () => {
  const backend = memory(undefined);
  assert.equal(await new ListenerConsentStore(backend).setApproved(true), true);
  assert.equal(backend.value(), yes);
  const restarted = new ListenerConsentStore(backend);
  assert.equal(await restarted.load(), true);
  assert.equal(await restarted.setApproved(false), false);
  assert.equal(backend.value(), no);
  assert.equal(await new ListenerConsentStore(backend).load(), false);
});

test('only exact canonical fixed fields can express approval', () => {
  for (const input of ['', 'true', '{"approved":true,"version":1}',
    '{"version":1,"approved":true,"approved":false}', '{"version":1,"approved":1}',
    '{"version":1,"approved":true,"extra":1}']) assert.throws(() => parseListenerConsent(input));
  assert.equal(parseListenerConsent(yes), true);
  assert.equal(parseListenerConsent(no), false);
});

test('failed or unconfirmed writes poison this store and cannot authorize a request', async () => {
  let raw = no;
  const store = new ListenerConsentStore({ async read() { return raw; }, async write(value) { raw = value; throw new Error('late failure'); } });
  await assert.rejects(store.setApproved(true));
  await assert.rejects(store.load());
  assert.equal(raw, yes); // result was uncertain, never reported as success
  const unconfirmed = new ListenerConsentStore({ async read() { return no; }, async write() {} });
  await assert.rejects(unconfirmed.setApproved(true));
  await assert.rejects(unconfirmed.load());
});

test('a snapshot waits for earlier writes, rather than observing an intermediate state', async () => {
  let release;
  const gate = new Promise(resolve => { release = resolve; });
  let raw;
  const store = new ListenerConsentStore({ async read() { return raw; }, async write(value) { await gate; raw = value; } });
  const update = store.setApproved(true);
  const snapshot = store.load();
  release();
  assert.equal(await update, true);
  assert.equal(await snapshot, true);
});
