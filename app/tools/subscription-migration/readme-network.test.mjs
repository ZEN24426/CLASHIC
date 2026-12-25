import assert from 'node:assert/strict';
import { registerHooks } from 'node:module';
import { test } from 'node:test';
import { MAX_SAVED_PROFILE_BYTES } from '../../entry/src/main/ets/vault/VaultTransaction.ts';

const requests = [];
const fixtures = [];
let destroyed = 0;

const network = {
  RequestMethod: { GET: 'GET', HEAD: 'HEAD', POST: 'POST' },
  HttpDataType: { ARRAY_BUFFER: 'bytes', STRING: 'text' },
  createHttp() {
    return {
      async request(url, options) {
        requests.push({ url, options });
        const fixture = fixtures.shift();
        assert.ok(fixture, 'every network request needs a fixture');
        if (fixture instanceof Error) throw fixture;
        return fixture;
      },
      destroy() { destroyed++; }
    };
  }
};
const kitKey = Symbol.for('clashic-readme-network-test-kit');
globalThis[kitKey] = network;
const kits = new Map([
  ['@kit.ArkTS', 'export const url = { URL: { parseURL: (value, base) => new URL(value, base) } }; export const util = {};'],
  ['@kit.AbilityKit', 'export const common = {};'],
  ['@kit.BasicServicesKit', 'export class BusinessError extends Error {}'],
  ['@kit.ScanKit', 'export const scanBarcode = {}; export const scanCore = {};'],
  ['@kit.NetworkKit', 'export const http = globalThis[Symbol.for("clashic-readme-network-test-kit")];']
]);
const hook = registerHooks({
  resolve(specifier, context, nextResolve) {
    if (kits.has(specifier)) {
      return { shortCircuit: true, url: 'data:text/javascript,' + encodeURIComponent(kits.get(specifier)) };
    }
    return nextResolve(specifier, context);
  }
});
const { readmeNetwork, fetchReadmeConfig } =
  await import('../../entry/src/main/ets/subscription/ReadmeSubscriptionNetwork.ts');
const { fetchConfigFromUrl, HTTP_REDIRECT_BLOCKED } =
  await import('../../entry/src/main/ets/subscription/RemoteConfigImport.ts');
hook.deregister();

function redirected() {
  return Object.assign(new Error('fixture'), { code: HTTP_REDIRECT_BLOCKED });
}

test('read and probe constrain outbound requests without forcing maxRedirects=0', async () => {
  const start = requests.length;
  const closed = destroyed;
  fixtures.length = 0;
  fixtures.push({ responseCode: 200, result: 'release page' }, redirected());
  assert.equal(await readmeNetwork.read('https://docs.example/release'), 'release page');
  assert.equal(await readmeNetwork.probe('https://panel.example'), true);
  assert.deepEqual(requests.slice(start).map(entry => entry.options.method), ['GET', 'HEAD']);
  assert.ok(requests.slice(start).every(entry => entry.options.maxRedirects === undefined &&
    entry.options.usingCache === false));
  assert.equal(destroyed, closed + 2);
});

test('panel requests carry only explicit data and preserve individual Set-Cookie values', async () => {
  const start = requests.length;
  fixtures.length = 0;
  fixtures.push({
    responseCode: 200,
    result: '{}',
    header: { 'Set-Cookie': 'sid=synthetic; Expires=Thu, 01 Jan 2037 00:00:00 GMT, flags=fixture; Secure' }
  }, redirected());
  const sent = await readmeNetwork.send('https://panel.example/auth/login', 'POST',
    { 'Content-Type': 'application/json' }, '{"password":"fixture"}');
  assert.equal(sent.cookies.length, 2);
  assert.match(sent.cookies[0], /Expires=Thu, 01 Jan/);
  assert.match(sent.cookies[1], /flags=fixture/);
  assert.equal(requests[start].options.body, '{"password":"fixture"}');
  assert.equal(requests[start].options.maxRedirects, undefined);
  assert.equal((await readmeNetwork.send('https://panel.example/user', 'GET', { Cookie: 'sid=synthetic' }, '')).status,
    302);
  assert.equal(requests.length, start + 2);
  assert.equal(requests[start + 1].options.body, undefined);
});

test('README download shares the bounded 16 MiB importer without blocking redirects', async () => {
  const start = requests.length;
  fixtures.length = 0;
  const fixture = { responseCode: 200, result: new TextEncoder().encode('proxies: []').buffer };
  assert.equal((await fetchReadmeConfig('https://local')).status, 'invalid-url');
  assert.equal(requests.length, start);
  fixtures.push(fixture, fixture);
  assert.equal((await fetchReadmeConfig('https://subscriptions.example/clash?token=fixture')).status, 'fetched');
  assert.deepEqual(requests[start].options.header, { 'User-Agent': 'clash.meta' });
  assert.equal(requests[start].options.maxRedirects, undefined);
  assert.equal(requests[start].options.maxLimit, 16 * 1024 * 1024 + 1);
  assert.equal((await fetchConfigFromUrl('http://legacy.example/profile.yaml')).status, 'fetched');
  assert.equal(requests[start + 1].options.maxRedirects, undefined);
});

test('configuration downloads enforce the 16 MiB limit and clear rejected bytes', async () => {
  const maxImport = 16 * 1024 * 1024;
  const limit = new Uint8Array(200 * 1024).fill(1);
  const overLimit = new Uint8Array(maxImport + 1).fill(2);
  fixtures.push({ responseCode: 200, result: limit.buffer }, { responseCode: 200, result: overLimit.buffer });
  const accepted = await fetchConfigFromUrl('https://panel.example/config');
  assert.equal(accepted.status, 'fetched');
  assert.equal(accepted.data.length, 200 * 1024);
  const rejected = await fetchConfigFromUrl('https://panel.example/config');
  assert.equal(rejected.status, 'too-large');
  assert.ok(overLimit.every(value => value === 0));
});

test('URL and README imports reject partial or delta bodies even when they contain usable YAML', async () => {
  for (const [read, responseCode] of [[fetchConfigFromUrl, 206], [fetchReadmeConfig, 206], [fetchReadmeConfig, 226]]) {
    const body = new TextEncoder().encode('proxies: []\nrules: [MATCH,DIRECT]');
    fixtures.push({ responseCode, result: body.buffer });
    const res = await read('https://panel.example/config');
    assert.equal(res.status, 'bad-response');
    assert.equal(res.errorCode, `HTTP_${responseCode}`);
    assert.ok(body.every(byte => byte === 0));
  }
});
