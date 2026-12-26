import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { saveOutcomeKeepsProfileReady } from '../../entry/src/main/ets/vault/SaveReadiness.ts';

const PAGE_SOURCE = '../../entry/src/main/ets/pages/Index.ets';

function slice(start, end) {
  const source = readFileSync(new URL(PAGE_SOURCE, import.meta.url), 'utf8');
  const from = source.indexOf(start);
  assert.ok(from >= 0, `anchor missing: ${start}`);
  const to = source.indexOf(end, from);
  assert.ok(to > from, `anchor missing: ${end}`);
  return source.slice(from, to);
}

test('only a selection that fails before the lock keeps the displayed snapshot ready', () => {
  for (const status of ['cancelled', 'too-large', 'empty', 'invalid-content']) {
    assert.equal(saveOutcomeKeepsProfileReady(status), true, status);
  }
  for (const status of ['saved', 'unavailable', 'uncertain', 'key-missing', 'orphan', 'corrupt']) {
    assert.equal(saveOutcomeKeepsProfileReady(status), false, status);
  }
});

test('the keep set still fails before any lock is taken in the save workflow', () => {
  const source = readFileSync(new URL('../../entry/src/main/ets/vault/ConfigSaveWorkflow.ts', import.meta.url), 'utf8');
  const lockTaken = source.indexOf('lock.acquire()');
  assert.ok(lockTaken > 0, 'save workflow must take the lock');
  for (const status of ['cancelled', 'too-large', 'empty']) {
    const mapped = source.indexOf(`checked.status === '${status}'`);
    assert.ok(mapped > 0, `workflow must map ${status}`);
    assert.ok(mapped < lockTaken, `${status} must be decided before the lock, otherwise readiness cannot survive it`);
  }
  const rejectedContent = source.indexOf("checked.value.code === 0");
  assert.ok(rejectedContent > 0 && rejectedContent < lockTaken);
  // A commit can only start after the lock, so an uncertain outcome really may
  // have written and must never keep readiness.
  const commit = source.indexOf('commitStarted = true');
  assert.ok(commit > lockTaken);
  assert.equal(saveOutcomeKeepsProfileReady('uncertain'), false);
});

/** Extracts the multi-profile page methods the reload tests exercise and
 * builds a sandboxed Page class around a ProfileManager mock. */
function pageFixture(options = {}) {
  const methods = slice('  private ensureControlReady(', '  private async restoreProfiles(') +
    slice('  private async loadActiveForDisplay(', '  private async importConfigContent(') +
    slice('  private async loadRegionSettings(', '  private async updateRegionEnabled(') +
    slice('  private async updateRegionEnabled(', '  private async checkBytes(') +
    slice('  private async reloadSavedConfig(', '  private async inspectConfig(');
  const code = stripTypeScriptTypes(`class Page { ${methods} }`);
  const Page = new Function('NO_HEALTH_GROUP', 'getRegionPreferenceStore', 'invalidateFailedRegionPreferenceStore',
    'groupNodes', 'notifyRegionPreferences', 'ClashicControlClient', 'hilog', `${code}; return Page;`)(
    -1,
    options.region?.open ?? (() => { throw new Error('region settings already verified'); }),
    options.region?.invalidate ?? (() => {}),
    (_nodes, disabled) => disabled,
    async () => {},
    { isAvailable: () => false, hasConfiguredAdapters: () => true },
    { info() {}, warn() {}, error() {} });
  const events = [];
  const active = options.active ?? { id: 'p1', panelType: 'direct' };
  const page = Object.assign(new Page(), {
    pageActive: true, pageGeneration: 1, startupBusy: false, configBusy: false,
    regionSettingsReady: true, regionSettingsBusy: false, regionSignalToken: 0,
    regionSettingsStatus: '', currentNodes: [], disabledRegions: [], regionGroups: [],
    savedProfileReady: false, saveMayHaveCompleted: true, saveStatus: '待确认', configStatus: '',
    activePanelType: 'direct', healthGroup: -1, nodeCount: 0, groupCount: 0, ruleCount: 0,
    profileList: [], trafficMap: {}, profileListReady: false,
    profileManager: {
      listConfigs: options.listConfigs ?? (async () => { events.push('profile list'); return []; }),
      getTraffic: async () => undefined,
      getActiveConfig: async () => {
        events.push('active read');
        return typeof active === 'function' ? active() : active;
      },
      getContent: options.content ?? (async () => { events.push('content read'); return Uint8Array.of(1); })
    },
    configControlsAvailable() { return !this.configBusy && !this.startupBusy; },
    connectionSettingsEditable: () => options.connectionEditable ?? true,
    nodeWorkBusy: () => false,
    getUIContext: () => ({ getHostContext: () => ({ getApplicationContext: () => ({ filesDir: '/app' }) }) }),
    showSavedInspection(result) {
      events.push('inspect');
      this.result = result;
      this.savedProfileReady = !this.saveMayHaveCompleted;
    },
    checkBytes: options.check ?? (async bytes => ({ code: 7, counts: [bytes[0], 0, 0] })),
    resetNodeProfile() {}
  });
  return { page, events };
}

