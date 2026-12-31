import assert from 'node:assert/strict';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const REPO_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../..');
const repoFile = (...segments) => path.join(REPO_ROOT, ...segments);
import { ClashicControlClient } from '../../entry/src/main/ets/ClashicControlClient.ts';
import { ImportPayloadParser } from '../../entry/src/main/ets/control/ImportPayloadParser.ts';
import { MemoryStorageBackend, ProfileVault, normalizeCoreYamlForMutsumi } from '../../entry/src/main/ets/control/ProfileVault.ts';
import { ProxySelectionState } from '../../entry/src/main/ets/control/ProxySelectionState.ts';
import { ReadmeSubscriptionService } from '../../entry/src/main/ets/control/ReadmeSubscriptionService.ts';
import { SubscriptionEngine } from '../../entry/src/main/ets/control/SubscriptionEngine.ts';
import { VpnSessionMachine } from '../../entry/src/main/ets/control/VpnSessionMachine.ts';
import { utf8Decode, utf8Encode, summarizeProfileYaml } from '../../entry/src/main/ets/control/types.ts';

function makeMockHttp(routes) {
  const seen = [];
  return {
    seen,
    async send(req) {
      seen.push(req);
      const handler = routes[req.url];
      if (!handler) {
        return { ok: true, response: { statusCode: 404, headers: {}, setCookies: [], body: utf8Encode('{"message":"Not Found"}') } };
      }
      return typeof handler === 'function' ? handler(req) : handler;
    }
  };
}

function makeMockVpnAdapter() {
  return {
    hotReload: false,
    failStart: '',
    running: false,
    active: null,
    discarded: [],
    supportsHotReload() { return this.hotReload; },
    activateProfile(id) { this.active = id; return { ok: true }; },
    start(id) {
      if (id === this.failStart) return { ok: false, error: { code: 'CORE_REJECT', message: 'bad yaml', detail: id } };
      this.running = true; this.active = id; return { ok: true };
    },
    stop() { this.running = false; return { ok: true }; },
    reload(id) { this.active = id; this.running = true; return { ok: true }; },
    discardTun(runId, fd) { this.discarded.push([runId, fd]); },
    isActuallyRunning() { return this.running; },
    currentActiveProfileId() { return this.active; }
  };
}

test('ImportPayloadParser handles all 5 tiers including tuic:// and explicit diagnostics', () => {
  const deep = ImportPayloadParser.parse('clash://install-config?url=https%3A%2F%2Fsub.test%2Fa.yaml');
  assert.equal(deep.ok, true);
  assert.equal(deep.kind, 'RemoteSubscription');
  assert.equal(deep.subscriptionUrl, 'https://sub.test/a.yaml');

  const direct = ImportPayloadParser.parse('\uFEFFhttps://sub.test/direct.yaml\n');
  assert.equal(direct.ok, true);
  assert.equal(direct.kind, 'RemoteSubscription');

  const hy2 = ImportPayloadParser.parse('hy2://pw@edge.test:8443?sni=edge.test&insecure=1#HK-Hy2');
  assert.equal(hy2.ok, true);
  assert.equal(hy2.kind, 'NodeShareYaml');
  assert.match(hy2.yamlContent, /type: hysteria2/);

  const tuic = ImportPayloadParser.parse('tuic://11111111-2222-3333-4444-555555555555:secret@t.test:443?sni=t.test#TUIC-1');
  assert.equal(tuic.ok, true);
  assert.match(tuic.yamlContent, /type: tuic/);

  const b64 = Buffer.from('# header\nmixed-port: 7890\nproxy-providers:\n  p1:\n    type: http\n').toString('base64url');
  const parsedB64 = ImportPayloadParser.parse(b64);
  assert.equal(parsedB64.ok, true);
  assert.equal(parsedB64.decodedFromBase64, true);
  assert.equal(parsedB64.kind, 'PlainYaml');

  const bad = ImportPayloadParser.parse('not-a-valid-payload');
  assert.equal(bad.ok, false);
  assert.equal(bad.error?.code, 'IMPORT_UNRECOGNIZED');
});

test('ProfileVault enforces 16 MiB, syncs active config.yaml, and guards acceptRefresh', () => {
  const backend = new MemoryStorageBackend();
  const vault = new ProfileVault(backend);
  const yaml1 = 'proxies:\n  - name: n1\n    type: direct\nrules:\n  - MATCH,DIRECT\n';
  const yaml2 = 'proxies:\n  - name: n2\n    type: direct\nrules:\n  - MATCH,DIRECT\n';
  assert.equal(vault.saveProfile('p1', 'One', utf8Encode(yaml1), { sourceUrl: 'https://a.test/1' }).ok, true);
  assert.equal(utf8Decode(backend.readActiveCoreConfig()), yaml1);

  assert.equal(vault.saveProfile('p2', 'Two', utf8Encode(yaml2)).ok, true);
  assert.equal(vault.setActive('p2').ok, true);
  assert.equal(utf8Decode(backend.readActiveCoreConfig()), yaml2);

  // Oversized > 16 MiB rejected
  const huge = new Uint8Array(16 * 1024 * 1024 + 1);
  assert.equal(vault.saveProfile('huge', 'Huge', huge).error?.code, 'VAULT_SIZE_EXCEEDED');

  // acceptRefresh rejects deleted profile, changed URL, or bumped revision
  assert.equal(vault.acceptRefresh('missing', 'https://a.test/1', 1)?.code, 'SUB_REFRESH_STALE_ABORTED');
  assert.equal(vault.acceptRefresh('p1', 'https://other.test/2', 1)?.code, 'SUB_REFRESH_STALE_ABORTED');
  assert.equal(vault.acceptRefresh('p1', 'https://a.test/1', 99)?.code, 'SUB_REFRESH_STALE_ABORTED');
  assert.equal(vault.acceptRefresh('p1', 'https://a.test/1', 1), null);
});

