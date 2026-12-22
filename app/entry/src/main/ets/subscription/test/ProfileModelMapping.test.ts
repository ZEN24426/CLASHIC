import { generateProfileId, deriveStorageKey, metadataFromProfile, profileFromMetadata } from '../ProfileModel';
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

const id: string = generateProfileId();
const storageKey: string = deriveStorageKey(id);

const profile: SubscriptionProfile = {
  id, url: 'https://example.com/sub', panelType: 'direct', name: 'test',
  active: false, createdAt: 1000, updatedAt: 1000
};

const meta: ProfileMetadata = metadataFromProfile(profile);
assertEqual(meta.id, id, 'metadata id');
assertEqual(meta.url, 'https://example.com/sub', 'metadata url');
assertEqual(meta.active, false, 'metadata active');
assertEqual(meta.revision, 1, 'metadata revision');

const traffic: TrafficInfo = { upload: 10, download: 20, total: 1000, expire: 1700000000, fetchedAt: 1000, available: true };
meta.traffic = traffic;

const restored: SubscriptionProfile = profileFromMetadata(meta);
assertEqual(restored.id, id, 'restored id');
assertEqual(restored.url, 'https://example.com/sub', 'restored url');
assertEqual(restored.content, undefined, 'restored content undefined');

assertTrue(storageKey.length === 64, 'storageKey 64 chars');

console.log(`ProfileModel mapping tests: ${passed} passed, ${failed} failed`);
