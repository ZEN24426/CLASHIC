/** Runtime provisioning for the pinned local GEOIP slot.
 *
 * This class owns ordering, size and digest checks only. It does not choose a
 * pin, authenticate upstream, or decide distribution rights. The native loader
 * still re-hashes and parses its own copy before any policy publication.
 * Every returned buffer is cleared here; adapters must copy, never retain. */

export type GeoProvisionResult = 'ready' | 'unavailable';

export interface GeoByteSource {
  /** Returns the exact body or throws. The caller owns and clears it. */
  download(url: string, expectedSize: number): Promise<Uint8Array>;
}
export interface GeoLocalSlot {
  /** Returns the fixed private slot bytes or throws. The caller clears them. */
  read(expectedSize: number): Promise<Uint8Array>;
  /** Atomically installs a complete, already verified copy. Must not retain it. */
  install(data: Uint8Array): Promise<void>;
}
export interface GeoSha256 {
  sha256(data: Uint8Array): Promise<Uint8Array>;
}

const MAX_BYTES = 32 * 1024 * 1024;

/** Opaque marker passed to an optional bundled source; it ignores the URL,
 * the same way every source ignores anything but the expected size. */
const BUNDLED_SOURCE_URL = 'https://app-bundled-rawfile/geoip.dat';

function same(a: Uint8Array, b: Uint8Array): boolean {
  if (!(a instanceof Uint8Array) || !(b instanceof Uint8Array) || a.length !== b.length) return false;
  let difference = 0;
  for (let i = 0; i < a.length; i++) difference |= a[i] ^ b[i];
  return difference === 0;
}

export class GeoDataProvisioner {
  private readonly size: number;
  private readonly digest: Uint8Array;
  private readonly urls: string[];
  private readonly source: GeoByteSource;
  private readonly slot: GeoLocalSlot;
  private readonly hasher: GeoSha256;
  private readonly bundled: GeoByteSource | undefined;
  private pending: Promise<GeoProvisionResult> | undefined;

  constructor(expectedSize: number, sha256: Uint8Array, urls: string[],
    source: GeoByteSource, slot: GeoLocalSlot, hasher: GeoSha256, bundled?: GeoByteSource) {
    if (!Number.isSafeInteger(expectedSize) || expectedSize < 1 || expectedSize > MAX_BYTES ||
      !(sha256 instanceof Uint8Array) || sha256.length !== 32 ||
      !Array.isArray(urls) || urls.length < 1 || urls.length > 4) throw new Error('geo unavailable');
    for (const url of urls) {
      if (typeof url !== 'string' || url.length < 10 || url.length > 512 || !url.startsWith('https://')) {
        throw new Error('geo unavailable');
      }
    }
    this.size = expectedSize;
    this.digest = new Uint8Array(sha256);
    this.urls = urls.slice();
    this.source = source;
    this.slot = slot;
    this.hasher = hasher;
    this.bundled = bundled;
  }

  /** Single-flight: concurrent callers share one verification/download run.
   * A completed run is not cached, so the next call re-verifies the slot. */
  ensure(): Promise<GeoProvisionResult> {
    if (this.pending !== undefined) return this.pending;
    const task = this.run();
    this.pending = task;
    const clear = (): void => { if (this.pending === task) this.pending = undefined; };
    void task.then(clear, clear);
    return task;
  }

  private async run(): Promise<GeoProvisionResult> {
    if (await this.verifyInstalled()) return 'ready';
    if (this.bundled !== undefined && await this.trySource(this.bundled, BUNDLED_SOURCE_URL)) return 'ready';
    for (const url of this.urls) {
      if (await this.trySource(this.source, url)) return 'ready';
    }
    return 'unavailable';
  }

  /** Local read and pin verification only. Safe to overlap with offline preflight. */
  async verifyInstalled(): Promise<boolean> {
    let bytes: Uint8Array | undefined;
    try { bytes = await this.slot.read(this.size); } catch (_) { return false; }
    if (!(bytes instanceof Uint8Array) || bytes.length !== this.size) {
      if (bytes instanceof Uint8Array) bytes.fill(0);
      return false;
    }
    let actual: Uint8Array | undefined;
    try { actual = await this.hasher.sha256(bytes); } catch (_) { actual = undefined; }
    const ok = actual instanceof Uint8Array && actual.length === 32 && same(actual, this.digest);
    if (actual instanceof Uint8Array) actual.fill(0);
    bytes.fill(0);
    return ok;
  }

  private async trySource(source: GeoByteSource, url: string): Promise<boolean> {
    let data: Uint8Array | undefined;
    let actual: Uint8Array | undefined;
    try {
      data = await source.download(url, this.size);
      if (!(data instanceof Uint8Array) || data.length !== this.size ||
        data.byteOffset !== 0 || data.byteLength !== data.buffer.byteLength) return false;
      actual = await this.hasher.sha256(data);
      if (!(actual instanceof Uint8Array) || actual.length !== 32 ||
        actual.buffer === data.buffer || !same(actual, this.digest)) return false;
      await this.slot.install(data);
      return true;
    } catch (_) {
      return false;
    } finally {
      if (actual instanceof Uint8Array) actual.fill(0);
      if (data instanceof Uint8Array) data.fill(0);
    }
  }
}
