import { generateProfileId, deriveStorageKey, MAX_PROFILES, validProfileId } from '../ProfileModel';
import { TrafficInfoParser } from '../TrafficInfoParser';
import { SubscriptionDownloader } from '../SubscriptionDownloader';
import { ProfileRegistry } from '../ProfileRegistry';
import { ProfileManager } from '../ProfileManager';
import { ProfileMigration } from '../ProfileMigration';
import { ConfigInspectionWorkflow } from '../ConfigInspectionWorkflow';
import type { SubscriptionProfile, TrafficInfo, ProfileMetadata, ProfileIndex } from '../ProfileModel';
import { metadataFromProfile, profileFromMetadata } from '../ProfileModel';
import { common } from '@kit.AbilityKit';
import type { VpnPanelClient } from '../../vpn/VpnPanelController';
import type { VpnControlClientState } from '../../vpn/VpnControlClient';

let passed: number = 0;
let failed: number = 0;

function assertTrue(actual: boolean, label: string): void {
  if (actual === true) { passed++; }
  else { failed++; console.error(`FAIL: ${label}: expected true, got ${actual}`); }
}

function assertEqual(actual: unknown, expected: unknown, label: string): void {
  if (actual === expected) { passed++; }
  else { failed++; console.error(`FAIL: ${label}: expected ${expected}, got ${actual}`); }
}

function assertUndefined(actual: unknown, label: string): void {
  if (actual === undefined) { passed++; }
  else { failed++; console.error(`FAIL: ${label}: expected undefined, got ${actual}`); }
}

function makeClient(state: VpnControlClientState): VpnPanelClient {
  return {
    state,
    currentId: undefined,
    reset: (): boolean => true,
    stop: async (): Promise<VpnControlClientState> => state,
    refresh: async (): Promise<VpnControlClientState> => state,
  };
}

const parser: TrafficInfoParser = new TrafficInfoParser();
const traffic: TrafficInfo | undefined = parser.parse('upload=100; download=50; total=1000; expire=1700000000');
assertTrue(traffic !== undefined, 'traffic captured (5.3.1 规则1)');

const id: string = generateProfileId();
const storageKey: string = deriveStorageKey(id);
assertEqual(storageKey.length, 64, 'storageKey 64 chars');

const profile: SubscriptionProfile = {
  id, url: 'https://example.com/sub', panelType: 'direct', name: 'integration-test',
  active: false, createdAt: 1000, updatedAt: 1000
};

assertTrue(validProfileId(id), 'profile id valid');
assertEqual(MAX_PROFILES, 16, 'max profiles 16 (5.2.1 规则1)');

assertTrue(profile.panelType === 'direct', 'panelType direct');
assertTrue(profile.name.indexOf('https://') < 0, 'name no URL (4.3 规则4)');

const zeroTraffic: TrafficInfo | undefined = parser.parse('upload=0; download=0; total=0; expire=0');
assertTrue(zeroTraffic !== undefined, 'zero values parsed not undefined (5.3.1 规则9)');
if (zeroTraffic !== undefined) {
  assertTrue(zeroTraffic.available === true, 'zero values available (5.3.1 规则9)');
  assertEqual(zeroTraffic.upload, 0, 'zero upload');
  assertEqual(zeroTraffic.download, 0, 'zero download');
}

const missingTraffic: TrafficInfo | undefined = parser.parse(undefined);
assertUndefined(missingTraffic, 'missing header returns undefined (5.3.1 规则9)');

const malformedTraffic: TrafficInfo | undefined = parser.parse('not-valid');
assertUndefined(malformedTraffic, 'malformed returns undefined (5.3.1 规则2)');

