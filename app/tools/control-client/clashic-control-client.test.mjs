import assert from 'node:assert/strict';
import test from 'node:test';
import {
  ClashicControlClient,
  formatControlError,
  getControlLoadError,
  registerHttpExecutor,
  registerNativeControlModuleForTest
} from '../../entry/src/main/ets/ClashicControlClient.ts';

function makeMockNative() {
  let state = 'Idle';
  let runId = 0;
  let active = null;
  let selected = null;
  let delayGen = 0;
  const selections = new Map();
  const rollback = new Map();

  const snapshot = () => JSON.stringify({
    state,
    derivedState: state,
    runId,
    activeProfileId: active,
    selectedProfileId: selected,
    canEditOrImport: true,
    canSwitchProfile: true,
    delayGeneration: delayGen,
    lastError: null,
    lastErrorText: '',
    profiles: []
  });

  return {
    init: (_dir) => JSON.stringify({ ok: true, snapshot: JSON.parse(snapshot()) }),
    getSnapshot: () => snapshot(),
    clearError: () => snapshot(),
    beginStart: (pid) => { runId += 1; state = 'PreparingVpn'; selected = pid; return JSON.stringify({ ok: true, runId, state, error: null }); },
    markTunReady: (rid, _fd) => { state = rid === runId ? 'TunReady' : state; return JSON.stringify({ ok: rid === runId, runId: rid, state, activeProfileId: active, selectedProfileId: selected, usedHotReload: false, rolledBack: false, discardedStaleTun: rid !== runId, error: null }); },
    markCoreStarting: (rid) => { state = rid === runId ? 'CoreStarting' : state; return JSON.stringify({ ok: rid === runId, runId: rid, state, activeProfileId: active, selectedProfileId: selected, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: null }); },
    completeCoreStart: (rid, pid, _fd) => { state = 'Running'; active = pid; selected = pid; return JSON.stringify({ ok: rid === runId, runId: rid, state, activeProfileId: active, selectedProfileId: selected, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: null }); },
    failTransition: (rid, code, message, detail) => { state = 'Error'; return JSON.stringify({ ok: false, runId: rid, state, activeProfileId: null, selectedProfileId: selected, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: { code, message, detail } }); },
    stopVpn: () => { state = 'Idle'; active = null; return JSON.stringify({ ok: true, runId: ++runId, state, activeProfileId: null, selectedProfileId: selected, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: null }); },
    handleWatchdogTimeout: (reason) => { state = 'Error'; return JSON.stringify({ ok: false, runId: ++runId, state, activeProfileId: null, selectedProfileId: selected, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: { code: 'VPN_WATCHDOG_TIMEOUT', message: reason, detail: '' } }); },
    reconcileVpnState: (running, pid) => { state = running ? 'Running' : 'Idle'; active = pid || null; return snapshot(); },
    switchProfile: (pid) => { selected = pid; active = pid; return JSON.stringify({ ok: true, runId: ++runId, state, activeProfileId: active, selectedProfileId: selected, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: null }); },
    listProfiles: () => '[]',
    deleteProfile: () => JSON.stringify({ ok: true, error: null }),
    parseAndImportPayload: (raw, _name) => JSON.stringify({ ok: raw.length > 0, kind: 'PlainYaml', profileId: 'imp-1', byteSize: raw.length }),
    importRawFileBytes: (buf, _name) => JSON.stringify({ ok: true, profileId: 'file-1', byteSize: buf.byteLength }),
    readmeLoginAndImport: (_o, _e, _p, _n) => JSON.stringify({ ok: true, profileId: 'rm-1', panelType: 'V2Board', redirectCount: 2, byteSize: 204800 }),
    refreshProfile: (pid) => JSON.stringify({ ok: true, profileId: pid, panelType: 'V2Board', redirectCount: 1, byteSize: 204800 }),
    optimisticSelectProxy: (g, p) => { const prev = selections.get(g) ?? ''; if (!rollback.has(g)) rollback.set(g, prev); selections.set(g, p); return JSON.stringify({ ok: true, group: g, selected: p, previous: prev }); },
    confirmSelectProxy: (g) => { rollback.delete(g); return JSON.stringify({ ok: true, group: g }); },
    rollbackSelectProxy: (g) => { const prev = rollback.get(g) ?? null; rollback.delete(g); if (prev !== null) selections.set(g, prev); return JSON.stringify({ ok: true, group: g, selected: prev }); },
    nextDelayGeneration: () => JSON.stringify({ ok: true, generation: ++delayGen }),
    cancelDelayTests: () => JSON.stringify({ ok: true, generation: ++delayGen }),
    getProfileContent: (pid) => JSON.stringify({ ok: true, profileId: pid, byteSize: 10, content: 'proxies: []' }),
    getActiveProfilePath: () => JSON.stringify({ ok: true, activeProfileId: active, activeConfigPath: '/files/clashic_core/config.yaml', coreHomeDir: '/files/clashic_core', vaultDir: '/files/clashic_vault' })
  };
}

