import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, readFile, rename, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { checkedUrl as checkUrl, updateSubscription as update } from '../../entry/src/main/ets/subscription/SubscriptionMigration.ts';

const parser = { parse(value, base) { return new URL(value, base); } };
const checkedUrl = (value, base) => checkUrl(value, parser, base);
const updateSubscription = (id, store, net, validator) => update(id, store, net, validator, parser);

const payload = new TextEncoder().encode('synthetic subscription');
const valid = { async validate(body) { return new TextDecoder().decode(body) === 'synthetic subscription'; } };
const locks = new Map();

// Fixture only: serialized inside this Node process. Not an OS lock, not a
// production store, and not a claim of power-loss durability.
class FileStore {
  constructor(path) { this.path = path; }
  async locked(fn) {
    const previous = locks.get(this.path) ?? Promise.resolve();
    let release;
    const next = new Promise(resolve => { release = resolve; });
    locks.set(this.path, next);
    await previous;
    try { return await fn(); } finally { release(); if (locks.get(this.path) === next) locks.delete(this.path); }
  }
  async read() { return JSON.parse(await readFile(this.path, 'utf8')); }
  async write(data) {
    const temp = `${this.path}.tmp`;
    await writeFile(temp, JSON.stringify(data));
    await rename(temp, this.path);
  }
  async begin() {
    return this.locked(async () => {
      const profile = await this.read();
      profile.generation++;
      await this.write(profile);
      return { revision: String(profile.generation), url: profile.url, approvedRedirects: profile.approvedRedirects };
    });
  }
  async commit(_id, revision, url, body) {
    return this.locked(async () => {
      const profile = await this.read();
      if (String(profile.generation) !== revision) return false;
      profile.url = url;
      profile.body = [...body];
      await this.write(profile);
      return true;
    });
  }
}

async function fixture(url = 'https://source.example.com/start?token=synthetic') {
  const dir = await mkdtemp(join(tmpdir(), 'clashic-sub-test-'));
  const store = new FileStore(join(dir, 'profile.json'));
  await store.write({ generation: 0, url, body: [1], approvedRedirects: [] });
  return store;
}
function response(status, location = null, body = payload) { return { status, location, body }; }
function transport(...responses) {
  const requests = [];
  return { requests, async get(url, limit) { requests.push({ url, limit }); return responses.shift(); } };
}
function deferred() { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; }

test('permanent redirects persist only after valid successful final content, including reopen', async () => {
  const store = await fixture();
  const net = transport(response(301, '/new'), response(308, '/final'), response(200));
  assert.equal(await updateSubscription('id', store, net, valid), 'updated');
  const reopened = new FileStore(store.path);
  const data = await reopened.read();
  assert.equal(data.url, 'https://source.example.com/final');
  assert.deepEqual(data.body, [...payload]);
  assert.equal(net.requests.length, 3);
  assert.equal(net.requests[1].url, 'https://source.example.com/new');
});

test('302, 303, 307 and mixed temporary chains keep the original address', async () => {
  for (const code of [302, 303, 307]) {
    const store = await fixture();
    const original = (await store.read()).url;
    const net = transport(response(301, '/first'), response(code, '/temp'), response(308, '/final'), response(200));
    await updateSubscription('id', store, net, valid);
    assert.equal((await store.read()).url, original);
  }
});

test('cross-origin redirect requires exact approved origin; no source query forwarded', async () => {
  const store = await fixture();
  const net = transport(response(308, 'https://destination.example.net/new'));
  await assert.rejects(updateSubscription('id', store, net, valid), /approval-required/);
  assert.equal(net.requests.length, 1);
  assert.equal((await store.read()).url, 'https://source.example.com/start?token=synthetic');
  const data = await store.read();
  data.approvedRedirects = ['https://destination.example.net/new'];
  await store.write(data);
  const approved = transport(response(308, 'https://destination.example.net/new'), response(200));
  await updateSubscription('id', store, approved, valid);
  assert.equal(approved.requests[1].url, 'https://destination.example.net/new');
  assert.equal((await store.read()).url, 'https://destination.example.net/new');
});

test('failures leave original url and body intact', async () => {
  const scenarios = [
    transport(response(308, '/new'), response(500)),
    transport(response(200, null, new Uint8Array([1, 2]))),
    transport(response(302, 'http://destination.example.net/')),
    transport(response(301, '/start?token=synthetic')),
    { async get() { throw Error('https://source.example.com/?secret=synthetic'); } }
  ];
  for (const net of scenarios) {
    const store = await fixture();
    await assert.rejects(updateSubscription('id', store, net, valid));
    const data = await store.read();
    assert.equal(data.url, 'https://source.example.com/start?token=synthetic');
    assert.deepEqual(data.body, [1]);
  }
});

test('newer request commits, stale request cannot overwrite it', async () => {
  const firstStore = await fixture();
  const secondStore = new FileStore(firstStore.path);
  const pending = deferred();
  const started = deferred();
  const firstNet = { async get() { started.resolve(); return pending.promise; } };
  const first = updateSubscription('id', firstStore, firstNet, valid);
  await started.promise;
  const second = await updateSubscription('id', secondStore,
    transport(response(308, '/newer'), response(200)), valid);
  pending.resolve(response(200));
  assert.equal(second, 'updated');
  assert.equal(await first, 'superseded');
  assert.equal((await new FileStore(firstStore.path).read()).url, 'https://source.example.com/newer');
});

test('URLs are fail-closed for credentials, local names, literals and downgrade', () => {
  for (const value of ['http://example.com/', 'https://@example.com/', 'https://user@example.com/',
    'https://127.1/', 'https://2130706433/', 'https://[::ffff:127.0.0.1]/',
    'https://localhost/', 'https://a.internal/', 'https://example.com/#fragment',
    'https:\\example.com/']) {
    assert.throws(() => checkedUrl(value), /invalid-url/, value);
  }
  assert.throws(() => checkedUrl('//user@other.example.net/', 'https://example.com/'), /invalid-url/);
});

test('store and transport error messages do not expose URLs', async () => {
  await assert.rejects(updateSubscription('id', { async begin() { throw Error('synthetic-secret'); } }, {}, valid),
    err => err.message === 'store-failed');
  const store = await fixture();
  const net = { async get() { throw Error('synthetic-secret'); } };
  await assert.rejects(updateSubscription('id', store, net, valid), err => err.message === 'transport-failed');
});