test('SubscriptionEngine follows <=5 redirects with cookies, parses userinfo, and Readme falls back to SSPanel', async () => {
  const okYaml = 'proxies:\n  - name: a\n    type: direct\nrules:\n  - MATCH,DIRECT\n';
  const http = makeMockHttp({
    'https://start.test/sub': { ok: true, response: { statusCode: 302, headers: { location: '/final.yaml' }, setCookies: ['sid=abc; Path=/'], body: new Uint8Array(0) } },
    'https://start.test/final.yaml': (req) => {
      assert.equal(req.headers['Cookie'], 'sid=abc');
      return { ok: true, response: { statusCode: 200, headers: { 'subscription-userinfo': 'upload=10; download=20; total=100; expire=2000000000' }, setCookies: [], body: utf8Encode(okYaml) } };
    },
    'https://ss.test/api/v1/passport/auth/login': { ok: true, response: { statusCode: 404, headers: {}, setCookies: [], body: utf8Encode('{}') } },
    'https://ss.test/auth/login': { ok: true, response: { statusCode: 200, headers: {}, setCookies: ['uid=7; Path=/'], body: utf8Encode('{"ret":1,"msg":"ok"}') } },
    'https://ss.test/user': { ok: true, response: { statusCode: 200, headers: {}, setCookies: [], body: utf8Encode('<a href="/link/tok?clash=1&amp;x=2">sub</a>') } },
    'https://ss.test/link/tok?clash=1&x=2': { ok: true, response: { statusCode: 200, headers: {}, setCookies: [], body: utf8Encode(okYaml) } }
  });
  const engine = new SubscriptionEngine(http);
  const res = await engine.fetch('https://start.test/sub');
  assert.equal(res.ok, true);
  assert.equal(res.redirectCount, 1);
  assert.equal(res.traffic?.total, 100);

  const vault = new ProfileVault(new MemoryStorageBackend());
  const readme = new ReadmeSubscriptionService(http, engine);
  const imp = await readme.loginAndImportToVault(vault, 'rm1', 'SS', 'https://ss.test', 'u@t.com', 'pw');
  assert.equal(imp.ok, true);
  assert.equal(imp.panelType, 'SSPanel');
});

test('VpnSessionMachine enforces 8 sub-stages, discardTun on stale runId, and lock-free rollback', () => {
  const adapter = makeMockVpnAdapter();
  const sm = new VpnSessionMachine(adapter);
  assert.equal(sm.canEditOrImportProfile(), true);
  assert.equal(sm.canSwitchProfile(), true);

  const s1 = sm.beginStart('p1');
  assert.equal(s1.state, 'PreparingVpn');
  assert.equal(sm.markTunReady(s1.runId, 11).state, 'TunReady');
  assert.equal(sm.markCoreStarting(s1.runId).state, 'CoreStarting');
  assert.equal(sm.completeCoreStart(s1.runId, 'p1').state, 'Running');

  // Superseded runId discards late tunFd
  const s2 = sm.beginStart('p2');
  sm.stop();
  const stale = sm.markTunReady(s2.runId, 88);
  assert.equal(stale.discardedStaleTun, true);
  assert.deepEqual(adapter.discarded, [[s2.runId, 88]]);

  // Switch failure rolls back live runtime while keeping user's selectedProfileId
  const ok = sm.beginStart('healthy');
  sm.completeCoreStart(ok.runId, 'healthy');
  adapter.failStart = 'bad-target';
  const sw = sm.switchProfile('bad-target', true, true);
  assert.equal(sw.rolledBack, true);
  assert.equal(sw.activeProfileId, 'healthy');
  assert.equal(sw.selectedProfileId, 'bad-target');
});

test('ProxySelectionState optimistic select, rollback, and delay generation cancelation', () => {
  const sel = new ProxySelectionState();
  sel.optimisticSelect('PROXY', 'HK-01');
  sel.confirmSelection('PROXY');
  sel.optimisticSelect('PROXY', 'JP-BAD');
  assert.equal(sel.rollbackSelection('PROXY'), 'HK-01');

  const g1 = sel.nextDelayTestGeneration();
  const g2 = sel.cancelDelayTests();
  assert.equal(sel.isDelayTestGenerationCurrent(g1), false);
  assert.equal(sel.isDelayTestGenerationCurrent(g2), true);
});

test('ClashicControlClient works natively with zero ark_interop or dlopen', async () => {
  const backend = new MemoryStorageBackend();
  const http = makeMockHttp({
    'https://sub.test/ok.yaml': { ok: true, response: { statusCode: 200, headers: {}, setCookies: [], body: utf8Encode('proxies:\n  - name: n\n    type: direct\nrules:\n  - MATCH,DIRECT\n') } }
  });
  ClashicControlClient.configureAdapters(backend, http);
  assert.equal(ClashicControlClient.isAvailable(), true);
  assert.equal(ClashicControlClient.init('/files').ok, true);

  const imp = await ClashicControlClient.parseAndImportPayloadAsync('https://sub.test/ok.yaml', 'Test');
  assert.equal(imp.ok, true);
  assert.equal(ClashicControlClient.getSnapshot().profiles.length, 1);
  assert.equal(ClashicControlClient.getSnapshot().canEditOrImport, true);
  assert.equal(ClashicControlClient.getActiveProfilePath().activeConfigPath, '/memory/clashic-core/config.yaml');
});