test('ClashicControlClient reports explicit load error without silent Harbor fallback', () => {
  registerNativeControlModuleForTest(undefined);
  assert.equal(ClashicControlClient.isAvailable(), false);
  const res = ClashicControlClient.init('/data/files');
  assert.equal(res.ok, false);
  assert.equal(res.error?.code, 'CONTROL_MODULE_LOAD_FAILED');
  assert.match(getControlLoadError(), /CONTROL_MODULE_LOAD_FAILED/);
  assert.match(formatControlError(res.error), /CONTROL_MODULE_LOAD_FAILED/);
});

test('ClashicControlClient wires VPN lifecycle, large import, optimistic select, and read-only vault APIs', () => {
  registerNativeControlModuleForTest(makeMockNative());
  try {
    assert.equal(ClashicControlClient.isAvailable(), true);
    const initRes = ClashicControlClient.init('/data/files');
    assert.equal(initRes.ok, true);

    const start = ClashicControlClient.beginStart('p1');
    assert.equal(start.ok, true);
    assert.equal(start.state, 'PreparingVpn');
    assert.equal(ClashicControlClient.markTunReady(start.runId, 12).state, 'TunReady');
    assert.equal(ClashicControlClient.markCoreStarting(start.runId).state, 'CoreStarting');
    assert.equal(ClashicControlClient.completeCoreStart(start.runId, 'p1', 12).state, 'Running');
    assert.equal(ClashicControlClient.getSnapshot().canSwitchProfile, true);

    const rm = ClashicControlClient.readmeLoginAndImport('https://panel.test', 'a@b.com', 'pw', 'Test');
    assert.equal(rm.ok, true);
    assert.equal(rm.byteSize, 204800);
    assert.equal(rm.redirectCount, 2);

    const opt = ClashicControlClient.optimisticSelectProxy('PROXY', 'HK-01');
    assert.equal(opt.selected, 'HK-01');
    ClashicControlClient.confirmSelectProxy('PROXY', 'HK-01');
    ClashicControlClient.optimisticSelectProxy('PROXY', 'JP-BAD');
    const rb = ClashicControlClient.rollbackSelectProxy('PROXY');
    assert.equal(rb.selected, 'HK-01');

    const g1 = ClashicControlClient.nextDelayGeneration().generation;
    const g2 = ClashicControlClient.cancelDelayTests().generation;
    assert.ok(g2 > g1);

    const content = ClashicControlClient.getProfileContent('rm-1');
    assert.equal(content.ok, true);
    const activePath = ClashicControlClient.getActiveProfilePath();
    assert.equal(activePath.ok, true);
    assert.equal(activePath.activeConfigPath, '/files/clashic_core/config.yaml');
  } finally {
    registerNativeControlModuleForTest(undefined);
  }
});

