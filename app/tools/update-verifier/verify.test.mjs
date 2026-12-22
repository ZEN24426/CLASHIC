import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHash, generateKeyPairSync, sign } from 'node:crypto';
import { verifyCandidate } from './verify.mjs';
import { stage, settle, recover } from './transaction-model.mjs';

const { publicKey, privateKey } = generateKeyPairSync('ed25519');
const bytes = Buffer.from('test-only package, never executable');
const now = Date.parse('2026-11-18T12:00:00.000Z');
const config = { publicKey, trustedOrigins: ['https://updates.example.test'], abi: 'arm64-v8a', bridgeVersion: 1, installedVersion: '1.2.3', api: 26, highestSequence: 12 };
const base = { schema: 1, platform: 'harmonyos-native', abi: 'arm64-v8a', bridgeVersion: 1, version: '1.2.4', sequence: 13, minApi: 26, maxApi: 28,
  url: 'https://updates.example.test/releases/core.bin', size: bytes.length,
  sha256: createHash('sha256').update(bytes).digest('hex'),
  issuedAt: '2026-11-18T00:00:00.000Z', expiresAt: '2026-11-19T00:00:00.000Z' };
function candidate(changes = {}) {
  const manifest = { ...base, ...changes };
  const manifestBytes = Buffer.from(JSON.stringify(manifest));
  return { manifestBytes, signature: sign(null, manifestBytes, privateKey), packageBytes: bytes,
    finalUrl: manifest.url, config, now };
}

test('accepts an authenticated compatible newer candidate', () => {
  assert.deepEqual(verifyCandidate(candidate()), { version: '1.2.4', sequence: 13, abi: 'arm64-v8a', sha256: base.sha256 });
});

test('rejects modified signed bytes and untrusted signing keys', () => {
  const original = candidate();
  const modified = Buffer.from(original.manifestBytes);
  modified[0] ^= 1;
  assert.throws(() => verifyCandidate({ ...original, manifestBytes: modified }), /signature/);
  const other = generateKeyPairSync('ed25519');
  assert.throws(() => verifyCandidate({ ...original, config: { ...config, publicKey: other.publicKey } }), /signature/);
});

test('rejects changed contents, size and malformed digest', () => {
  assert.throws(() => verifyCandidate({ ...candidate(), packageBytes: Buffer.from('x') }), /size/);
  const altered = Buffer.from(bytes); altered[0] ^= 1;
  assert.throws(() => verifyCandidate({ ...candidate(), packageBytes: altered }), /digest mismatch/);
  assert.throws(() => verifyCandidate(candidate({ sha256: 'abcd' })), /invalid digest/);
});

test('requires signed HTTPS source and checks the final URL', () => {
  assert.throws(() => verifyCandidate(candidate({ url: 'https://evil.example/core' })), /untrusted/);
  assert.throws(() => verifyCandidate(candidate({ url: 'http://updates.example.test/core' })), /unsafe/);
  assert.throws(() => verifyCandidate({ ...candidate(), finalUrl: 'https://updates.example.test/other' }), /differs/);
  assert.throws(() => verifyCandidate({ ...candidate(), finalUrl: 'https://evil.example/core' }), /untrusted/);
});

test('rejects incompatible platform, ABI, bridge and non-increasing versions', () => {
  for (const change of [{ platform: 'android' }, { abi: 'x86_64' }, { bridgeVersion: 2 },
    { version: '1.2.3' }, { version: '1.2.2' }, { version: '1.2.4-beta' }]) {
    assert.throws(() => verifyCandidate(candidate(change)));
  }
});

test('rejects expired, future, malformed, and unexpected metadata', () => {
  for (const change of [{ expiresAt: '2026-11-18T12:00:00.000Z' },
    { issuedAt: '2026-11-18T13:00:00.000Z' }, { issuedAt: 'invalid' }, { extra: 'field' }]) {
    assert.throws(() => verifyCandidate(candidate(change)));
  }
});

test('rejects signed duplicate keys and non-canonical JSON encodings', () => {
  const input = candidate();
  const canonical = input.manifestBytes.toString('utf8');
  const encodings = [
    canonical.replace('"schema":1', '"schema":1,"schema":1'),
    canonical.replace('"schema":1', '"schema" :1'),
    '\ufeff' + canonical,
    canonical.replace('"schema":1', '"schema":1.0'),
  ];
  for (const text of encodings) {
    const manifestBytes = Buffer.from(text);
    assert.throws(() => verifyCandidate({ ...input, manifestBytes,
      signature: sign(null, manifestBytes, privateKey) }), /manifest/);
  }
});

test('requires compatible signed API bounds and a strictly increasing trusted sequence', () => {
  for (const change of [{ minApi: 27 }, { maxApi: 25 }, { minApi: 27, maxApi: 26 },
    { minApi: 0 }, { minApi: 26.5 }, { sequence: 12 }, { sequence: 11 },
    { sequence: Number.MAX_SAFE_INTEGER + 1 }]) {
    assert.throws(() => verifyCandidate(candidate(change)));
  }
  assert.throws(() => verifyCandidate({ ...candidate(), config: { ...config, highestSequence: undefined } }), /configuration/);
});

test('failed verification does not change supplied package bytes', () => {
  const input = candidate({ version: '1.2.3' });
  const before = Buffer.from(input.packageBytes);
  assert.throws(() => verifyCandidate(input));
  assert.deepEqual(input.packageBytes, before);
});

test('transaction model promotes only after health success', () => {
  const initial = { active: { version: '1.2.3' }, pending: null, highestSequence: 12 };
  const pending = stage(initial, candidate());
  assert.equal(initial.pending, null);
  assert.equal(pending.active.version, '1.2.3');
  assert.equal(pending.pending.version, '1.2.4');
  assert.equal(pending.highestSequence, 13);
  const active = settle(pending, true);
  assert.equal(active.active.version, '1.2.4');
  assert.equal(active.pending, null);
  assert.equal(active.highestSequence, 13);
});

test('failure and interrupted trial restore previous active version without lowering high-water mark', () => {
  const initial = { active: { version: '1.2.3' }, pending: null, highestSequence: 12 };
  const pending = stage(initial, candidate());
  for (const after of [settle(pending, false), recover(pending)]) {
    assert.equal(after.active.version, '1.2.3');
    assert.equal(after.pending, null);
    assert.equal(after.highestSequence, 13);
    assert.throws(() => stage(after, candidate()), /high-water mark/);
  }
  assert.throws(() => stage(pending, candidate()), /busy/);
});
