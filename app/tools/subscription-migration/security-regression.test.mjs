import { test } from 'node:test';
import assert from 'node:assert/strict';
import { checkedUrl as checkWithParser, updateSubscription as updateWithParser } from '../../entry/src/main/ets/subscription/SubscriptionMigration.ts';

// Node's parser is a test fixture, not a verified HarmonyOS adapter.
const parser = { parse(value, base) { return new URL(value, base); } };
const checkedUrl = (value, base) => checkWithParser(value, parser, base);
const updateSubscription = (id, store, transport, validator) =>
  updateWithParser(id, store, transport, validator, parser);

const initial = 'https://one.example/path?token=synthetic-secret';
const body = new TextEncoder().encode('synthetic-content');
const validator = { async validate() { return true; } };

function store(url = initial, approvedRedirects = []) {
  let generation = 0;
  let record = null;
  return {
    async begin() { return { revision: String(++generation), url, approvedRedirects }; },
    async commit(_id, revision, next, data) {
      if (revision !== String(generation)) return false;
      record = { url: next, body: new TextDecoder().decode(data) };
      return true;
    },
    record() { return record; }
  };
}

function fakeResponse(status, location = null, bytes = body) {
  return { status, location, body: bytes };
}

test('rejects deceptive and local literal URLs before transport', () => {
  const values = [
    'http://one.example/', 'https://@one.example/', 'https:////@one.example/',
    'https://user:secret@one.example/', 'https://127.1/', 'https://2130706433/',
    'https://0x7f000001/', 'https://10.0.0.1/', 'https://172.16.0.1/',
    'https://192.168.1.1/', 'https://169.254.169.254/', 'https://224.0.0.1/',
    'https://[::ffff:127.0.0.1]/', 'https://[fc00::1]/', 'https://[fe80::1%25eth0]/',
    'https://printer.local/', 'https://one.example./', 'https://one.example/#secret',
    'https://one.example/\r\nInjected:header'
  ];
  for (const url of values) assert.throws(() => checkedUrl(url), undefined, url);
  assert.throws(() => checkedUrl('//@@one.example/', initial));
  assert.equal(checkedUrl('https://bücher.example/').hostname, 'xn--bcher-kva.example');
});

test('does not automatically forward query token on a same-origin relative redirect', async () => {
  const seen = [];
  const db = store();
  const transport = { async get(url) {
    seen.push(url);
    return seen.length === 1 ? fakeResponse(301, '/new') : fakeResponse(200);
  } };
  assert.equal(await updateSubscription('synthetic', db, transport, validator), 'updated');
  assert.deepEqual(seen, [initial, 'https://one.example/new']);
  assert.equal(db.record().url, 'https://one.example/new');
});

test('unapproved cross-origin redirect is refused before the second request', async () => {
  const calls = [];
  const transport = { async get(url) { calls.push(url); return fakeResponse(302, 'https://two.example/'); } };
  await assert.rejects(updateSubscription('synthetic', store(), transport, validator), { message: 'approval-required' });
  assert.deepEqual(calls, [initial]);
});

test('cross-origin or query-bearing redirects require exact target approval', async () => {
  for (const target of ['https://two.example/path?token=synthetic-target', 'https://one.example/new?token=synthetic-target']) {
    let calls = 0;
    const adapter = { async get() { calls++; return calls === 1 ? fakeResponse(301, target) : fakeResponse(200); } };
    await assert.rejects(updateSubscription('synthetic', store(initial, [target + '-different']), adapter, validator), { message: 'approval-required' });
    assert.equal(calls, 1);
    calls = 0;
    assert.equal(await updateSubscription('synthetic', store(initial, [target]), adapter, validator), 'updated');
    assert.equal(calls, 2);
  }
});

test('temporary redirect anywhere in chain does not persist redirect URL', async () => {
  const db = store();
  let count = 0;
  const transport = { async get() {
    count++;
    return count === 1 ? fakeResponse(301, '/a') : count === 2 ? fakeResponse(307, '/b') : fakeResponse(200);
  } };
  assert.equal(await updateSubscription('synthetic', db, transport, validator), 'updated');
  assert.equal(db.record().url, initial);
});

test('redirect loops, missing Location and too many hops do not commit', async () => {
  const scenarios = [
    () => fakeResponse(301, '/same'),
    () => fakeResponse(302, null),
    n => fakeResponse(308, `/hop-${n}`)
  ];
  for (const response of scenarios) {
    const db = store();
    let count = 0;
    const transport = { async get() { count++; return response(count); } };
    await assert.rejects(updateSubscription('synthetic', db, transport, validator));
    assert.equal(db.record(), null);
    assert.ok(count <= 6);
  }
});

test('old response cannot overwrite a newer generation in a conforming CAS store', async () => {
  const db = store();
  let release;
  let entered;
  const arrived = new Promise(resolve => { entered = resolve; });
  const waiting = new Promise(resolve => { release = resolve; });
  const slow = { async get() { entered(); await waiting; return fakeResponse(200, null, new TextEncoder().encode('old')); } };
  const fast = { async get() { return fakeResponse(200, null, new TextEncoder().encode('new')); } };
  const old = updateSubscription('synthetic', db, slow, validator);
  await arrived;
  assert.equal(await updateSubscription('synthetic', db, fast, validator), 'updated');
  release();
  assert.equal(await old, 'superseded');
  assert.equal(db.record().body, 'new');
});

test('adapter errors never expose a synthetic URL token to caller', async () => {
  const secret = 'synthetic-secret';
  const error = new Error(`failed ${initial}`);
  for (const [db, transport] of [
    [{ async begin() { throw error; } }, { async get() { throw error; } }],
    [store(), { async get() { throw error; } }],
    [{ async begin() { return { revision: '1', url: initial, approvedRedirects: [] }; }, async commit() { throw error; } },
      { async get() { return fakeResponse(200); } }]
  ]) {
    await assert.rejects(updateSubscription('synthetic', db, transport, validator), err => {
      assert.equal(String(err).includes(secret), false);
      assert.equal(String(err.stack).includes(secret), false);
      return true;
    });
  }
});
