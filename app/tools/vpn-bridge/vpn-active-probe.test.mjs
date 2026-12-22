import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import test from 'node:test';
import assert from 'node:assert/strict';
import { validVpnRequestId } from '../../entry/src/main/ets/vpn/VpnControlProtocol.ts';

const name = 'test.clashic';
const id = '1234567890abcdef1234567890abcdef';
const nonce = 'ffffffffffffffffffffffffffffffff';
const queryEvent = name + '.VPN_ACTIVE_QUERY_V1';
const replyEvent = name + '.VPN_ACTIVE_REPLY_V1';
const source = readFileSync(new URL('../../entry/src/main/ets/vpn/VpnControlJournal.ets', import.meta.url), 'utf8')
  .replace(/^import [\s\S]*?;\r?$/gm, '')
  .replaceAll('export ', '');
const load = new Function('commonEventManager', 'preferences', 'validVpnRequestId', 'setTimeout', 'clearTimeout',
  stripTypeScriptTypes(source) + '\nreturn { probeVpnActiveSession, subscribeVpnCommands };');

function fixture() {
  const context = { getApplicationContext: () => ({ applicationInfo: { name } }) };
  const subscribers = new Set();
  const timers = new Set();
  const published = [];
  const dispatch = (sender, event, { bundleName, data }) => {
    assert.equal(bundleName, name);
    for (const subscriber of [...subscribers]) {
      if (subscriber.events.includes(event) && subscriber.publisherBundleName === sender) subscriber.receive({ event, data });
    }
  };
  const kit = {
    async createSubscriber(subscribeInfo) {
      assert.equal(subscribeInfo.publisherBundleName, name);
      return { ...subscribeInfo };
    },
    async subscribeToEvent(subscriber, receive) { subscriber.receive = receive; subscribers.add(subscriber); },
    unsubscribe(subscriber) { subscribers.delete(subscriber); },
    publish(event, payload, done) {
      published.push({ event, data: payload.data });
      done();
      dispatch(name, event, payload);
    }
  };
  const preferences = new Proxy({}, { get() { assert.fail('liveness probe must not touch preferences'); } });
  const journal = load(kit, preferences, validVpnRequestId, (callback, delay) => {
    assert.equal(delay, 2000);
    timers.add(callback);
    return callback;
  }, callback => timers.delete(callback));
  return { context, journal, dispatch, kit, published, subscribers, expire() { for (const callback of [...timers]) callback(); } };
}

test('same-bundle observation proves the active ID without acting as a stop or writing a journal', async () => {
  const f = fixture();
  const detach = await f.journal.subscribeVpnCommands(f.context, () => assert.fail('unexpected stop'), () => id);
  assert.equal(await f.journal.probeVpnActiveSession(f.context, id, nonce), true);
  assert.deepEqual(f.published, [
    { event: queryEvent, data: id + '.' + nonce },
    { event: replyEvent, data: id + '.' + nonce },
  ]);
  assert.equal(f.subscribers.size, 1);
  detach();
  assert.equal(f.subscribers.size, 0);
});

test('foreign, wrong-ID and stale-nonce replies cannot complete a live observation', async () => {
  const f = fixture();
  const detach = await f.journal.subscribeVpnCommands(f.context, () => assert.fail('unexpected stop'), () => nonce);
  let settled = false;
  const result = f.journal.probeVpnActiveSession(f.context, id, nonce).then(matched => { settled = true; return matched; });
  await new Promise(resolve => setImmediate(resolve));
  const send = (sender, data) => f.dispatch(sender, replyEvent, { bundleName: name, data });
  send('foreign.bundle', id + '.' + nonce);
  send(name, nonce + '.' + nonce);
  send(name, id + '.' + id);
  assert.equal(f.published.length, 1);
  assert.equal(settled, false);
  f.expire();
  assert.equal(await result, false);
  assert.equal(f.subscribers.size, 1);
  detach();
});

test('deadline covers a pending platform subscription and prevents sending a late query', async () => {
  const f = fixture();
  const actualSubscribe = f.kit.subscribeToEvent;
  const deferred = Promise.withResolvers();
  f.kit.subscribeToEvent = async (subscriber, receive) => { await deferred.promise; await actualSubscribe(subscriber, receive); };
  const result = f.journal.probeVpnActiveSession(f.context, id, nonce);
  await new Promise(resolve => setImmediate(resolve));
  f.expire();
  assert.equal(await result, false);
  deferred.resolve();
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(f.published, []);
  assert.equal(f.subscribers.size, 0);
});
