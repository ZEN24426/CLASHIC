import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import {
  isRefreshableSubscriptionUrl,
  refreshSubscriptionProfile
} from '../../entry/src/main/ets/subscription/SubscriptionRefreshWorkflow.ts';

test('isRefreshableSubscriptionUrl accepts http(s) URLs and rejects local/empty values', () => {
  assert.equal(isRefreshableSubscriptionUrl('https://example.com/sub.yaml'), true);
  assert.equal(isRefreshableSubscriptionUrl('  http://example.com/sub  '), true);
  assert.equal(isRefreshableSubscriptionUrl(''), false);
  assert.equal(isRefreshableSubscriptionUrl('   '), false);
  assert.equal(isRefreshableSubscriptionUrl('file:///data/config.yaml'), false);
  assert.equal(isRefreshableSubscriptionUrl('qr://scan'), false);
});

test('refreshSubscriptionProfile rejects non-existent and local profiles without downloading', async () => {
  let downloaded = false;
  const missing = await refreshSubscriptionProfile('id-missing', {
    getProfile: async () => undefined,
    download: async () => { downloaded = true; return { status: 'network-error' }; },
    saveRefreshed: async () => ({ status: 'updated' }),
    mirrorActiveToVault: async () => {},
    reloadDisplay: async () => {}
  });
  assert.equal(missing.status, 'not-found');
  assert.equal(missing.mirrored, false);
  assert.equal(downloaded, false);

  const local = await refreshSubscriptionProfile('id-local', {
    getProfile: async () => ({ id: 'id-local', url: '', active: true }),
    download: async () => { downloaded = true; return { status: 'network-error' }; },
    saveRefreshed: async () => ({ status: 'updated' }),
    mirrorActiveToVault: async () => {},
    reloadDisplay: async () => {}
  });
  assert.equal(local.status, 'no-url');
  assert.equal(local.mirrored, false);
  assert.equal(downloaded, false);
});

test('refreshSubscriptionProfile preserves old profile and skips vault mirror on download failure', async () => {
  let saved = false;
  let mirrored = false;
  let reloaded = false;
  const leaked = new Uint8Array([1, 2, 3, 4]);

  const outcome = await refreshSubscriptionProfile('p1', {
    getProfile: async () => ({ id: 'p1', url: 'https://sub.example/a', active: true }),
    download: async () => ({ status: 'bad-response', data: leaked }),
    saveRefreshed: async () => { saved = true; return { status: 'updated' }; },
    mirrorActiveToVault: async () => { mirrored = true; },
    reloadDisplay: async () => { reloaded = true; }
  });

  assert.equal(outcome.status, 'bad-response');
  assert.equal(outcome.mirrored, false);
  assert.match(outcome.message, /未覆盖旧配置/);
  assert.equal(saved, false);
  assert.equal(mirrored, false);
  assert.equal(reloaded, false);
  assert.deepEqual(Array.from(leaked), [0, 0, 0, 0]);
});

test('refreshSubscriptionProfile preserves old profile and wipes bytes on invalid YAML', async () => {
  let mirrored = false;
  let reloaded = false;
  const payload = new TextEncoder().encode('not-yaml-at-all');

  const outcome = await refreshSubscriptionProfile('p2', {
    getProfile: async () => ({ id: 'p2', url: 'https://sub.example/b', active: true }),
    download: async () => ({ status: 'fetched', data: payload }),
    saveRefreshed: async () => ({ status: 'invalid-content' }),
    mirrorActiveToVault: async () => { mirrored = true; },
    reloadDisplay: async () => { reloaded = true; }
  });

  assert.equal(outcome.status, 'invalid-content');
  assert.equal(outcome.mirrored, false);
  assert.match(outcome.message, /已保留旧配置/);
  assert.equal(mirrored, false);
  assert.equal(reloaded, false);
  assert.equal(payload.every((b) => b === 0), true);
});

test('refreshSubscriptionProfile updates active profile, mirrors VPN vault, and reloads display', async () => {
  const order = [];
  const payload = new TextEncoder().encode('proxies:\n  - name: n1\n');
  const traffic = { upload: 10, download: 20, total: 100, expire: 0, fetchedAt: 1234, available: true };
  let receivedTraffic;

  const outcome = await refreshSubscriptionProfile('p3', {
    getProfile: async () => ({ id: 'p3', url: 'https://sub.example/c', active: true }),
    download: async () => {
      order.push('download');
      return { status: 'fetched', data: payload, traffic };
    },
    saveRefreshed: async (_id, data, t) => {
      order.push('save');
      assert.ok(data.length > 0);
      receivedTraffic = t;
      return { status: 'updated', wasActive: true };
    },
    mirrorActiveToVault: async () => { order.push('mirror'); },
    reloadDisplay: async () => { order.push('reload'); }
  });

  assert.equal(outcome.status, 'updated');
  assert.equal(outcome.mirrored, true);
  assert.deepEqual(receivedTraffic, traffic);
  assert.deepEqual(order, ['download', 'save', 'mirror', 'reload']);
  assert.equal(payload.every((b) => b === 0), true);
});

test('refreshSubscriptionProfile updates inactive profile without mirroring VPN vault', async () => {
  let mirrored = false;
  let reloaded = false;
  const payload = new TextEncoder().encode('proxies:\n  - name: n2\n');

  const outcome = await refreshSubscriptionProfile('p4', {
    getProfile: async () => ({ id: 'p4', url: 'https://sub.example/d', active: false }),
    download: async () => ({ status: 'fetched', data: payload }),
    saveRefreshed: async () => ({ status: 'updated', wasActive: false }),
    mirrorActiveToVault: async () => { mirrored = true; },
    reloadDisplay: async () => { reloaded = true; }
  });

  assert.equal(outcome.status, 'updated');
  assert.equal(outcome.mirrored, false);
  assert.equal(mirrored, false);
  assert.equal(reloaded, true);
});

test('ClashicConfig.ets retains zero @kit.* direct imports', () => {
  const src = fs.readFileSync(
    new URL('../../entry/src/main/ets/pages/ClashicConfig.ets', import.meta.url),
    'utf8'
  );
  assert.equal(src.includes('@kit.'), false);
  assert.equal(src.includes('onRefresh'), true);
  assert.equal(src.includes('refreshingId'), true);
});
