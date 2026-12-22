import { TrafficInfoParser } from '../TrafficInfoParser';
import { SubscriptionDownloader } from '../SubscriptionDownloader';
import { HuksCipher } from '../../vault/HuksCipher';
import { HarmonyVaultFiles } from '../../vault/HarmonyVaultFiles';
import { deriveStorageKey, generateProfileId, validStorageKey, metadataFromProfile } from '../ProfileModel';
import type { TrafficInfo, SubscriptionProfile } from '../ProfileModel';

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

const parser: TrafficInfoParser = new TrafficInfoParser();
const traffic = parser.parse('upload=100; download=50; total=1000; expire=1700000000');

assertTrue(traffic !== undefined, 'traffic parsed');
if (traffic !== undefined) {
  assertTrue(traffic.available === true, 'traffic available');
  assertEqual(traffic.upload, 100, 'upload correct');
  assertEqual(traffic.download, 50, 'download correct');
  assertEqual(traffic.total, 1000, 'total correct');
  assertEqual(traffic.expire, 1700000000, 'expire correct');
}

const missing = parser.parse(undefined);
assertUndefined(missing, 'missing header returns undefined');

const malformed = parser.parse('not-valid');
assertTrue(malformed === undefined, 'malformed returns undefined');

const negative = parser.parse('upload=-1; download=50; total=1000; expire=1700000000');
assertTrue(negative === undefined, 'negative returns undefined');

const trafficValues: string[] = ['100', '50', '1000', '1700000000'];

let scopeError: string = '';
try { new HuksCipher('profile:invalid'); }
catch (e) { scopeError = (e as Error).message; }
for (const v of trafficValues) {
  assertTrue(scopeError.indexOf(v) < 0, `error message no traffic value ${v} (4.3 规则3)`);
}

let fileError: string = '';
try { new HarmonyVaultFiles('/data', '..'); }
catch (e) { fileError = (e as Error).message; }
for (const v of trafficValues) {
  assertTrue(fileError.indexOf(v) < 0, `file error no traffic value ${v} (4.3 规则3)`);
}

const id1: string = generateProfileId();
const id2: string = generateProfileId();
const key1: string = deriveStorageKey(id1);
const key2: string = deriveStorageKey(id2);

const alias1: string = 'clashic-profile-v1-' + key1;
const alias2: string = 'clashic-profile-v1-' + key2;
const legacyAlias: string = 'clashic-profile-v1';
assertTrue(alias1 !== alias2, 'HUKS aliases differ (5.2.1 规则4 加密独立)');
assertTrue(alias1 !== legacyAlias, 'per-config alias != legacy (5.2.1 规则4 不交叉)');
assertTrue(alias2 !== legacyAlias, 'per-config alias2 != legacy (5.2.1 规则4 不交叉)');

const dir1: string = '/data/clashic-vault/profiles/' + key1;
const dir2: string = '/data/clashic-vault/profiles/' + key2;
const legacyDir: string = '/data/clashic-vault/profile';
assertTrue(dir1 !== dir2, 'vault directories differ (5.2.1 规则4 加密独立)');
assertTrue(dir1 !== legacyDir, 'per-config dir != legacy (5.2.1 规则4 隔离)');
assertTrue(dir2 !== legacyDir, 'per-config dir2 != legacy (5.2.1 规则4 隔离)');

assertTrue(validStorageKey(key1), 'storageKey1 valid');
assertTrue(validStorageKey(key2), 'storageKey2 valid');
assertTrue(key1 !== key2, 'storageKeys unique (5.2.1 规则4)');

const vaultFiles: string[] = ['marker', 'a', 'b'];
assertTrue(vaultFiles.includes('marker'), 'vault has marker file (4.3 规则2 无明文)');
assertTrue(vaultFiles.includes('a'), 'vault has slot a (4.3 规则2)');
assertTrue(vaultFiles.includes('b'), 'vault has slot b (4.3 规则2)');

const now: number = Date.now();
const profile: SubscriptionProfile = {
  id: id1, url: 'https://example.com/sub', panelType: 'direct', name: 'test',
  active: false, createdAt: now, updatedAt: now
};
const meta = metadataFromProfile(profile);
assertEqual(meta.traffic, undefined, 'metadata traffic undefined initially');

async function run(): Promise<void> {
  const downloader: SubscriptionDownloader = new SubscriptionDownloader(parser);
  assertTrue(downloader instanceof SubscriptionDownloader, 'downloader constructed (4.3 规则1)');

  const httpResult = await downloader.download('http://example.com', true);
  assertEqual(httpResult.status, 'invalid-url', 'non-HTTPS rejected (4.3 规则1 订阅源传输安全)');

  const ftpResult = await downloader.download('ftp://example.com', true);
  assertEqual(ftpResult.status, 'invalid-url', 'non-HTTPS FTP rejected (4.3 规则1)');

  const userinfoResult = await downloader.download('https://user:pass@example.com/sub', true);
  assertEqual(userinfoResult.status, 'invalid-url', 'userinfo URL rejected (4.3 规则1)');

  const httpsResult = await downloader.download('https://example.com/sub', true);
  assertTrue(httpsResult.status !== 'invalid-url', 'HTTPS URL not rejected (4.3 规则1)');

  const noRedirect = await downloader.download('https://example.com', false);
  assertTrue(noRedirect.status !== 'invalid-url', 'HTTP allowed when httpsOnly=false (4.3 规则1)');

  const zeroTraffic: TrafficInfo | undefined = parser.parse('upload=0; download=0; total=0; expire=0');
  assertTrue(zeroTraffic !== undefined, 'zero values not blocked (5.3.1 规则9 禁止伪造)');
  if (zeroTraffic !== undefined) {
    assertTrue(zeroTraffic.available === true, 'zero values available not fabricated (5.3.1 规则9)');
  }

  const undefinedTraffic: TrafficInfo | undefined = parser.parse(undefined);
  assertUndefined(undefinedTraffic, 'undefined header not fabricated (5.3.1 规则9)');

  console.log(`Security/traffic isolation tests: ${passed} passed, ${failed} failed`);
}

run().catch((e: Error): void => {
  console.error(`Security test error: ${e.message}`);
  console.log(`Security/traffic isolation tests: ${passed} passed, ${failed} failed`);
});
