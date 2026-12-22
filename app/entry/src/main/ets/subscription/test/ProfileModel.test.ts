import { generateProfileId, deriveStorageKey, validProfileId, validStorageKey, MAX_PROFILES } from '../ProfileModel';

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

const id1: string = generateProfileId();
const id2: string = generateProfileId();

assertTrue(validProfileId(id1), 'generated id1 valid');
assertTrue(validProfileId(id2), 'generated id2 valid');
assertEqual(id1.length, 32, 'id length 32');
assertEqual(id1 !== id2, true, 'ids unique');

const key: string = deriveStorageKey(id1);
assertTrue(validStorageKey(key), 'storageKey valid');
assertEqual(key.length, 64, 'storageKey length 64');

assertEqual(key !== deriveStorageKey(id2), true, 'storageKeys unique');

assertEqual(MAX_PROFILES, 16, 'MAX_PROFILES is 16');

assertFalse(validProfileId('not-hex'), 'invalid profile id');
assertFalse(validStorageKey('not-hex'), 'invalid storage key');

console.log(`ProfileModel tests: ${passed} passed, ${failed} failed`);