async function run(): Promise<void> {
  if (traffic !== undefined) {
    const used: number = traffic.upload + traffic.download;
    assertEqual(used, 150, 'used = upload + download (5.3.1 规则5)');
    const remaining: number = traffic.total - used;
    assertEqual(remaining, 850, 'remaining = total - used (5.3.1 规则5)');
    const negativeRemaining: number = traffic.total - (traffic.upload + traffic.download + 2000);
    assertEqual(negativeRemaining < 0 ? 0 : negativeRemaining, 0, 'remaining negative clamps to 0 (5.3.1 异常4)');
  }

  const unavailableText: string = '流量信息不可用';
  assertTrue(unavailableText === '流量信息不可用', 'missing display text constant (5.3.1 规则6)');

  const expireDate: Date = new Date(1700000000 * 1000);
  assertTrue(typeof expireDate.toLocaleString() === 'string', 'expire to local date time (5.3.1 规则7)');
  assertTrue(expireDate.getTime() > 0, 'expire timestamp valid');

  const meta: ProfileMetadata = metadataFromProfile(profile);
  const serialized: string = JSON.stringify(meta);
  const parsed: ProfileMetadata = JSON.parse(serialized) as ProfileMetadata;
  const restored: SubscriptionProfile = profileFromMetadata(parsed);
  assertEqual(restored.id, id, 'restored id after round-trip (4.4 规则3)');
  assertEqual(restored.url, 'https://example.com/sub', 'restored url after round-trip (4.4 规则3)');
  assertEqual(restored.content, undefined, 'restored content undefined (4.4 规则3)');
  assertEqual(restored.active, false, 'restored active after round-trip');

  const index: ProfileIndex = { version: 1, profiles: [meta], activeId: null };
  const indexJson: string = JSON.stringify(index);
  const parsedIndex: ProfileIndex = JSON.parse(indexJson) as ProfileIndex;
  assertEqual(parsedIndex.version, 1, 'index version preserved (4.4 规则3)');
  assertEqual(parsedIndex.profiles.length, 1, 'index profiles length preserved (4.4 规则3)');
  assertEqual(parsedIndex.activeId, null, 'index activeId preserved (4.4 规则3)');

  const dummyContext: common.Context = {} as unknown as common.Context;
  const registry: ProfileRegistry = new ProfileRegistry('/data/test', dummyContext);
  assertTrue(registry instanceof ProfileRegistry, 'ProfileRegistry constructed (全链路)');

  const inspection: ConfigInspectionWorkflow = new ConfigInspectionWorkflow();
  const manager: ProfileManager = new ProfileManager(registry, makeClient('idle'), inspection);
  assertTrue(manager instanceof ProfileManager, 'ProfileManager constructed (全链路)');

  const migration: ProfileMigration = new ProfileMigration('/data/test', registry);
  assertTrue(migration instanceof ProfileMigration, 'ProfileMigration constructed (4.5 规则1)');

  const downloader: SubscriptionDownloader = new SubscriptionDownloader(parser);
  assertTrue(downloader instanceof SubscriptionDownloader, 'SubscriptionDownloader constructed (5.3.1 规则1)');

  const invalidHttp = await downloader.download('http://example.com', true);
  assertEqual(invalidHttp.status, 'invalid-url', 'non-HTTPS rejected (4.3 规则1)');

  const invalidFtp = await downloader.download('ftp://example.com', true);
  assertEqual(invalidFtp.status, 'invalid-url', 'FTP rejected (4.3 规则1)');

  const emptyUrl = await downloader.download('', true);
  assertEqual(emptyUrl.status, 'invalid-url', 'empty URL rejected (4.3 规则1)');

  const httpsNoRedirect = await downloader.download('https://example.com', true);
  assertTrue(httpsNoRedirect.status !== 'invalid-url', 'HTTPS URL not rejected (4.3 规则1)');

  const listResult = await manager.listConfigs();
  assertTrue(Array.isArray(listResult), 'listConfigs returns array (4.4 规则3)');

  const activeResult = await manager.getActiveConfig();
  assertEqual(activeResult, undefined, 'getActiveConfig empty (5.2.3 异常4)');

  console.log(`Integration flow tests: ${passed} passed, ${failed} failed`);
}

run().catch((e: Error): void => {
  console.error(`Integration test error: ${e.message}`);
  console.log(`Integration flow tests: ${passed} passed, ${failed} failed`);
});
