import { setRegionEnabled } from './RegionGroups.ts';
import type { RegionId } from './RegionGroups.ts';

/** No node names, addresses, credentials, or raw profile are stored here. */
export interface RegionPreferenceBackend {
  read(): Promise<string | undefined>;
  write(value: string): Promise<void>;
}
interface StoredRegions { version: number; disabled: string[]; }
const MAX_STORED_LENGTH = 1024;
const MAX_REGIONS = 64;

export function parseStoredRegions(text: string): RegionId[] {
  if (typeof text !== 'string' || text.length === 0 || text.length > MAX_STORED_LENGTH) {
    throw new Error('region settings unavailable');
  }
  const raw = JSON.parse(text) as StoredRegions;
  if (!raw || typeof raw !== 'object' || Array.isArray(raw) ||
    Object.keys(raw).length !== 2 || raw.version !== 1 || !Array.isArray(raw.disabled) ||
    raw.disabled.length > MAX_REGIONS) throw new Error('region settings unavailable');
  const seen = new Set<string>();
  let disabled: RegionId[] = [];
  for (const value of raw.disabled) {
    if (typeof value !== 'string' || seen.has(value)) throw new Error('region settings unavailable');
    seen.add(value);
    // setRegionEnabled validates membership and yields canonical ordering.
    disabled = setRegionEnabled(disabled, value as RegionId, false);
  }
  // The app writes one canonical representation. Reject duplicated JSON keys,
  // reordered IDs or truncated/hand-edited alternatives instead of accepting
  // a later duplicate that could silently re-enable an earlier disabled group.
  if (text !== JSON.stringify({ version: 1, disabled })) throw new Error('region settings unavailable');
  return disabled;
}

/**
 * Single-writer asynchronous store. All operations through this instance are
 * serialized. A failed read or uncertain write poisons the instance: callers
 * must block routing/selection and explicitly report the settings error.
 * Does not protect against independent writers in another process.
 */
export class RegionPreferenceStore {
  private backend: RegionPreferenceBackend;
  private queue: Promise<void> = Promise.resolve();
  private loaded: boolean = false;
  private failed: boolean = false;
  private disabled: RegionId[] = [];

  constructor(backend: RegionPreferenceBackend) { this.backend = backend; }

  private enqueue<T>(operation: () => Promise<T>): Promise<T> {
    const result = this.queue.then(async (): Promise<T> => {
      if (this.failed) throw new Error('region settings unavailable');
      try { return await operation(); }
      catch (_) { this.failed = true; throw new Error('region settings unavailable'); }
    });
    this.queue = result.then((): void => {}, (): void => {});
    return result;
  }

  private async ensureLoaded(): Promise<void> {
    if (this.loaded) return;
    const raw = await this.backend.read();
    const disabled = raw === undefined ? [] : parseStoredRegions(raw);
    this.disabled = disabled;
    this.loaded = true;
  }

  /** Missing key is a fresh install; a malformed or unreadable key is an error. */
  load(): Promise<RegionId[]> {
    return this.enqueue(async (): Promise<RegionId[]> => {
      await this.ensureLoaded();
      return this.disabled.slice();
    });
  }

  /** Return the new disabled IDs only after the backend confirms its flush. */
  setEnabled(id: RegionId, enabled: boolean): Promise<RegionId[]> {
    return this.enqueue(async (): Promise<RegionId[]> => {
      await this.ensureLoaded();
      const next = setRegionEnabled(this.disabled, id, enabled);
      const encoded = JSON.stringify({ version: 1, disabled: next });
      if (encoded.length > MAX_STORED_LENGTH) throw new Error('region settings unavailable');
      await this.backend.write(encoded);
      this.disabled = next;
      return next.slice();
    });
  }
}