test('cancelling the file picker neither imports nor inspects and keeps the page ready', async () => {
  const code = stripTypeScriptTypes(`class Page { ${slice('  private async saveConfig(', '  private async saveProfile(')} }`);
  const Page = new Function('MAX_PROFILE_IMPORT_BYTES', 'ClashicControlClient', 'hilog', `${code}; return Page;`)(16 * 1024 * 1024, { isAvailable: () => false }, { info() {}, warn() {}, error() {} });
  const calls = [];
  let inspectionCancelled = false;
  const page = Object.assign(new Page(), {
    pageActive: true, pageGeneration: 1, configBusy: false, importSheetVisible: true,
    saveStatus: '', savedProfileReady: true,
    ensureControlReady() {},
    showImportFeedback(m) { this.saveStatus = m; },
    profileImportAvailable: () => true,
    profileManager: {},
    savedProfileInspection: { cancel() { inspectionCancelled = true; } },
    readFileBytes: async () => { calls.push('picker'); return undefined; },
    importConfigContent: async (...args) => { calls.push(['import', args]); },
    getUIContext: () => ({ getHostContext: () => ({}) })
  });
  await page.saveConfig();
  assert.deepEqual(calls, ['picker']);
  assert.equal(inspectionCancelled, true);
  assert.equal(page.importSheetVisible, false);
  assert.equal(page.saveStatus, '未选择文件，或文件为空。');
  assert.equal(page.savedProfileReady, true);
  assert.equal(page.configBusy, false);
});

test('an oversized picked file is rejected before any import', async () => {
  const code = stripTypeScriptTypes(`class Page { ${slice('  private async saveConfig(', '  private async saveProfile(')} }`);
  const MAX_PROFILE_IMPORT_BYTES = 16 * 1024 * 1024;
  const mockClient = { isAvailable: () => false };
  const Page = new Function('MAX_PROFILE_IMPORT_BYTES', 'ClashicControlClient', 'hilog', `${code}; return Page;`)(MAX_PROFILE_IMPORT_BYTES, mockClient, { info() {}, warn() {}, error() {} });
  const calls = [];
  const bytes = new Uint8Array(MAX_PROFILE_IMPORT_BYTES + 1).fill(7);
  const page = Object.assign(new Page(), {
    pageActive: true, pageGeneration: 1, configBusy: false, importSheetVisible: true,
    saveStatus: '', savedProfileReady: true,
    ensureControlReady() {},
    showImportFeedback(m) { this.saveStatus = m; },
    profileImportAvailable: () => true,
    profileManager: {},
    savedProfileInspection: { cancel() {} },
    readFileBytes: async () => bytes,
    importConfigContent: async (...args) => { calls.push(['import', args]); },
    getUIContext: () => ({ getHostContext: () => ({}) })
  });
  await page.saveConfig();
  assert.deepEqual(calls, []);
  assert.equal(page.saveStatus, '文件超过 16 MiB，未保存。');
  assert.equal(bytes.every(b => b === 0), true, 'rejected plaintext must be cleared');
  assert.equal(page.savedProfileReady, true);
  assert.equal(page.configBusy, false);
});

