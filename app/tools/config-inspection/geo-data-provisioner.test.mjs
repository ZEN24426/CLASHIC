import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { GeoDataProvisioner } from '../../entry/src/main/ets/runtime/GeoDataProvisioner.ts';

const enc = s => new TextEncoder().encode(s);
const digest = data => new Uint8Array(createHash('sha256').update(data).digest());
const fixture = enc('pinned-geo-fixture');
const pin = digest(fixture);
const urls = ['https://primary.invalid/geoip.dat', 'https://fallback.invalid/geoip.dat'];
const hasher = { async sha256(data) { return digest(data); } };

test('connect overlaps only the local pin check and repairs only after a current passing preflight', async () => {
  const src = readFileSync(new URL('../../entry/src/main/ets/pages/Index.ets', import.meta.url), 'utf8');
  const method = src.slice(src.indexOf('  private async requestVpnStart('), src.indexOf('  private async requestVpnStop('));
  const buildPage = new Function('getPinnedGeoProvisioner', 'HarmonyBundledGeoSource', 'VPN_HEALTH_TIMEOUT_MS',
    stripTypeScriptTypes('class Page {' + method + '}') + '; return Page;');
  for (const scenario of ['valid', 'repair', 'repair-failed', 'rejected', 'closed']) {
    const events = [];
    let finishPin, finishPreflight;
    const geo = {
      verifyInstalled() { events.push('read'); return new Promise(resolve => { finishPin = resolve; }); },
      async ensure() { events.push('repair'); return scenario === 'repair-failed' ? 'unavailable' : 'ready'; }
    };
    const Page = buildPage(() => geo, class {}, 45000);
    const page = Object.assign(new Page(), {
      pageActive: true, pageGeneration: 1, listenerConsent: true,
      vpnCanStart: () => true, vpnProfileReady: () => true, updateVpnPanel() {},
      vpnSelfRepair: { noteUserConnect() {}, noteRepairProgress() {} },
      cancelPendingSelfRepair() {},
      getUIContext: () => ({ getHostContext: () => ({ getApplicationContext: () => ({ filesDir: '/private' }) }) }),
      checkSavedStartPreflight() { events.push('preflight'); return new Promise(resolve => { finishPreflight = resolve; }); },
      vpnPanel: { async start() { events.push('dispatch'); } }
    });
    const work = page.requestVpnStart();
    assert.deepEqual(events, ['read', 'preflight']);
    finishPreflight({ passed: scenario !== 'rejected', message: 'rejected' });
    await Promise.resolve();
    if (scenario === 'closed') page.pageActive = false;
    finishPin(scenario === 'valid');
    await work;
    const extra = { valid: ['dispatch'], repair: ['repair', 'dispatch'], 'repair-failed': ['repair'], rejected: [], closed: [] };
    assert.deepEqual(events, ['read', 'preflight', ...extra[scenario]], scenario);
  }
});

function slot(existing) {
  const state = { installed: undefined, reads: 0, installs: 0 };
  return {
    state,
    async read(size) {
      state.reads++;
      if (existing === undefined) throw new Error('missing');
      assert.equal(size, fixture.length);
      return existing.slice();
    },
    async install(data) { state.installs++; state.installed = new Uint8Array(data); }
  };
}

function sources(byUrl) {
  return {
    calls: [],
    async download(url, size) {
      this.calls.push([url, size]);
      const value = byUrl[url];
      if (value instanceof Error) throw value;
      if (typeof value === 'function') return value();
      return value.slice();
    }
  };
}

test('a valid existing slot is verified and no download happens', async () => {
  const s = slot(fixture), src = sources({});
  const value = new GeoDataProvisioner(fixture.length, pin, urls, src, s, hasher);
  assert.equal(await value.ensure(), 'ready');
  assert.equal(s.state.reads, 1);
  assert.equal(src.calls.length, 0);
});

test('a corrupt existing slot falls through to the first fixed URL', async () => {
  const s = slot(enc('corrupt-data')), src = sources({ [urls[0]]: fixture });
  const value = new GeoDataProvisioner(fixture.length, pin, urls, src, s, hasher);
  assert.equal(await value.ensure(), 'ready');
  assert.equal(src.calls.length, 1);
  assert.equal(s.state.installs, 1);
  assert.deepEqual(s.state.installed, fixture);
});

test('wrong size, wrong digest or transport failure falls back and fails closed', async () => {
  const wrong = enc('pinned-geo-fixturX'); // same length, different bytes
  const cases = {
    size: { [urls[0]]: fixture.subarray(0, 4), [urls[1]]: fixture.subarray(0, 4) },
    digest: { [urls[0]]: wrong, [urls[1]]: wrong },
    throw: { [urls[0]]: new Error('offline'), [urls[1]]: new Error('offline') }
  };
  for (const failure of Object.keys(cases)) {
    const s = slot(undefined), src = sources(cases[failure]);
    const value = new GeoDataProvisioner(fixture.length, pin, urls, src, s, hasher);
    assert.equal(await value.ensure(), 'unavailable', failure);
    assert.equal(s.state.installs, 0, failure);
    assert.equal(src.calls.length, 2, failure);
  }
});

test('the second URL succeeds only after the first fails verification', async () => {
  const wrong = enc('pinned-geo-fixturX');
  const s = slot(undefined), src = sources({ [urls[0]]: wrong, [urls[1]]: fixture });
  const value = new GeoDataProvisioner(fixture.length, pin, urls, src, s, hasher);
  assert.equal(await value.ensure(), 'ready');
  assert.equal(src.calls.length, 2);
  assert.deepEqual(s.state.installed, fixture);
});

test('concurrent callers share one run and the next call re-verifies', async () => {
  let finish; const started = [];
  const s = slot(undefined);
  const src = { calls: [], async download(url) {
    started.push(url);
    if (started.length === 1) await new Promise(r => { finish = r; });
    return fixture.slice();
  } };
  const value = new GeoDataProvisioner(fixture.length, pin, urls, src, s, hasher);
  const first = value.ensure(), second = value.ensure();
  while (started.length === 0) await new Promise(r => setImmediate(r));
  finish();
  assert.equal(await first, 'ready');
  assert.equal(await second, 'ready');
  assert.equal(started.length, 1);
  assert.equal(await value.ensure(), 'ready');
  assert.equal(s.state.reads, 2);
});

test('constructor rejects malformed pins and non-https URLs', () => {
  const s = slot(undefined), src = sources({});
  assert.throws(() => new GeoDataProvisioner(0, pin, urls, src, s, hasher));
  assert.throws(() => new GeoDataProvisioner(fixture.length, new Uint8Array(31), urls, src, s, hasher));
  assert.throws(() => new GeoDataProvisioner(fixture.length, pin, ['http://plain.invalid/x'], src, s, hasher));
  assert.throws(() => new GeoDataProvisioner(fixture.length, pin, [], src, s, hasher));
});
