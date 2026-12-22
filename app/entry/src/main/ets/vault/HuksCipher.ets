import { huks } from '@kit.UniversalKeystoreKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';

export type VaultKind = 'marker' | 'payload';

// Until larger HUKS operations are validated, reject instead of truncating.
const MAX_PLAINTEXT: number = 48 * 1024 + 4;
const HEADER_SIZE: number = 4;
const NONCE_SIZE: number = 12;
const TAG_SIZE: number = 16;
const ENVELOPE_OVERHEAD: number = HEADER_SIZE + NONCE_SIZE + TAG_SIZE;

function aadFor(kind: VaultKind): Uint8Array {
  let value: string;
  if (kind === 'marker') value = 'ClashicVault/v1/marker';
  else if (kind === 'payload') value = 'ClashicVault/v1/payload';
  else throw new Error('vault operation unavailable');
  const bytes = new Uint8Array(value.length);
  for (let i = 0; i < value.length; i++) bytes[i] = value.charCodeAt(i);
  return bytes;
}

function validPlainLength(kind: VaultKind, size: number): boolean {
  if (!Number.isSafeInteger(size)) return false;
  return kind === 'marker' ? size === 5 : kind === 'payload' && size >= 4 && size <= MAX_PLAINTEXT;
}

function cryptProperties(purpose: huks.HuksKeyPurpose, nonce: Uint8Array, aad: Uint8Array,
  tag?: Uint8Array): huks.HuksParam[] {
  const props: huks.HuksParam[] = [
    { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
    { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
    { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: purpose },
    { tag: huks.HuksTag.HUKS_TAG_PADDING, value: huks.HuksKeyPadding.HUKS_PADDING_NONE },
    { tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE, value: huks.HuksCipherMode.HUKS_MODE_GCM },
    { tag: huks.HuksTag.HUKS_TAG_NONCE, value: nonce },
    { tag: huks.HuksTag.HUKS_TAG_ASSOCIATED_DATA, value: aad }
  ];
  if (tag !== undefined) props.push({ tag: huks.HuksTag.HUKS_TAG_AE_TAG, value: tag });
  return props;
}

const STORAGE_KEY_PATTERN: RegExp = /^[a-f0-9]{64}$/;

function aliasForScope(scope: string): string {
  if (scope === 'profile') return 'clashic-profile-v1';
  if (scope === 'selftest') return 'clashic-profile-selftest-v1';
  if (scope === 'selector') return 'clashic-selector-v1';
  if (scope === 'readme') return 'clashic-readme-v1';
  if (scope.startsWith('profile:')) {
    const storageKey = scope.slice('profile:'.length);
    if (!STORAGE_KEY_PATTERN.test(storageKey)) throw new Error('vault scope unavailable');
    return 'clashic-profile-v1-' + storageKey;
  }
  throw new Error('vault scope unavailable');
}

/** Isolated synthetic probe only. The HUKS key is never exported. The caller
 * owns returned plaintext and must clear it. GCM does not prevent rollback. */
export class HuksCipher {
  private alias: string;
  constructor(scope: string) {
    this.alias = aliasForScope(scope);
  }
  async hasKey(): Promise<boolean> {
    try { return await huks.hasKeyItem(this.alias, { properties: [] }); }
    catch (_) { throw new Error('vault key unavailable'); }
  }

  async createKey(): Promise<void> {
    const options: huks.HuksOptions = { properties: [
      { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
      { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
      { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT |
        huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT },
      { tag: huks.HuksTag.HUKS_TAG_KEY_OVERRIDE, value: false }
    ] };
    try { await huks.generateKeyItem(this.alias, options); }
    catch (_) { throw new Error('vault key creation failed'); }
  }

  async seal(kind: VaultKind, plain: Uint8Array): Promise<Uint8Array> {
    if (!validPlainLength(kind, plain.length)) throw new Error('vault input unavailable');
    let handle: number | undefined = undefined;
    let finished: boolean = false;
    let nonce: Uint8Array | undefined = undefined;
    let aad: Uint8Array | undefined = undefined;
    let encrypted: Uint8Array | undefined = undefined;
    try {
      nonce = cryptoFramework.createRandom().generateRandomSync(NONCE_SIZE).data;
      if (nonce.length !== NONCE_SIZE) throw new Error('nonce unavailable');
      aad = aadFor(kind);
      const options: huks.HuksOptions = {
        properties: cryptProperties(huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT, nonce, aad),
        inData: plain
      };
      handle = (await huks.initSession(this.alias, options)).handle;
      const result = await huks.finishSession(handle, options);
      finished = true;
      encrypted = result.outData;
      if (encrypted === undefined || encrypted.length !== plain.length + TAG_SIZE) throw new Error('invalid output');
      const envelope = new Uint8Array(HEADER_SIZE + NONCE_SIZE + encrypted.length);
      envelope.set([0x48, 0x56, 0x4c, 0x01], 0);
      envelope.set(nonce, HEADER_SIZE);
      envelope.set(encrypted, HEADER_SIZE + NONCE_SIZE);
      return envelope;
    } catch (_) {
      throw new Error('vault encryption failed');
    } finally {
      if (handle !== undefined && !finished) { try { await huks.abortSession(handle, { properties: [] }); } catch (_) {} }
      if (nonce !== undefined) nonce.fill(0);
      if (aad !== undefined) aad.fill(0);
      if (encrypted !== undefined) encrypted.fill(0);
    }
  }

  async open(kind: VaultKind, sealed: Uint8Array): Promise<Uint8Array> {
    const plaintextSize = sealed.length - ENVELOPE_OVERHEAD;
    if (!validPlainLength(kind, plaintextSize) || sealed[0] !== 0x48 || sealed[1] !== 0x56 ||
      sealed[2] !== 0x4c || sealed[3] !== 0x01) throw new Error('vault data unavailable');
    let handle: number | undefined = undefined;
    let finished: boolean = false;
    let output: Uint8Array | undefined = undefined;
    let transferred: boolean = false;
    const nonce = sealed.slice(HEADER_SIZE, HEADER_SIZE + NONCE_SIZE);
    const encrypted = sealed.slice(HEADER_SIZE + NONCE_SIZE, sealed.length - TAG_SIZE);
    const tag = sealed.slice(sealed.length - TAG_SIZE);
    const aad = aadFor(kind);
    try {
      const options: huks.HuksOptions = {
        properties: cryptProperties(huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT, nonce, aad, tag),
        inData: encrypted
      };
      handle = (await huks.initSession(this.alias, options)).handle;
      const result = await huks.finishSession(handle, options);
      finished = true;
      output = result.outData;
      if (output === undefined || output.length !== plaintextSize) throw new Error('invalid output');
      transferred = true;
      return output;
    } catch (_) {
      throw new Error('vault decryption failed');
    } finally {
      if (handle !== undefined && !finished) { try { await huks.abortSession(handle, { properties: [] }); } catch (_) {} }
      nonce.fill(0);
      encrypted.fill(0);
      tag.fill(0);
      aad.fill(0);
      if (output !== undefined && !transferred) output.fill(0);
    }
  }
}