test('a valid picked file is handed to the profile import exactly once', async () => {
  const code = stripTypeScriptTypes(`class Page { ${slice('  private async saveConfig(', '  private async saveProfile(')} }`);
  const MAX_PROFILE_IMPORT_BYTES = 16 * 1024 * 1024;
  const mockClient = { isAvailable: () => false };
  const Page = new Function('MAX_PROFILE_IMPORT_BYTES', 'ClashicControlClient', 'hilog', `${code}; return Page;`)(MAX_PROFILE_IMPORT_BYTES, mockClient, { info() {}, warn() {}, error() {} });
  const imports = [];
  const bytes = Uint8Array.of(1, 2, 3);
  const page = Object.assign(new Page(), {
    pageActive: true, pageGeneration: 1, configBusy: false, importSheetVisible: true,
    saveStatus: '', savedProfileReady: true,
    ensureControlReady() {},
    showImportFeedback(m) { this.saveStatus = m; },
    profileImportAvailable: () => true,
    profileManager: {},
    savedProfileInspection: { cancel() {} },
    readFileBytes: async () => bytes,
    importConfigContent: async (...args) => { imports.push(args); },
    getUIContext: () => ({ getHostContext: () => ({}) })
  });
  await page.saveConfig();
  assert.equal(imports.length, 1);
  assert.equal(imports[0][0], bytes);
  assert.equal(imports[0][1], '');
  assert.equal(imports[0][2], 'file');
  assert.equal(imports[0][3], '本地配置');
  assert.equal(imports[0][4], undefined);
  assert.equal(page.configBusy, false);
});

test('a normal reload never resolves an uncertain save, while explicit adoption rechecks the active profile', async () => {
  let revision = 0;
  const { page } = pageFixture({
    content: async () => { revision++; return Uint8Array.of(revision); },
    check: async bytes => ({ code: 7, counts: [bytes[0], 0, 0] })
  });
  await page.reloadSavedConfig();
  assert.equal(page.saveMayHaveCompleted, true);
  assert.equal(page.savedProfileReady, false);
  assert.equal(page.result.counts[0], 1);
  await page.reloadSavedConfig(true);
  assert.equal(page.saveMayHaveCompleted, false);
  assert.equal(page.savedProfileReady, true);
  assert.equal(page.result.counts[0], 2, 'adoption must re-inspect the current snapshot');
  assert.equal(page.saveStatus, '已采用当前配置。');
  assert.equal(page.configBusy, false);
});

test('manual reload retries failed region settings before touching the profile registry', async () => {
  const failed = { async load() { events.push('failed region read'); throw new Error('not available yet'); } };
  const provisioned = { async load() { events.push('region available'); return ['jp']; } };
  const stores = [failed, provisioned];
  const { page, events } = pageFixture({
    region: {
      open: () => stores.shift(),
      invalidate: store => { assert.equal(store, failed); events.push('discard failed store'); }
    }
  });
  page.regionSettingsReady = false;
  page.saveMayHaveCompleted = false;
  await page.reloadSavedConfig();
  assert.deepEqual(events, ['failed region read', 'discard failed store']);
  assert.equal(page.regionSettingsReady, false);
  assert.equal(page.savedProfileReady, false);
  assert.equal(page.saveStatus, '暂无法读取地区设置，请稍后重试。');
  assert.equal(page.configBusy, false);

  await page.reloadSavedConfig();
  assert.deepEqual(events, ['failed region read', 'discard failed store',
    'region available', 'profile list', 'active read', 'content read', 'inspect']);
  assert.equal(page.regionSettingsReady, true);
  assert.equal(page.savedProfileReady, true);
  assert.deepEqual(page.disabledRegions, ['jp']);
  assert.equal(page.configBusy, false);
});

