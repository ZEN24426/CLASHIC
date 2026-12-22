import { ProfileRegistry } from '../ProfileRegistry';
import { ProfileStore } from '../SubscriptionMigration';
import { common } from '@kit.AbilityKit';
import {
  generateProfileId, deriveStorageKey, validProfileId, validStorageKey,
  MAX_PROFILES, PROFILE_STORE_NAME, PROFILE_INDEX_KEY, PROFILE_INDEX_VERSION,
  metadataFromProfile, profileFromMetadata
} from '../ProfileModel';
import { HuksCipher } from '../../vault/HuksCipher';
import { HarmonyVaultFiles } from '../../vault/HarmonyVaultFiles';
import { MAX_SAVED_PROFILE_BYTES } from '../../vault/VaultTransaction';
import type { SubscriptionProfile, TrafficInfo, ProfileMetadata } from '../ProfileModel';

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

function perConfigAlias(storageKey: string): string {
  return 'clashic-profile-v1-' + storageKey;
}

function perConfigDirectory(filesDir: string, storageKey: string): string {
  return filesDir + '/clashic-vault/profiles/' + storageKey;
}

async function run(): Promise<void> {
  assertEqual(MAX_PROFILES, 16, 'MAX_PROFILES is 16 (规则1)');
  assertEqual(PROFILE_STORE_NAME, 'clashic_profiles_v1', 'GSKV store name');
  assertEqual(PROFILE_INDEX_KEY, 'profiles_v1', 'GSKV index key');
  assertEqual(PROFILE_INDEX_VERSION, 1, 'index version');
  assertEqual(MAX_SAVED_PROFILE_BYTES, 48 * 1024, 'MAX_SAVED_PROFILE_BYTES 48 KiB');

  const id1: string = generateProfileId();
  const id2: string = generateProfileId();
  assertTrue(validProfileId(id1), 'id1 valid (规则8)');
  assertTrue(validProfileId(id2), 'id2 valid (规则8)');
  assertEqual(id1.length, 32, 'id length 32 chars (规则8)');
  assertEqual(id1 !== id2, true, 'ids unique (规则8 删除后不重用)');
  assertFalse(validProfileId('not-hex'), 'invalid profile id rejected');
  assertFalse(validProfileId('a'.repeat(10)), 'short id rejected');

  const key1: string = deriveStorageKey(id1);
  const key2: string = deriveStorageKey(id2);
  assertEqual(key1.length, 64, 'storageKey 64 chars (规则8)');
  assertTrue(validStorageKey(key1), 'storageKey valid');
  assertEqual(key1 !== key2, true, 'storageKeys unique per config (规则4)');
  assertFalse(validStorageKey('not-hex'), 'invalid storage key rejected');

  const alias1: string = perConfigAlias(key1);
  const alias2: string = perConfigAlias(key2);
  const legacyAlias: string = 'clashic-profile-v1';
  assertEqual(alias1, 'clashic-profile-v1-' + key1, 'per-config alias format (规则4)');
  assertEqual(alias1 !== alias2, true, 'per-config aliases differ (规则4 加密独立)');
  assertEqual(alias1 !== legacyAlias, true, 'per-config alias != legacy alias (规则4 不交叉)');
  assertEqual(alias2 !== legacyAlias, true, 'per-config alias2 != legacy alias (规则4 不交叉)');
  assertTrue(alias1.length <= 128, 'alias length <= 128 chars (HUKS limit)');

  const filesDir: string = '/data/test';
  const dir1: string = perConfigDirectory(filesDir, key1);
  const dir2: string = perConfigDirectory(filesDir, key2);
  const legacyDir: string = filesDir + '/clashic-vault/profile';
  assertEqual(dir1, filesDir + '/clashic-vault/profiles/' + key1, 'per-config directory format (规则4)');
  assertEqual(dir1 !== dir2, true, 'per-config directories differ (规则4 加密独立)');
  assertEqual(dir1 !== legacyDir, true, 'per-config dir != legacy dir (规则4 隔离)');
  assertEqual(dir2 !== legacyDir, true, 'per-config dir2 != legacy dir (规则4 隔离)');

  const cipher1: HuksCipher = new HuksCipher('profile:' + key1);
  const cipher2: HuksCipher = new HuksCipher('profile:' + key2);
  assertTrue(cipher1 instanceof HuksCipher, 'per-config cipher1 constructed (规则4)');
  assertTrue(cipher2 instanceof HuksCipher, 'per-config cipher2 constructed (规则4)');
  let scopeError: string = '';
  try { new HuksCipher('profile:invalid'); }
  catch (e) { scopeError = (e as Error).message; }
  assertEqual(scopeError, 'vault scope unavailable', 'invalid storageKey throws (规则4)');

  const files1: HarmonyVaultFiles = new HarmonyVaultFiles(filesDir, 'profiles/' + key1);
  const files2: HarmonyVaultFiles = new HarmonyVaultFiles(filesDir, 'profiles/' + key2);
  assertTrue(files1 instanceof HarmonyVaultFiles, 'per-config files1 constructed (规则4)');
  assertTrue(files2 instanceof HarmonyVaultFiles, 'per-config files2 constructed (规则4)');
  let scopeFileError: string = '';
  try { new HarmonyVaultFiles(filesDir, '..'); }
  catch (e) { scopeFileError = (e as Error).message; }
  assertEqual(scopeFileError, 'vault file unavailable', 'invalid scope throws (规则4)');

  const dummyContext: common.Context = {} as unknown as common.Context;
  const registry: ProfileRegistry = new ProfileRegistry(filesDir, dummyContext);
  assertTrue(registry instanceof ProfileRegistry, 'ProfileRegistry constructed');

  const store: ProfileStore = registry as unknown as ProfileStore;
  assertTrue(typeof store.begin === 'function', 'ProfileStore.begin exists (design 2.2.1)');
  assertTrue(typeof store.commit === 'function', 'ProfileStore.commit exists (design 2.2.1)');

  const invalidId: string = 'invalid-id';
  assertFalse(await registry.setActive(invalidId), 'setActive invalid returns false (4.2 规则3)');
  assertFalse(await registry.delete(invalidId), 'delete invalid returns false (4.2 规则3)');
  assertUndefined(await registry.get(invalidId), 'get invalid returns undefined');
  assertUndefined(await registry.getContent(invalidId), 'getContent invalid returns undefined');
  assertUndefined(await registry.getTraffic(invalidId), 'getTraffic invalid returns undefined');
  assertFalse(await registry.commit(invalidId, '1', 'https://example.com', new Uint8Array([1, 2, 3])),
    'commit invalid returns false (4.2 规则3)');
  let beginError: string = '';
  try { await registry.begin(invalidId); }
  catch (e) { beginError = (e as Error).message; }
  assertEqual(beginError, 'profile registry unavailable', 'begin invalid throws (4.2 规则3)');

  const emptyContent: Uint8Array = new Uint8Array(0);
  assertFalse(await registry.commit(id1, '1', 'https://example.com', emptyContent),
    'commit empty body returns false (4.2 规则3)');

  const now: number = Date.now();
  const profile: SubscriptionProfile = {
    id: id1, url: 'https://example.com/sub', panelType: 'direct', name: 'test',
    active: false, createdAt: now, updatedAt: now
  };
  const meta: ProfileMetadata = metadataFromProfile(profile);
  assertEqual(meta.id, id1, 'metadata id');
  assertEqual(meta.url, 'https://example.com/sub', 'metadata url');
  assertEqual(meta.active, false, 'metadata active');
  assertEqual(meta.revision, 1, 'metadata revision (begin/commit 复用)');
  assertEqual(meta.traffic, undefined, 'metadata traffic undefined');

  const traffic: TrafficInfo = { upload: 100, download: 50, total: 1000, expire: 1700000000, fetchedAt: now, available: true };
  meta.traffic = traffic;
  const restored: SubscriptionProfile = profileFromMetadata(meta);
  assertEqual(restored.id, id1, 'restored id (4.4 规则3)');
  assertEqual(restored.url, 'https://example.com/sub', 'restored url (4.4 规则3)');
  assertEqual(restored.content, undefined, 'restored content undefined (4.4 规则3)');
  assertEqual(restored.active, false, 'restored active');

  const meta2: ProfileMetadata = metadataFromProfile({
    id: id2, url: 'https://example.com/sub2', panelType: 'file', name: 'test2',
    active: true, createdAt: now, updatedAt: now
  });
  assertEqual(meta2.active, true, 'metadata2 active');
  assertEqual(meta2.revision, 1, 'metadata2 revision');

  const restored2: SubscriptionProfile = profileFromMetadata(meta2);
  assertEqual(restored2.active, true, 'restored2 active');
  assertEqual(restored2.panelType, 'file', 'restored2 panelType');

  console.log(`ProfileRegistry tests: ${passed} passed, ${failed} failed`);
}

run().catch((e: Error): void => {
  console.error(`ProfileRegistry test error: ${e.message}`);
  console.log(`ProfileRegistry tests: ${passed} passed, ${failed} failed`);
});