test('mortis flow: minimal YAML without health-check group imports, summarizes, switches, and syncs clashic-core/config.yaml', async () => {
  const backend = new MemoryStorageBackend();
  const http = makeMockHttp({});
  ClashicControlClient.configureAdapters(backend, http);

  const minimalYaml = [
    'mixed-port: 7890',
    'proxies:',
    '  - name: "Tokyo-HY2"',
    '    type: hysteria2',
    '    server: 1.2.3.4',
    '    port: 443',
    '    password: secret',
    'rules:',
    '  - MATCH,Tokyo-HY2'
  ].join('\n');

  // No proxy-groups / no health-check group — must import & activate cleanly
  const imp = await ClashicControlClient.parseAndImportPayloadAsync(minimalYaml, 'Minimal');
  assert.equal(imp.ok, true);
  assert.equal(ClashicControlClient.getSnapshot().profiles.length, 1);

  const summary = ClashicControlClient.getActiveProfileSummary();
  assert.equal(summary.nodeCount, 1);
  assert.equal(summary.groupCount, 0);
  assert.equal(summary.ruleCount, 1);
  assert.deepEqual(summary.nodeNames, ['Tokyo-HY2']);

  // Must mirror directly to clashic-core/config.yaml for mutsumi launch
  assert.equal(ClashicControlClient.getActiveProfilePath().activeConfigPath, '/memory/clashic-core/config.yaml');
  assert.equal(utf8Decode(backend.readActiveCoreConfig()), minimalYaml);

  // Start flow proceeds without any health-group gate
  const started = ClashicControlClient.beginStart(imp.profileId);
  assert.equal(started.ok, true);
  assert.equal(started.state, 'PreparingVpn');
  assert.equal(ClashicControlClient.markTunReady(started.runId, 42).state, 'TunReady');
  assert.equal(ClashicControlClient.markCoreStarting(started.runId).state, 'CoreStarting');
  assert.equal(ClashicControlClient.completeCoreStart(started.runId, imp.profileId, 42).state, 'Running');

  // Lock-free switch even while Running
  const imp2 = ClashicControlClient.parseAndImportPayload('mixed-port: 7890\nproxies:\n  - name: "SG-1"\n    type: direct\nrules:\n  - MATCH,DIRECT\n', 'Second');
  assert.equal(imp2.ok, true);
  const sw = ClashicControlClient.switchProfile(imp2.profileId, true, true);
  assert.equal(sw.ok, true);
  assert.equal(ClashicControlClient.getSnapshot().activeProfileId, imp2.profileId);
  assert.equal(ClashicControlClient.getSnapshot().canEditOrImport, true);
  assert.equal(ClashicControlClient.getSnapshot().canSwitchProfile, true);
});

test('Callback regression: adapter flag, file/URL/QR import refresh, README onImported & OhosHttpTransport redirects', async () => {
  const fs = await import('node:fs');
  const backend = new MemoryStorageBackend();
  const http = makeMockHttp({
    'https://sub.test/r1': { ok: true, response: { statusCode: 302, headers: { location: 'https://sub.test/final' }, setCookies: ['tok=1; Path=/'], body: new Uint8Array(0) } },
    'https://sub.test/final': { ok: true, response: { statusCode: 200, headers: {}, setCookies: [], body: utf8Encode('mixed-port: 7890\nproxies:\n  - name: rnode\n    type: direct\nrules:\n  - MATCH,DIRECT\n') } }
  });
  ClashicControlClient.configureAdapters(backend, http);
  assert.equal(ClashicControlClient.hasConfiguredAdapters(), true);

  // URL import through ClashicControlClient updates snapshot profiles immediately
  const urlRes = await ClashicControlClient.parseAndImportPayloadAsync('https://sub.test/r1', 'URLSub');
  assert.equal(urlRes.ok, true);
  assert.equal(urlRes.redirectCount, 1);
  assert.equal(ClashicControlClient.getSnapshot().profiles.length, 1);

  // File bytes import updates snapshot profiles immediately
  const yamlBytes = utf8Encode('mixed-port: 7890\nproxies:\n  - name: fnode\n    type: direct\nrules:\n  - MATCH,DIRECT\n');
  const fileRes = ClashicControlClient.importRawFileBytes(yamlBytes.buffer.slice(yamlBytes.byteOffset, yamlBytes.byteOffset + yamlBytes.byteLength), 'Local');
  assert.equal(fileRes.ok, true);
  assert.equal(ClashicControlClient.getSnapshot().profiles.length, 2);

  // Static wiring checks preventing regressions in ArkTS UI/extension callbacks
  const httpSrc = fs.readFileSync(repoFile('app', 'entry', 'src', 'main', 'ets', 'control', 'OhosHttpTransport.ets'), 'utf8');
  assert.match(httpSrc, /maxRedirects:\s*req\.method === 'GET' \? DEFAULT_MAX_REDIRECTS : 0/);

  const vpnSrc = fs.readFileSync(repoFile('app', 'entry', 'src', 'main', 'ets', 'vpn', 'ClashicVpnAbility.ets'), 'utf8');
  assert.match(vpnSrc, /hasConfiguredAdapters\(\)/);
  assert.match(vpnSrc, /configureAdapters\(new OhosStorageBackend\(filesDir\), new OhosHttpTransport\(\)\)/);

  const readmeSrc = fs.readFileSync(repoFile('app', 'entry', 'src', 'main', 'ets', 'pages', 'ClashicReadmeImport.ets'), 'utf8');
  assert.match(readmeSrc, /this\.onImported\(res\)/);

  const indexSrc = fs.readFileSync(repoFile('app', 'entry', 'src', 'main', 'ets', 'pages', 'Index.ets'), 'utf8');
  assert.match(indexSrc, /ensureControlReady\(\)/);
  assert.match(indexSrc, /onImported:\s*\(result:\s*ImportResultDto\)/);
  assert.match(indexSrc, /DEFAULT_PROBE_URL/);
  assert.match(indexSrc, /ClashicControlClient\.parseAndImportPayloadAsync\(cleaned, effectiveLabel\)/);
  assert.match(indexSrc, /writeVpnCommand\(context, startCmd\)/);
  assert.match(indexSrc, /pollVpnStatus\(\)/);
  assert.match(vpnSrc, /this\.context\.filesDir/);
  assert.match(vpnSrc, /lastHandledSessionId/);
  assert.match(vpnSrc, /reloadVaultIndex\(\)/);
  assert.match(vpnSrc, /await this\.publishStatus\('unavailable'\);\s*\r?\n\s*await this\.cleanupTunAndCore\(\);/);
  assert.match(indexSrc, /startWatchdogDeadlineMs/);
  assert.match(indexSrc, /handleWatchdogTimeout/);
});

