// Host-side reference only. This is not an updater or a HarmonyOS loader.
import { createHash, timingSafeEqual, verify } from 'node:crypto';

const FIELDS = ['schema', 'platform', 'abi', 'bridgeVersion', 'version', 'sequence',
  'minApi', 'maxApi', 'url', 'size', 'sha256', 'issuedAt', 'expiresAt'];
const MAX_MANIFEST_BYTES = 16384;
const MAX_PACKAGE_BYTES = 128 * 1024 * 1024;

function requireCondition(condition, reason) {
  if (!condition) throw new Error(reason);
}

function versionParts(version) {
  requireCondition(typeof version === 'string' && /^(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})$/.test(version), 'invalid stable version');
  return version.split('.').map(Number);
}

function isNewer(candidate, installed) {
  const a = versionParts(candidate);
  const b = versionParts(installed);
  for (let i = 0; i < 3; i++) {
    if (a[i] !== b[i]) return a[i] > b[i];
  }
  return false;
}

function urlFor(value, trustedOrigins) {
  requireCondition(typeof value === 'string', 'invalid URL');
  let url;
  try { url = new URL(value); } catch { throw new Error('invalid URL'); }
  requireCondition(url.protocol === 'https:' && !url.username && !url.password && !url.hash, 'unsafe URL');
  requireCondition(trustedOrigins.includes(url.origin), 'untrusted origin');
  return url.href;
}

/**
 * Verify already obtained bytes against an application-pinned Ed25519 key.
 * No filesystem/network operations, installation, or code execution occur here.
 * The caller must supply the final response URL after redirects, not only the
 * initial request URL. Configuration is trusted application-owned data.
 */
export function verifyCandidate({ manifestBytes, signature, packageBytes, finalUrl, config, now = Date.now() }) {
  requireCondition(Buffer.isBuffer(manifestBytes) && manifestBytes.length > 0 && manifestBytes.length <= MAX_MANIFEST_BYTES, 'invalid manifest size');
  requireCondition(Buffer.isBuffer(signature) && signature.length === 64, 'invalid signature size');
  requireCondition(Buffer.isBuffer(packageBytes) && packageBytes.length > 0 && packageBytes.length <= MAX_PACKAGE_BYTES, 'invalid package size');
  requireCondition(config && Array.isArray(config.trustedOrigins) && config.trustedOrigins.length > 0 &&
    config.publicKey?.asymmetricKeyType === 'ed25519' && typeof config.abi === 'string' && config.abi.length > 0 &&
    Number.isSafeInteger(config.bridgeVersion) && config.bridgeVersion > 0 &&
    Number.isSafeInteger(config.api) && config.api > 0 &&
    Number.isSafeInteger(config.highestSequence) && config.highestSequence >= 0, 'missing pinned configuration');
  requireCondition(verify(null, manifestBytes, config.publicKey, signature), 'signature verification failed');

  let manifest;
  let manifestText;
  try {
    manifestText = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(manifestBytes);
    manifest = JSON.parse(manifestText);
  }
  catch { throw new Error('invalid manifest'); }
  requireCondition(manifest && typeof manifest === 'object' && !Array.isArray(manifest), 'invalid manifest');
  // A single serialization prevents duplicate-key and cross-parser ambiguity.
  // This is deliberately narrower than general JSON and is part of schema 1.
  const keys = Object.keys(manifest);
  requireCondition(keys.length === FIELDS.length && FIELDS.every((field, i) => keys[i] === field), 'unexpected manifest fields');
  requireCondition(JSON.stringify(manifest) === manifestText, 'non-canonical manifest');
  requireCondition(manifest.schema === 1 && manifest.platform === 'harmonyos-native', 'unsupported platform or schema');
  requireCondition(manifest.abi === config.abi && manifest.bridgeVersion === config.bridgeVersion, 'incompatible ABI or bridge');
  requireCondition(Number.isSafeInteger(manifest.minApi) && Number.isSafeInteger(manifest.maxApi) &&
    manifest.minApi > 0 && manifest.minApi <= manifest.maxApi &&
    manifest.minApi <= config.api && config.api <= manifest.maxApi, 'incompatible API range');
  requireCondition(Number.isSafeInteger(manifest.sequence) && manifest.sequence > config.highestSequence,
    'sequence is not newer than trusted high-water mark');
  requireCondition(isNewer(manifest.version, config.installedVersion), 'version is not newer');
  const signedUrl = urlFor(manifest.url, config.trustedOrigins);
  requireCondition(urlFor(finalUrl, config.trustedOrigins) === signedUrl, 'final URL differs from signed URL');
  requireCondition(Number.isSafeInteger(manifest.size) && manifest.size === packageBytes.length, 'size mismatch');
  requireCondition(typeof manifest.sha256 === 'string' && /^[0-9a-f]{64}$/.test(manifest.sha256), 'invalid digest');
  const expected = Buffer.from(manifest.sha256, 'hex');
  const actual = createHash('sha256').update(packageBytes).digest();
  requireCondition(timingSafeEqual(expected, actual), 'digest mismatch');
  const strictUtc = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/;
  requireCondition(typeof manifest.issuedAt === 'string' && strictUtc.test(manifest.issuedAt) &&
    typeof manifest.expiresAt === 'string' && strictUtc.test(manifest.expiresAt), 'invalid validity interval');
  const issued = Date.parse(manifest.issuedAt);
  const expires = Date.parse(manifest.expiresAt);
  requireCondition(Number.isFinite(now) && Number.isFinite(issued) && Number.isFinite(expires) &&
    new Date(issued).toISOString() === manifest.issuedAt && new Date(expires).toISOString() === manifest.expiresAt &&
    issued <= now && now < expires && issued < expires, 'manifest outside validity interval');
  return { version: manifest.version, sequence: manifest.sequence, abi: manifest.abi, sha256: manifest.sha256 };
}
