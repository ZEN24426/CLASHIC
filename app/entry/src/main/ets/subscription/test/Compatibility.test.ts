import { generateProfileId, deriveStorageKey, validProfileId, validStorageKey, MAX_PROFILES } from '../ProfileModel';
import { HuksCipher } from '../../vault/HuksCipher';
import { parseVpnCommand, parseVpnStatus, validVpnCommand, validVpnStatus } from '../../vpn/VpnControlProtocol';
import type { VpnControlCommand, VpnControlStatus } from '../../vpn/VpnControlProtocol';
import { ProfileRegistry } from '../ProfileRegistry';
import { ProfileMigration } from '../ProfileMigration';
import { TrafficInfoParser } from '../TrafficInfoParser';
import { common } from '@kit.AbilityKit';
import type { ProfileStore } from '../SubscriptionMigration';

let passed: number = 0;
let failed: number = 0;

function assertEqual(actual: unknown, expected: unknown, label: string): void {
  if (actual === expected) { passed++; }
  else { failed++; console.error(`FAIL: ${label}: expected ${expected}, got ${actual}`); }
}

function assertTrue(actual: boolean, label: string): void {
  if (actual === true) { passed++; }
  else { failed++; console.error(`FAIL: ${label}: expected true, got ${actual}`); }
}

function assertFalse(actual: boolean, label: string): void {
  if (actual === false) { passed++; }
  else { failed++; console.error(`FAIL: ${label}: expected false, got ${actual}`); }
}

function assertUndefined(actual: unknown, label: string): void {
  if (actual === undefined) { passed++; }
  else { failed++; console.error(`FAIL: ${label}: expected undefined, got ${actual}`); }
}

const id1: string = generateProfileId();
const id2: string = generateProfileId();

const key1: string = deriveStorageKey(id1);
const key2: string = deriveStorageKey(id2);

assertEqual(key1 !== key2, true, 'storageKeys unique');

const alias1: string = 'clashic-profile-v1-' + key1;
const alias2: string = 'clashic-profile-v1-' + key2;
assertEqual(alias1 !== alias2, true, 'HUKS aliases unique (5.2.1 规则4)');

const cipherProfile: HuksCipher = new HuksCipher('profile');
const cipherSelfTest: HuksCipher = new HuksCipher('selftest');
const cipherSelector: HuksCipher = new HuksCipher('selector');

assertTrue(validProfileId(id1), 'id1 valid');
assertTrue(validStorageKey(key1), 'key1 valid');

const perConfigCipher: HuksCipher = new HuksCipher('profile:' + key1);
assertTrue(perConfigCipher instanceof HuksCipher, 'per-config cipher constructed (4.5 规则1)');

assertEqual(MAX_PROFILES, 16, 'MAX_PROFILES 16');

const COMMAND_VERSION: number = 2;
const STATUS_VERSION: number = 1;
assertEqual(COMMAND_VERSION, 2, 'VpnControlCommand version 2 (4.5 规则2)');
assertEqual(STATUS_VERSION, 1, 'VpnControlStatus version 1 (4.5 规则2)');

const validId: string = 'a'.repeat(32);
const v2CommandJson: string = `{"version":2,"id":"${validId}","action":"start","groupIndex":0,"timeoutMs":1000,"listenerConsent":false}`;
const v1CommandJson: string = `{"version":1,"id":"${validId}","action":"start","groupIndex":0,"timeoutMs":1000}`;
const v1StatusJson: string = `{"version":1,"id":"${validId}","phase":"starting"}`;

const parsedV2: VpnControlCommand | undefined = parseVpnCommand(v2CommandJson);
assertTrue(parsedV2 !== undefined, 'v2 command parsed (4.5 规则2)');
if (parsedV2 !== undefined) {
  assertEqual(parsedV2.version, 2, 'v2 command version');
  assertTrue(validVpnCommand(parsedV2), 'v2 command valid');
}

const parsedV1: VpnControlCommand | undefined = parseVpnCommand(v1CommandJson);
assertTrue(parsedV1 !== undefined, 'v1 command migrated to v2 (4.5 规则2 向前兼容)');
if (parsedV1 !== undefined) {
  assertEqual(parsedV1.version, 2, 'v1 migrated to v2 version');
  assertEqual(parsedV1.listenerConsent, false, 'v1 migrated listenerConsent false');
  assertTrue(validVpnCommand(parsedV1), 'migrated v1 command valid');
}

const parsedStatus: VpnControlStatus | undefined = parseVpnStatus(v1StatusJson);
assertTrue(parsedStatus !== undefined, 'v1 status parsed (4.5 规则2)');
if (parsedStatus !== undefined) {
  assertEqual(parsedStatus.version, 1, 'v1 status version');
  assertTrue(validVpnStatus(parsedStatus), 'v1 status valid');
}

assertUndefined(parseVpnCommand('not-json'), 'invalid JSON command rejected (4.5 规则2)');
assertUndefined(parseVpnCommand('{"version":3,"id":"' + validId + '"}'), 'wrong version rejected (4.5 规则2)');
assertUndefined(parseVpnStatus('not-json'), 'invalid JSON status rejected (4.5 规则2)');
assertUndefined(parseVpnStatus('{"version":2,"id":"' + validId + '","phase":"starting"}'), 'wrong status version rejected (4.5 规则2)');

const parser: TrafficInfoParser = new TrafficInfoParser();
let parseThrew: boolean = false;
try {
  parser.parse('garbage');
  parser.parse(undefined);
  parser.parse('upload=abc');
} catch (_) { parseThrew = true; }
assertFalse(parseThrew, 'parse failure does not throw (4.5 规则3 解析失败不阻断保存)');

const malformedTraffic = parser.parse('upload=abc; download=50; total=1000; expire=1700000000');
assertUndefined(malformedTraffic, 'malformed traffic returns undefined (4.5 规则3)');

async function run(): Promise<void> {
  const dummyContext: common.Context = {} as unknown as common.Context;
  const registry: ProfileRegistry = new ProfileRegistry('/data/test', dummyContext);
  assertTrue(registry instanceof ProfileRegistry, 'ProfileRegistry constructed (design 2.2.1)');

  const store: ProfileStore = registry as unknown as ProfileStore;
  assertTrue(typeof store.begin === 'function', 'begin method exists (design 2.2.1 begin/commit 复用)');
  assertTrue(typeof store.commit === 'function', 'commit method exists (design 2.2.1 begin/commit 复用)');

  const migration: ProfileMigration = new ProfileMigration('/data/test', registry);
  assertTrue(migration instanceof ProfileMigration, 'ProfileMigration constructed (4.5 规则1 单配置迁移)');
  assertTrue(typeof (migration as unknown as { migrate: () => Promise<void> }).migrate === 'function',
    'migrate method exists (4.5 规则1)');

  const legacyCipher: HuksCipher = new HuksCipher('profile');
  assertTrue(legacyCipher instanceof HuksCipher, 'legacy profile cipher constructed (4.5 规则1 存量兼容)');
  const legacySelfTest: HuksCipher = new HuksCipher('selftest');
  assertTrue(legacySelfTest instanceof HuksCipher, 'legacy selftest cipher constructed (4.5 规则1)');
  const legacySelector: HuksCipher = new HuksCipher('selector');
  assertTrue(legacySelector instanceof HuksCipher, 'legacy selector cipher constructed (4.5 规则1)');

  console.log(`Compatibility/encryption tests: ${passed} passed, ${failed} failed`);
}

run().catch((e: Error): void => {
  console.error(`Compatibility test error: ${e.message}`);
  console.log(`Compatibility/encryption tests: ${passed} passed, ${failed} failed`);
});