test('Sans-I/O runHttpFlow drives redirect hops and surfaces transport errors', async () => {
  const base = makeMockNative();
  let stepCount = 0;
  const requests = [];
  base.startHttpFlow = (kind, a1) => {
    assert.equal(kind, 'payload');
    return JSON.stringify({
      status: 'need_http',
      sessionId: 7,
      request: { method: 'GET', url: a1, headers: { 'User-Agent': 'clash.meta/v1.18.0' }, body: '', timeoutMs: 15000, maxBytes: 16777216 }
    });
  };
  base.submitHttpResponse = (sid, code, headersJson, body) => {
    assert.equal(sid, 7);
    stepCount += 1;
    if (code === -1) {
      return JSON.stringify({ status: 'error', ok: false, error: { code: 'SUB_NETWORK_ERROR', message: body, detail: '' } });
    }
    if (code === 302) {
      const h = JSON.parse(headersJson);
      return JSON.stringify({
        status: 'need_http',
        sessionId: 7,
        request: { method: 'GET', url: h.location, headers: { 'User-Agent': 'clash.meta/v1.18.0' }, body: '', timeoutMs: 15000, maxBytes: 16777216 }
      });
    }
    return JSON.stringify({ status: 'done', ok: true, kind: 'RemoteSubscription', profileId: 'imp-7', redirectCount: 1, byteSize: body.length });
  };

  registerNativeControlModuleForTest(base);
  registerHttpExecutor(async (req) => {
    requests.push(req.url);
    if (req.url.endsWith('/hop1')) {
      return { statusCode: 302, headers: { location: 'https://cdn.test/final.yaml' }, body: '' };
    }
    if (req.url.endsWith('/fail')) {
      throw new Error('socket reset');
    }
    return { statusCode: 200, headers: { 'subscription-userinfo': 'total=1000' }, body: 'proxies: []' };
  });
  try {
    const okRes = await ClashicControlClient.parseAndImportPayloadAsync('https://sub.test/hop1', 'Sub');
    assert.equal(okRes.ok, true);
    assert.equal(okRes.redirectCount, 1);
    assert.equal(okRes.profileId, 'imp-7');
    assert.deepEqual(requests, ['https://sub.test/hop1', 'https://cdn.test/final.yaml']);

    const errRes = await ClashicControlClient.parseAndImportPayloadAsync('https://sub.test/fail', 'Fail');
    assert.equal(errRes.ok, false);
    assert.equal(errRes.error?.code, 'SUB_NETWORK_ERROR');
    assert.match(errRes.error?.message ?? '', /socket reset/);
  } finally {
    registerHttpExecutor(undefined);
    registerNativeControlModuleForTest(undefined);
  }
});

test('QR scan payload import surfaces explicit success and structured error without silent drop', () => {
  registerNativeControlModuleForTest(makeMockNative());
  try {
    const okRes = ClashicControlClient.parseAndImportPayload('proxies:\n  - name: a\n', '二维码配置');
    assert.equal(okRes.ok, true);
    assert.equal(okRes.profileId, 'imp-1');

    const failRes = ClashicControlClient.parseAndImportPayload('', '二维码配置');
    assert.equal(failRes.ok, false);
  } finally {
    registerNativeControlModuleForTest(undefined);
  }

  // Missing native module MUST return explicit CONTROL_MODULE_LOAD_FAILED
  const unavailable = ClashicControlClient.parseAndImportPayload('https://sub.example.com/a.yaml', '二维码配置');
  assert.equal(unavailable.ok, false);
  assert.equal(unavailable.error?.code, 'CONTROL_MODULE_LOAD_FAILED');
  assert.match(formatControlError(unavailable.error), /CONTROL_MODULE_LOAD_FAILED/);
});