test('a pending region retry owns the busy gate and cannot restore a newer page', async () => {
  let finishRead, signalReading, openCount = 0;
  const readStarted = new Promise(resolve => { signalReading = resolve; });
  const read = new Promise(resolve => { finishRead = resolve; });
  const { page } = pageFixture({
    region: { open: () => { openCount++; return { load() { signalReading(); return read; } }; } }
  });
  page.regionSettingsReady = false;
  const pending = page.reloadSavedConfig(true);
  await readStarted;
  assert.equal(page.configBusy, true);
  await page.reloadSavedConfig(true);
  assert.equal(openCount, 1);
  page.pageGeneration++;
  finishRead(['jp']);
  await pending;
  assert.equal(page.configBusy, false);
  assert.equal(page.regionSettingsReady, false);
  assert.equal(page.saveMayHaveCompleted, true);
  assert.equal(page.saveStatus, '待确认');
  assert.equal(page.result, undefined);
});

test('region reload rereads authoritative settings after an uncertain preference write', async () => {
  const failed = { async setEnabled() { throw new Error('unknown write outcome'); } };
  const recreated = { async load() { return ['jp']; } };
  const invalidated = [];
  const { page } = pageFixture({
    region: { open: () => recreated, invalidate: store => invalidated.push(store) }
  });
  page.regionStore = failed;
  page.regionSettingsReady = true;
  page.disabledRegions = [];
  page.saveMayHaveCompleted = false;
  await page.updateRegionEnabled('jp', false);
  assert.equal(page.regionSettingsReady, false);
  assert.equal(page.regionSettingsBusy, false);
  assert.deepEqual(invalidated, [failed]);
  await page.reloadSavedConfig();
  assert.equal(page.regionStore, recreated);
  assert.equal(page.regionSettingsReady, true);
  assert.equal(page.savedProfileReady, true);
  assert.deepEqual(page.disabledRegions, ['jp']);
});

test('explicit adoption fails closed for invalid content, a missing active profile, blocked controls, and a stale page', async () => {
  const invalid = pageFixture({ check: async () => { throw new Error('invalid content'); } });
  await invalid.page.reloadSavedConfig(true);
  assert.equal(invalid.page.saveMayHaveCompleted, true);
  assert.equal(invalid.page.savedProfileReady, false);
  assert.equal(invalid.page.result, undefined);
  assert.equal(invalid.page.saveStatus, '暂无法载入已保存的配置。');
  assert.equal(invalid.page.configBusy, false);

  const unavailable = pageFixture({ active: () => undefined });
  await unavailable.page.reloadSavedConfig(true);
  assert.equal(unavailable.page.saveMayHaveCompleted, true);
  assert.equal(unavailable.page.savedProfileReady, false);
  assert.equal(unavailable.page.configStatus, '暂无可用配置。');
  assert.equal(unavailable.page.result, undefined);

  const blocked = pageFixture({ connectionEditable: false });
  await blocked.page.reloadSavedConfig(true);
  assert.equal(blocked.page.saveMayHaveCompleted, true);
  assert.equal(blocked.page.result, undefined);
  assert.equal(blocked.page.saveStatus, '待确认');

  let finishActive, signalActive;
  const activeStarted = new Promise(resolve => { signalActive = resolve; });
  const { page: stale } = pageFixture({
    active: () => { signalActive(); return new Promise(resolve => { finishActive = resolve; }); }
  });
  const pending = stale.reloadSavedConfig(true);
  await activeStarted;
  stale.pageGeneration++;
  finishActive(undefined);
  await pending;
  assert.equal(stale.saveMayHaveCompleted, true);
  assert.equal(stale.result, undefined);
  assert.equal(stale.saveStatus, '待确认');
  assert.equal(stale.configBusy, false);
});
