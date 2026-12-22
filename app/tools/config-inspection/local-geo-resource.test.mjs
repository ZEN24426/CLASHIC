import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { LocalGeoResource } from '../../entry/src/main/ets/runtime/LocalGeoResource.ts';
import { RestrictedStartWorkflow } from '../../entry/src/main/ets/runtime/RestrictedStartWorkflow.ts';

const enc = s => new TextEncoder().encode(s);
const digest = data => new Uint8Array(createHash('sha256').update(data).digest());
const nativePlan = needsGeo => {
  const name = enc('synthetic'), url = enc('https://resource.invalid/rules');
  return new Uint8Array([72, 82, 80, 1, needsGeo ? 1 : 0, 1, 1, 0, name.length, 0, url.length, ...name, ...url]);
};
const hasher = { async sha256(data) { return digest(data); } };
const tick = () => new Promise(resolve => setImmediate(resolve));

test('local plan uses only the independently supplied pin and owns its copies', () => {
  const pinned = digest(enc('geo-fixture')), value = new LocalGeoResource(11, pinned);
  pinned.fill(0);
  const raw = nativePlan(true), plan = value.plan(raw);
  assert.ok(raw.every(x => x === 0));
  assert.equal(new TextDecoder().decode(plan.geo.location), 'clashic-local-geo-v1');
  assert.deepEqual(plan.geo.digest, digest(enc('geo-fixture')));
  plan.geo.digest.fill(0); plan.geo.location.fill(0);
  assert.deepEqual(value.plan(nativePlan(true)).geo.digest, digest(enc('geo-fixture')));
  assert.equal(value.plan(nativePlan(false)).geo, undefined);
});

test('verified local asset reaches the real workflow and all transferred buffers are wiped', async () => {
  const geo = enc('geo-fixture'), pin = digest(geo), value = new LocalGeoResource(geo.length, pin);
  const track = [];
  const source = Buffer.from(geo); track.push(source);
  let submitted = false;
  const flow = new RestrictedStartWorkflow({
    async fetchResource() { const b = enc('payload: [fixture.test]'); track.push(b); return b; },
    async fetchGeo(request) { const b = await value.read(request, { async read() { return source; } }, hasher, () => false); track.push(b); return b; },
    async cancel() {}
  }, {
    async epoch() { return '17'; }, async cancel() {},
    async submit(_epoch, _doc, _resources, actual, expected) {
      submitted = true; assert.deepEqual(actual, geo); assert.deepEqual(expected, pin); return true;
    }
  });
  const result = await flow.start({ async load() { const b = enc('fixture'); track.push(b); return b; } },
    { async plan() { return value.plan(nativePlan(true)); } }, { arm() { return () => {}; } });
  assert.equal(result, 'submitted'); assert.equal(submitted, true);
  for (const b of track) assert.ok(b.every(x => x === 0));
});

test('GEO reuses an owned full span and isolates offset buffers before native delivery', async () => {
  const geo = enc('geo-fixture'), value = new LocalGeoResource(geo.length, digest(geo));
  const owned = geo.slice();
  const exact = await value.read(value.plan(nativePlan(true)).geo, { async read() { return owned; } }, hasher, () => false);
  assert.equal(exact, owned);
  assert.deepEqual(exact, geo);
  exact.fill(0);
  assert.ok(owned.every(byte => byte === 0));

  const padded = new Uint8Array(geo.length + 2).fill(9);
  const view = padded.subarray(1, -1);
  view.set(geo);
  const copied = await value.read(value.plan(nativePlan(true)).geo, { async read() { return view; } }, hasher, () => false);
  assert.notEqual(copied.buffer, padded.buffer);
  assert.equal(copied.byteOffset, 0);
  assert.equal(copied.byteLength, copied.buffer.byteLength);
  assert.deepEqual(copied, geo);
  assert.ok(view.every(byte => byte === 0));
  assert.equal(padded[0], 9);
  assert.equal(padded.at(-1), 9);
  copied.fill(0);
});

test('wrong size, digest, pin, or cancelled read never returns data', async () => {
  const geo = enc('geo-fixture'), value = new LocalGeoResource(geo.length, digest(geo));
  for (const failure of ['size', 'digest', 'pin', 'cancel']) {
    const request = value.plan(nativePlan(true)).geo;
    if (failure === 'pin') request.digest[0] ^= 1;
    let read = false; const source = failure === 'size' ? new Uint8Array([1]) : geo.slice();
    const reader = { async read() { read = true; return source; } };
    const badHash = { async sha256() { return new Uint8Array(32); } };
    await assert.rejects(value.read(request, reader, failure === 'digest' ? badHash : hasher, () => failure === 'cancel'));
    if (read) assert.ok(source.every(x => x === 0));
    if (failure === 'pin' || failure === 'cancel') assert.equal(read, false);
  }
});

test('cancellation and request mutation during asynchronous verification discard the asset', async () => {
  for (const reason of ['cancel', 'mutation']) {
    const geo = enc('geo-fixture'), value = new LocalGeoResource(geo.length, digest(geo));
    const request = value.plan(nativePlan(true)).geo; let finish; let entered = false; let cancelled = false; let borrowed;
    const hashing = { async sha256(data) { borrowed = data; entered = true; await new Promise(resolve => { finish = resolve; }); return digest(data); } };
    const action = value.read(request, { async read() { return geo.slice(); } }, hashing, () => cancelled);
    while (!entered) await tick();
    if (reason === 'cancel') cancelled = true; else request.location[0] ^= 1;
    finish(); await assert.rejects(action); assert.ok(borrowed.every(x => x === 0));
  }
});