test('getSnapshot normalizes empty, populated-with-traffic, and raw error envelopes without locking UI', () => {
  const base = makeMockNative();
  // 1) Empty vault snapshot matching clashic_control_facade.cj exact JSON shape
  base.getSnapshot = () => '{"state":"Idle","derivedState":"Idle","runId":0,"activeProfileId":null,"selectedProfileId":null,"canEditOrImport":true,"canSwitchProfile":true,"delayGeneration":0,"lastError":null,"lastErrorText":"","profiles":[]}';
  registerNativeControlModuleForTest(base);
  try {
    const emptySnap = ClashicControlClient.getSnapshot();
    assert.ok(Array.isArray(emptySnap.profiles));
    assert.equal(emptySnap.profiles.length, 0);
    assert.equal(emptySnap.canEditOrImport, true);
    assert.equal(emptySnap.canSwitchProfile, true);

    // 2) Populated snapshot with subscription-userinfo traffic
    base.getSnapshot = () => '{"state":"Running","derivedState":"Running","runId":3,"activeProfileId":"rm-1","selectedProfileId":"rm-1","canEditOrImport":true,"canSwitchProfile":true,"delayGeneration":2,"lastError":null,"lastErrorText":"","profiles":[{"id":"rm-1","name":"Main","sourceUrl":"https://sub.test/a","sourceKind":"readme-subscription","panelType":"V2Board","updatedAtMs":1700000000000,"revision":2,"byteSize":210000,"traffic":{"upload":100,"download":200,"total":1000,"expire":2000000000}}]}';
    const fullSnap = ClashicControlClient.getSnapshot();
    assert.equal(fullSnap.profiles.length, 1);
    assert.equal(fullSnap.profiles[0].traffic?.total, 1000);
    assert.equal(fullSnap.canEditOrImport, true);
    assert.equal(fullSnap.canSwitchProfile, true);

    // 3) Raw error envelope (e.g. dlopen failure / CONTROL_NOT_INITIALIZED) must NEVER yield undefined profiles or lock UI
    base.getSnapshot = () => '{"ok":false,"error":{"code":"CONTROL_MODULE_LOAD_FAILED","message":"dlopen libohos_app_cangjie_entry.so failed","detail":""}}';
    const errSnap = ClashicControlClient.getSnapshot();
    assert.ok(Array.isArray(errSnap.profiles));
    assert.equal(errSnap.profiles.length, 0);
    assert.equal(errSnap.canEditOrImport, true);
    assert.equal(errSnap.canSwitchProfile, true);
    assert.equal(errSnap.lastError?.code, 'CONTROL_MODULE_LOAD_FAILED');
  } finally {
    registerNativeControlModuleForTest(undefined);
  }
});

test('Sans-I/O runHttpFlow drives redirect hops and surfaces transport errors', async () => {
  const base = makeMockNative();
  let stepCount = 0;
  const requests = [];
  base.startHttpFlow = (kind, a1) => {
    assert.equal(kind, 'payload');
    return JSON.stringify({
      status: 'need_http',
      sessionId: 7,
      request: { method: 'GET', url: a1, headers: { 'User-Agent': 'clash.meta/v1.18.0' }, body: '', timeoutMs: 15000, maxBytes: 16777216 }
    });
  };
  base.submitHttpResponse = (sid, code, headersJson, body) => {
    assert.equal(sid, 7);
    stepCount += 1;
    if (code === -1) {
      return JSON.stringify({ status: 'error', ok: false, error: { code: 'SUB_NETWORK_ERROR', message: body, detail: '' } });
    }
    if (code === 302) {
      const h = JSON.parse(headersJson);
      return JSON.stringify({
        status: 'need_http',
        sessionId: 7,
        request: { method: 'GET', url: h.location, headers: { 'User-Agent': 'clash.meta/v1.18.0' }, body: '', timeoutMs: 15000, maxBytes: 16777216 }
      });
    }
    return JSON.stringify({ status: 'done', ok: true, kind: 'RemoteSubscription', profileId: 'imp-7', redirectCount: 1, byteSize: body.length });
  };

  registerNativeControlModuleForTest(base);
  registerHttpExecutor(async (req) => {
    requests.push(req.url);
    if (req.url.endsWith('/hop1')) {
      return { statusCode: 302, headers: { location: 'https://cdn.test/final.yaml' }, body: '' };
    }
    if (req.url.endsWith('/fail')) {
      throw new Error('socket reset');
    }
    return { statusCode: 200, headers: { 'subscription-userinfo': 'total=1000' }, body: 'proxies: []' };
  });
  try {
    const okRes = await ClashicControlClient.parseAndImportPayloadAsync('https://sub.test/hop1', 'Sub');
    assert.equal(okRes.ok, true);
    assert.equal(okRes.redirectCount, 1);
    assert.equal(okRes.profileId, 'imp-7');
    assert.deepEqual(requests, ['https://sub.test/hop1', 'https://cdn.test/final.yaml']);

    const errRes = await ClashicControlClient.parseAndImportPayloadAsync('https://sub.test/fail', 'Fail');
    assert.equal(errRes.ok, false);
    assert.equal(errRes.error?.code, 'SUB_NETWORK_ERROR');
    assert.match(errRes.error?.message ?? '', /socket reset/);
  } finally {
    registerHttpExecutor(undefined);
    registerNativeControlModuleForTest(undefined);
  }
});