test('Watchdog timeout exits PreparingVpn cleanly without locking UI & reloadVaultIndex refreshes active profile', () => {
  const backend = new MemoryStorageBackend();
  const http = makeMockHttp({});
  ClashicControlClient.configureAdapters(backend, http);

  const started = ClashicControlClient.beginStart('p1');
  assert.equal(started.state, 'PreparingVpn');

  const timedOut = ClashicControlClient.handleWatchdogTimeout('VPN 启动超时（8s）');
  assert.equal(timedOut.ok, false);
  assert.equal(timedOut.state, 'Error');
  const snap = ClashicControlClient.getSnapshot();
  assert.equal(snap.state, 'Error');
  assert.equal(snap.canEditOrImport, true);
  assert.equal(snap.canSwitchProfile, true);
  assert.match(snap.lastErrorText, /VPN_WATCHDOG_TIMEOUT/);

  // Simulate another process updating vault_index.json
  const secondVault = new ProfileVault(backend);
  secondVault.saveProfile('ext-id', 'External', utf8Encode('mixed-port: 7890\nproxies:\n  - name: e\n    type: direct\nrules:\n  - MATCH,DIRECT\n'), { setAsActive: true });
  ClashicControlClient.reloadVaultIndex();
  assert.equal(ClashicControlClient.getActiveProfilePath().activeProfileId, 'ext-id');
});

test('normalizeCoreYamlForMutsumi passes raw YAML through unchanged for native Lenient parsing', () => {
  const raw = [
    'mixed-port: 7890',
    'proxies:',
    '  - name: "Good-1"',
    '    type: vless',
    '    server: 198.51.100.1',
    '    port: 443',
    '    network: ws',
    '  - name: "Good-Vmess-HTTP"',
    '    type: vmess',
    '    server: 198.51.100.4',
    '    port: 443',
    '    network: http',
    '  - name: "Bad-XHTTP"',
    '    type: vless',
    '    server: 198.51.100.2',
    '    port: 443',
    '    network: xhttp',
    '  - name: "Bad-VLESS-HTTP"',
    '    type: vless',
    '    server: 198.51.100.5',
    '    port: 443',
    '    network: http',
    'proxy-groups:',
    '  - name: "AUTO"',
    '    type: select',
    '    proxies:',
    '      - "Good-1"',
    '      - "Bad-XHTTP"',
    '      - "Bad-VLESS-HTTP"',
    'rules:',
    '  - MATCH,AUTO'
  ].join('\n');

  const norm = normalizeCoreYamlForMutsumi(raw);
  assert.equal(norm.removedProxies, 0);
  assert.equal(norm.yaml, raw);

  // Raw profile is mirrored verbatim to core; mutsumi handles unsupported nodes natively
  const backend = new MemoryStorageBackend();
  const vault = new ProfileVault(backend);
  assert.equal(vault.saveProfile('real', 'RealLike', utf8Encode(raw), { setAsActive: true }).ok, true);
  assert.equal(vault.readProfileString('real'), raw);
  assert.equal(utf8Decode(backend.readActiveCoreConfig()), raw);
  const mirrorDiag = vault.refreshActiveCoreMirror();
  assert.equal(mirrorDiag.removed, 0);
  assert.equal(mirrorDiag.xhttpMatches, 3);
  assert.equal(utf8Decode(backend.readActiveCoreConfig()), raw);
});

