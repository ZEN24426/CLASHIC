import { decodeResourcePlan } from './ResourcePlanBinary.ts';
export interface GeoRequest { kind: 'geoip' | 'geosite'; name: string; }
export interface ResourcePlan { resources?: unknown[]; geo?: GeoRequest; }

// This local slot is not a URL and is never populated from a subscription.
const LOCAL_SLOT = [99, 108, 97, 115, 104, 105, 99, 45, 108, 111, 99, 97, 108, 45, 103, 101, 111, 45, 118, 49];
const MAX_GEO_BYTES = 32 * 1024 * 1024;

export interface LocalGeoReader {
  // Transfers ownership of a bounded buffer; never receives a profile path.
  read(expectedSize: number): Promise<Uint8Array>;
}
export interface LocalGeoHasher {
  // Must be a trusted SHA-256 implementation and must not retain its input.
  sha256(data: Uint8Array): Promise<Uint8Array>;
}

function same(a: Uint8Array, b: Uint8Array): boolean {
  if (!(a instanceof Uint8Array) || !(b instanceof Uint8Array) || a.length !== b.length) return false;
  let difference = 0;
  for (let i = 0; i < a.length; i++) difference |= a[i] ^ b[i];
  return difference === 0;
}

/** Local GEOIP delivery in the VPN extension. The application supplies an
 * independently approved immutable pin and trusted reader and hasher. The
 * native loader verifies the delivered bytes again before publication. */
export class LocalGeoResource {
  private readonly slot: Uint8Array;
  private readonly digest: Uint8Array;
  private readonly size: number;

  constructor(expectedSize: number, sha256: Uint8Array) {
    if (!Number.isSafeInteger(expectedSize) || expectedSize < 1 || expectedSize > MAX_GEO_BYTES ||
      !(sha256 instanceof Uint8Array) || sha256.length !== 32) throw new Error('geo unavailable');
    this.slot = new Uint8Array(LOCAL_SLOT);
    this.digest = new Uint8Array(sha256);
    this.size = expectedSize;
  }

  /** Owns and clears the binary core plan, including on rejection. */
  plan(input: Uint8Array): ResourcePlan {
    const plan = decodeResourcePlan(input);
    if (!plan.needsGeo) return { resources: plan.resources };
    return { resources: plan.resources, geo: { location: this.slot.slice(), digest: this.digest.slice(), expectedSize: this.size } };
  }

  /** A cancelled or invalid read is cleared and never returned. Reader and
   * hasher must settle for cancellation to complete; no overlapping mutation of
   * the transferred buffers is allowed. Final native loading must independently
   * verify the same approved digest and parse the dataset. */
  async read(request: GeoRequest, reader: LocalGeoReader, hasher: LocalGeoHasher,
    cancelled: () => boolean): Promise<Uint8Array> {
    let source: Uint8Array | undefined;
    let data: Uint8Array | undefined;
    let calculated: Uint8Array | undefined;
    let delivered = false;
    const matchesPin = (): boolean => !!request && request.expectedSize === this.size &&
      same(request.location, this.slot) && same(request.digest, this.digest);
    try {
      if (!matchesPin() || cancelled()) throw new Error('geo unavailable');
      source = await reader.read(this.size);
      if (!(source instanceof Uint8Array) || source.length !== this.size || source.buffer === request.location.buffer ||
        source.buffer === request.digest.buffer || cancelled() || !matchesPin()) throw new Error('geo unavailable');
      // The reader transfers exclusive ownership. Reuse its full span, while
      // normalizing offset views to a standalone ArrayBuffer for native input.
      if (source.buffer instanceof ArrayBuffer && source.byteOffset === 0 && source.byteLength === source.buffer.byteLength) {
        data = source;
      } else {
        data = new Uint8Array(source);
        source.fill(0);
      }
      source = undefined;
      calculated = await hasher.sha256(data);
      if (!(calculated instanceof Uint8Array) || calculated.length !== 32 ||
        calculated.buffer === data.buffer || calculated.buffer === request.digest.buffer ||
        calculated.buffer === request.location.buffer || !same(calculated, this.digest) || cancelled() || !matchesPin()) {
        throw new Error('geo unavailable');
      }
      delivered = true;
      return data;
    } catch (_) {
      throw new Error('geo unavailable');
    } finally {
      if (source instanceof Uint8Array) source.fill(0);
      if (calculated instanceof Uint8Array && (!data || calculated.buffer !== data.buffer)) calculated.fill(0);
      if (!delivered && data instanceof Uint8Array) data.fill(0);
    }
  }
}