test('VPN hard gates: startTun failure never enters active, VpnConfig has default route, 15s watchdog & persistent core worker', async () => {
  const fs = await import('node:fs');
  const backend = new MemoryStorageBackend();
  const http = makeMockHttp({});
  ClashicControlClient.configureAdapters(backend, http);

  const started = ClashicControlClient.beginStart('p-tun');
  assert.equal(started.state, 'PreparingVpn');
  assert.equal(ClashicControlClient.markTunReady(started.runId, 42).state, 'TunReady');
  assert.equal(ClashicControlClient.markCoreStarting(started.runId).state, 'CoreStarting');
  const failed = ClashicControlClient.failTransition(started.runId, 'CORE_TUN_START_FAILED', 'TUN 接管内核失败 (code=0)');
  assert.equal(failed.state, 'Error');
  assert.notEqual(ClashicControlClient.getSnapshot().state, 'Running');
  assert.equal(ClashicControlClient.getSnapshot().canEditOrImport, true);

  const vpnSrc = fs.readFileSync(repoFile('app', 'entry', 'src', 'main', 'ets', 'vpn', 'ClashicVpnAbility.ets'), 'utf8');
  assert.match(vpnSrc, /tunFd < 0/);
  assert.match(vpnSrc, /tunStarted !== 1/);
  assert.match(vpnSrc, /this\.activeReady = true;/);
  assert.match(vpnSrc, /startTunAtEpochAsync result=/);
  assert.match(vpnSrc, /launchAtEpochAsync result=/);

  const cfgSrc = fs.readFileSync(repoFile('app', 'entry', 'src', 'main', 'ets', 'vpn', 'HarmonyVpnConfig.ets'), 'utf8');
  assert.match(cfgSrc, /address: '172\.19\.0\.1', family: 1/);
  assert.match(cfgSrc, /destination: \{ address: \{ address: '0\.0\.0\.0', family: 1 \}, prefixLength: 0 \}/);
  assert.match(cfgSrc, /isDefaultRoute: true/);
  assert.match(cfgSrc, /dnsAddresses: \['172\.19\.0\.2'\]/);

  const indexSrc = fs.readFileSync(repoFile('app', 'entry', 'src', 'main', 'ets', 'pages', 'Index.ets'), 'utf8');
  assert.match(indexSrc, /START_WATCHDOG_TIMEOUT_MS: number = 15000/);
  assert.match(indexSrc, /probeVpnActiveSession/);
  assert.match(indexSrc, /VPN_PROCESS_LOST/);

  const cmakeSrc = fs.readFileSync(repoFile('app', 'entry', 'src', 'main', 'cpp', 'CMakeLists.txt'), 'utf8');
  assert.match(cmakeSrc, /mutsumi_embed\.h/);
  assert.doesNotMatch(cmakeSrc, /core_worker\.c/);
  const bridgeSrc = fs.readFileSync(repoFile('app', 'entry', 'src', 'main', 'cpp', 'clashic_core_info.c'), 'utf8');
  const dlsymMatches = bridgeSrc.match(/dlsym\(g_core_dl, "mutsumi_[a-z_]+"/g) || [];
  assert.equal(dlsymMatches.length, 11);
  assert.doesNotMatch(bridgeSrc, /ClashicLaunch|ClashicStartTun|ClashicStop|ClashicFree|ClashicCoreRuntime/);
  assert.match(bridgeSrc, /MutsumiCore/);
  assert.match(bridgeSrc, /bridge_protect_fd_cb/);
  assert.match(bridgeSrc, /opts\.lenient_mode = 1/);
  assert.match(bridgeSrc, /opts\.low_memory = 0/);
  assert.match(vpnSrc, /reloadAtEpochAsync/);
  assert.match(vpnSrc, /onNetworkChangedAsync/);
  assert.match(vpnSrc, /statusJsonAsync/);
});

test('summarizeProfileYaml handles block, inline flow JSON/YAML, unindented, quoted keys, mixed indent & comments', () => {
  // 1. Block YAML with nested ws-opts headers.name (must not double count)
  const blockYaml = [
    'mixed-port: 7890',
    'proxies: # main nodes',
    '  - name: "Node-A"',
    '    type: vless',
    '    ws-opts:',
    '      headers:',
    '        name: ignored-nested',
    '  - type: ss',
    "    name: 'Node-B, East' # trailing comment",
    '  -',
    '    name: Node-C',
    '    type: direct',
    'proxy-groups: # groups',
    '  - name: PROXY',
    '    type: select',
    '    proxies:',
    '      - Node-A',
    'rules:',
    '  - MATCH,PROXY'
  ].join('\n');
  const s1 = summarizeProfileYaml(blockYaml);
  assert.equal(s1.nodeCount, 3);
  assert.deepEqual(s1.nodeNames, ['Node-A', 'Node-B, East', 'Node-C']);
  assert.equal(s1.groupCount, 1);
  assert.deepEqual(s1.groupNames, ['PROXY']);
  assert.equal(s1.ruleCount, 1);

  // 2. Inline flow YAML / JSON style with quoted section keys and column-0 items
  const flowYaml = [
    '\uFEFF"proxies": # inline JSON-style',
    '- { name: "Alpha", type: vless, server: 198.51.100.1, port: 443 }',
    '- {"type":"trojan","name":"Beta, 02","server":"198.51.100.2","port":443}',
    '    - { type: ss, name: \'Gamma\'\'s Node\', server: 198.51.100.3, port: 8388 }',
    '\t- {name: Delta, type: direct}',
    "'proxy-groups':",
    '- { name: "AUTO", type: url-test, proxies: [Alpha, Beta] }',
    '- {"name":"MANUAL","type":"select","proxies":["AUTO","DIRECT"]}',
    'rules:',
    '- DOMAIN-SUFFIX,example.com,AUTO',
    '- MATCH,MANUAL'
  ].join('\n');
  const s2 = summarizeProfileYaml(flowYaml);
  assert.equal(s2.nodeCount, 4);
  assert.deepEqual(s2.nodeNames, ['Alpha', 'Beta, 02', "Gamma's Node", 'Delta']);
  assert.equal(s2.groupCount, 2);
  assert.deepEqual(s2.groupNames, ['AUTO', 'MANUAL']);
  assert.equal(s2.ruleCount, 2);

  // 3. Single-line and multi-line flow sequence right after key
  const inlineSeqYaml = [
    'proxies: [{ name: "S1", type: direct }, { "name": "S2", "type": "direct" }]',
    'proxy-groups: [',
    '  { name: "G1", type: select, proxies: ["S1", "S2"] },',
    '  { name: "G2", type: url-test, proxies: ["S1"] }',
    ']',
    'rules: [MATCH,G1]'
  ].join('\n');
  const s3 = summarizeProfileYaml(inlineSeqYaml);
  assert.equal(s3.nodeCount, 2);
  assert.deepEqual(s3.nodeNames, ['S1', 'S2']);
  assert.equal(s3.groupCount, 2);
  assert.deepEqual(s3.groupNames, ['G1', 'G2']);
  assert.equal(s3.ruleCount, 1);
});

test('ClashicControlClient wires GET /proxies, PUT /proxies/<group>, and GET /proxies/<node>/delay', async () => {
  const backend = new MemoryStorageBackend();
  let putBody = '';
  let failPut = false;
  const http = makeMockHttp({
    'http://127.0.0.1:9090/proxies': {
      ok: true,
      response: {
        statusCode: 200,
        headers: { 'content-type': 'application/json' },
        setCookies: [],
        body: utf8Encode(JSON.stringify({
          proxies: {
            DIRECT: { type: 'Direct', history: [] },
            PROXY: { type: 'Selector', now: 'HK-01', all: ['HK-01', 'JP-02'], history: [] },
            'HK-01': { type: 'Vless', history: [{ delay: 42 }] },
            'JP-02': { type: 'Trojan', history: [] }
          }
        }))
      }
    },
    'http://127.0.0.1:9090/proxies/PROXY': (req) => {
      assert.equal(req.method, 'PUT');
      putBody = req.body;
      if (failPut) {
        return { ok: true, response: { statusCode: 500, headers: {}, setCookies: [], body: utf8Encode('{"message":"err"}') } };
      }
      return { ok: true, response: { statusCode: 204, headers: {}, setCookies: [], body: new Uint8Array(0) } };
    },
    'http://127.0.0.1:9090/proxies/HK-01/delay?timeout=5000&url=http%3A%2F%2Fwww.gstatic.com%2Fgenerate_204': {
      ok: true,
      response: { statusCode: 200, headers: {}, setCookies: [], body: utf8Encode('{"delay":88}') }
    },
    'http://127.0.0.1:9090/proxies/JP-02/delay?timeout=5000&url=http%3A%2F%2Fwww.gstatic.com%2Fgenerate_204': {
      ok: true,
      response: { statusCode: 504, headers: {}, setCookies: [], body: utf8Encode('{"message":"timeout"}') }
    }
  });
  ClashicControlClient.configureAdapters(backend, http);

  const list = await ClashicControlClient.fetchControllerProxies();
  assert.equal(list.ok, true);
  assert.equal(list.primaryGroup, 'PROXY');
  assert.equal(list.currentNode, 'HK-01');
  assert.equal(list.proxies.find((p) => p.name === 'HK-01')?.delayMs, 42);

  const selOk = await ClashicControlClient.selectControllerProxy('PROXY', 'JP-02');
  assert.equal(selOk.ok, true);
  assert.equal(selOk.selected, 'JP-02');
  assert.deepEqual(JSON.parse(putBody), { name: 'JP-02' });

  failPut = true;
  const selFail = await ClashicControlClient.selectControllerProxy('PROXY', 'HK-01');
  assert.equal(selFail.ok, false);
  assert.equal(selFail.selected, 'JP-02'); // rolled back

  const d1 = await ClashicControlClient.testNodeDelay('HK-01');
  assert.equal(d1.ok, true);
  assert.equal(d1.delayMs, 88);

  const d2 = await ClashicControlClient.testNodeDelay('JP-02');
  assert.equal(d2.ok, false);
  assert.equal(d2.delayMs, 0);

  // Verify default runtime secret (`clashic-mortis`) when YAML omits `secret:`,
  // and YAML `secret:` override when present
  const secBackend = new MemoryStorageBackend();
  const seenAuth = [];
  const secHttp = makeMockHttp({
    'http://127.0.0.1:9090/proxies': (req) => {
      seenAuth.push(req.headers['Authorization']);
      return { ok: true, response: { statusCode: 200, headers: {}, setCookies: [], body: utf8Encode('{"proxies":{}}') } };
    }
  });
  ClashicControlClient.configureAdapters(secBackend, secHttp);
  ClashicControlClient.parseAndImportPayload('proxies:\n  - name: n0\n    type: direct\nrules:\n  - MATCH,DIRECT\n', 'NoSecret');
  const defRes = await ClashicControlClient.fetchControllerProxies();
  assert.equal(defRes.ok, true);
  assert.equal(seenAuth[0], 'Bearer clashic-mortis');

  ClashicControlClient.parseAndImportPayload('secret: "test-secret-123" # controller\nproxies:\n  - name: n1\n    type: direct\nrules:\n  - MATCH,DIRECT\n', 'WithSecret');
  const secRes = await ClashicControlClient.fetchControllerProxies();
  assert.equal(secRes.ok, true);
  assert.equal(seenAuth[1], 'Bearer test-secret-123');
});


test('Dynamic Selector groups: Chinese/Emoji encodeURIComponent, PUT 204 success, 404/503 rollback', async () => {
  const groupMain = '主策略 🚀';
  const groupAlt = '备用分组';
  const nodeA = '节点 A 🇭🇰';
  const nodeB = '节点 B 🇺🇸';
  const encodedMain = encodeURIComponent(groupMain);
  const encodedNodeB = encodeURIComponent(nodeB);
  let putCount = 0;

  const mockPayload = {
    proxies: {
      GLOBAL: { type: 'Selector', now: groupMain, all: [groupMain, groupAlt, 'DIRECT'] },
      [groupMain]: { type: 'Selector', now: nodeA, all: [nodeA, nodeB, 'DIRECT'] },
      [groupAlt]: { type: 'Selector', now: 'DIRECT', all: ['DIRECT', nodeB] },
      [nodeA]: { type: 'Vless', history: [{ delay: 120 }] },
      [nodeB]: { type: 'AnyTLS', history: [{ delay: 85 }] },
      DIRECT: { type: 'Direct', history: [] }
    }
  };

  const http = makeMockHttp({
    'http://127.0.0.1:9090/proxies': {
      ok: true,
      response: { statusCode: 200, headers: {}, setCookies: [], body: utf8Encode(JSON.stringify(mockPayload)) }
    },
    [`http://127.0.0.1:9090/proxies/${encodedMain}`]: (req) => {
      putCount++;
      assert.equal(req.method, 'PUT');
      const parsed = JSON.parse(req.body);
      if (parsed.name === nodeB) {
        return { ok: true, response: { statusCode: 204, headers: {}, setCookies: [], body: new Uint8Array(0) } };
      }
      return { ok: true, response: { statusCode: 503, headers: {}, setCookies: [], body: utf8Encode('{"message":"unavailable"}') } };
    },
    [`http://127.0.0.1:9090/proxies/${encodeURIComponent('不存在组')}`]: {
      ok: true,
      response: { statusCode: 404, headers: {}, setCookies: [], body: utf8Encode('{"message":"Not Found"}') }
    },
    [`http://127.0.0.1:9090/proxies/${encodedNodeB}/delay?timeout=5000&url=${encodeURIComponent('http://www.gstatic.com/generate_204')}`]: {
      ok: true,
      response: { statusCode: 200, headers: {}, setCookies: [], body: utf8Encode('{"delay":88}') }
    }
  });

  ClashicControlClient.configureAdapters(new MemoryStorageBackend(), http);
  const fetched = await ClashicControlClient.fetchControllerProxies();
  assert.equal(fetched.ok, true);
  assert.equal(fetched.primaryGroup, groupMain);
  assert.equal(fetched.currentNode, nodeA);
  assert.equal(fetched.groups.filter((g) => g.type === 'Selector').length, 3);

  // HTTP 204 success updates selected node
  const selOk = await ClashicControlClient.selectControllerProxy(groupMain, nodeB);
  assert.equal(selOk.ok, true);
  assert.equal(selOk.selected, nodeB);
  assert.equal(putCount, 1);

  // HTTP 503 rolls back to nodeB
  const sel503 = await ClashicControlClient.selectControllerProxy(groupMain, nodeA);
  assert.equal(sel503.ok, false);
  assert.equal(sel503.selected, nodeB);

  // HTTP 404 rolls back
  const sel404 = await ClashicControlClient.selectControllerProxy('不存在组', nodeA);
  assert.equal(sel404.ok, false);
  assert.equal(sel404.selected, null);

  // Delay probe URL encoding
  const d = await ClashicControlClient.testNodeDelay(nodeB);
  assert.equal(d.ok, true);
  assert.equal(d.delayMs, 88);
});

test('fetchVersion parses host_version and falls back to version when omitted', async () => {
  const http = makeMockHttp({
    'http://127.0.0.1:9090/version': {
      ok: true,
      response: {
        statusCode: 200,
        headers: {},
        setCookies: [],
        body: utf8Encode(JSON.stringify({
          version: '1.19.34',
          host_version: '2.1.0-ohos',
          meta: true,
          snapshot_schema_version: 3,
          xhttp: true,
          components: { mutsumi: '1.0.0' }
        }))
      }
    }
  });
  ClashicControlClient.configureAdapters(new MemoryStorageBackend(), http);
  const v1 = await ClashicControlClient.fetchVersion('http://127.0.0.1:9090');
  assert.equal(v1.ok, true);
  assert.equal(v1.version, '1.19.34');
  assert.equal(v1.hostVersion, '2.1.0-ohos');
  assert.equal(v1.xhttpSupported, true);

  const httpFallback = makeMockHttp({
    'http://127.0.0.1:9090/version': {
      ok: true,
      response: {
        statusCode: 200,
        headers: {},
        setCookies: [],
        body: utf8Encode(JSON.stringify({ version: '1.18.0', meta: false }))
      }
    }
  });
  ClashicControlClient.configureAdapters(new MemoryStorageBackend(), httpFallback);
  const v2 = await ClashicControlClient.fetchVersion('http://127.0.0.1:9090');
  assert.equal(v2.ok, true);
  assert.equal(v2.hostVersion, '1.18.0');
});

test('fetchGroupDelay encodes group name/query and parses sorted delay entries', async () => {
  const expectedUrl = 'http://127.0.0.1:9090/group/%E9%A6%99%E6%B8%AF%20%E8%8A%82%E7%82%B9/delay?url=https%3A%2F%2Fwww.gstatic.com%2Fgenerate_204&timeout=3000&expected=204';
  const http = makeMockHttp({
    [expectedUrl]: {
      ok: true,
      response: {
        statusCode: 200,
        headers: {},
        setCookies: [],
        body: utf8Encode(JSON.stringify({ 'HK-B': 220, 'HK-A': 85, 'HK-Dead': 0 }))
      }
    }
  });
  ClashicControlClient.configureAdapters(new MemoryStorageBackend(), http);
  const res = await ClashicControlClient.fetchGroupDelay(
    '香港 节点',
    'https://www.gstatic.com/generate_204',
    3000,
    '204',
    'http://127.0.0.1:9090'
  );
  assert.equal(res.ok, true);
  assert.equal(http.seen[0].url, expectedUrl);
  assert.deepEqual(res.result.delays, [
    { node: 'HK-A', delayMs: 85 },
    { node: 'HK-B', delayMs: 220 },
    { node: 'HK-Dead', delayMs: 0 }
  ]);
});

test('connections API fetches snapshot, closes single encoded id, and clears all', async () => {
  const http = makeMockHttp({
    'http://127.0.0.1:9090/connections': (req) => {
      if (req.method === 'DELETE') {
        return { ok: true, response: { statusCode: 204, headers: {}, setCookies: [], body: new Uint8Array(0) } };
      }
      return {
        ok: true,
        response: {
          statusCode: 200,
          headers: {},
          setCookies: [],
          body: utf8Encode(JSON.stringify({
            uploadTotal: 1024,
            downloadTotal: 4096,
            connections: [{
              id: 'conn/a b',
              metadata: { host: 'example.com', destinationIP: '93.184.216.34', destinationPort: '443', network: 'tcp', type: 'HTTP' },
              chains: ['HK-A', 'Proxy'],
              rule: 'DomainSuffix',
              rulePayload: 'example.com',
              upload: 512,
              download: 2048,
              start: '2026-12-31T08:00:00Z'
            }]
          }))
        }
      };
    },
    'http://127.0.0.1:9090/connections/conn%2Fa%20b': (req) => {
      assert.equal(req.method, 'DELETE');
      return { ok: true, response: { statusCode: 204, headers: {}, setCookies: [], body: new Uint8Array(0) } };
    }
  });
  ClashicControlClient.configureAdapters(new MemoryStorageBackend(), http);
  const list = await ClashicControlClient.fetchConnections('http://127.0.0.1:9090');
  assert.equal(list.ok, true);
  assert.equal(list.snapshot.uploadTotal, 1024);
  assert.equal(list.snapshot.downloadTotal, 4096);
  assert.equal(list.snapshot.connections.length, 1);
  assert.equal(list.snapshot.connections[0].host, 'example.com');

  const closeOne = await ClashicControlClient.closeConnection('conn/a b', 'http://127.0.0.1:9090');
  assert.equal(closeOne.ok, true);
  assert.equal(closeOne.httpStatus, 204);

  const closeAll = await ClashicControlClient.closeAllConnections('http://127.0.0.1:9090');
  assert.equal(closeAll.ok, true);
  assert.equal(closeAll.httpStatus, 204);
});

test('fetchLogs parses NDJSON lines, truncates by maxLines, and handles empty window', async () => {
  const ndjson = [
    JSON.stringify({ level: 'warning', payload: 'line 1', time: '10:00:01' }),
    JSON.stringify({ level: 'warning', payload: 'line 2', time: '10:00:02' }),
    JSON.stringify({ level: 'warning', payload: 'line 3', time: '10:00:03' })
  ].join('\n');
  const http = makeMockHttp({
    'http://127.0.0.1:9090/logs?level=warning&format=structured': {
      ok: true,
      response: { statusCode: 200, headers: {}, setCookies: [], body: utf8Encode(ndjson) }
    },
    'http://127.0.0.1:9090/logs?level=error&format=structured': {
      ok: true,
      response: { statusCode: 200, headers: {}, setCookies: [], body: new Uint8Array(0) }
    }
  });
  ClashicControlClient.configureAdapters(new MemoryStorageBackend(), http);
  const res = await ClashicControlClient.fetchLogs('warning', 2, 2000, 'http://127.0.0.1:9090');
  assert.equal(res.ok, true);
  assert.equal(res.result.windowOnly, false);
  assert.equal(res.result.entries.length, 2);
  assert.equal(res.result.entries[0].payload, 'line 1');

  const empty = await ClashicControlClient.fetchLogs('error', 50, 2000, 'http://127.0.0.1:9090');
  assert.equal(empty.ok, true);
  assert.equal(empty.result.windowOnly, true);
  assert.equal(empty.result.entries.length, 0);
});

test('matchRule validates inputs locally with zero requests and parses match response', async () => {
  const http = makeMockHttp({
    'http://127.0.0.1:9090/rules/match': (req) => {
      assert.equal(req.method, 'POST');
      return {
        ok: true,
        response: {
          statusCode: 200,
          headers: {},
          setCookies: [],
          body: utf8Encode(JSON.stringify({
            mode: 'rule',
            matched: true,
            rule_type: 'DomainSuffix',
            rule_payload: 'google.com',
            adapter: 'Proxy',
            chain: ['Proxy', 'HK-A']
          }))
        }
      };
    }
  });
  ClashicControlClient.configureAdapters(new MemoryStorageBackend(), http);

  const badEmpty = await ClashicControlClient.matchRule({}, 'http://127.0.0.1:9090');
  assert.equal(badEmpty.ok, false);
  const badNet = await ClashicControlClient.matchRule({ host: 'a.com', network: 'icmp' }, 'http://127.0.0.1:9090');
  assert.equal(badNet.ok, false);
  const badPort = await ClashicControlClient.matchRule({ host: 'a.com', dstPort: 70000 }, 'http://127.0.0.1:9090');
  assert.equal(badPort.ok, false);
  assert.equal(http.seen.length, 0);

  const ok = await ClashicControlClient.matchRule({ host: 'www.google.com', dstPort: 443, network: 'tcp' }, 'http://127.0.0.1:9090');
  assert.equal(ok.ok, true);
  assert.equal(ok.result.matched, true);
  assert.deepEqual(ok.result.chain, ['Proxy', 'HK-A']);
});

test('updateGeoDatabases handles 204 success and forwards 500 error message', async () => {
  const httpOk = makeMockHttp({
    'http://127.0.0.1:9090/configs/geo': (req) => {
      assert.equal(req.method, 'POST');
      return { ok: true, response: { statusCode: 204, headers: {}, setCookies: [], body: new Uint8Array(0) } };
    }
  });
  ClashicControlClient.configureAdapters(new MemoryStorageBackend(), httpOk);
  const r1 = await ClashicControlClient.updateGeoDatabases('http://127.0.0.1:9090');
  assert.equal(r1.ok, true);
  assert.equal(r1.httpStatus, 204);

  const httpErr = makeMockHttp({
    'http://127.0.0.1:9090/configs/geo': {
      ok: true,
      response: {
        statusCode: 500,
        headers: {},
        setCookies: [],
        body: utf8Encode(JSON.stringify({ message: 'geo download failed' }))
      }
    }
  });
  ClashicControlClient.configureAdapters(new MemoryStorageBackend(), httpErr);
  const r2 = await ClashicControlClient.updateGeoDatabases('http://127.0.0.1:9090');
  assert.equal(r2.ok, false);
  assert.equal(r2.httpStatus, 500);
  assert.match(r2.error?.message ?? '', /geo download failed/);
});
