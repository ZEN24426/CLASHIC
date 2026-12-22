import type { SaveLock } from '../vault/ConfigSaveWorkflow.ts';
import type { VaultResult } from '../vault/VaultTransaction.ts';

export interface SelectorEntry { group: string; selected: string; }
interface StoredSelectorEntry { profile: string; group: string; selected: string; }
export interface SelectorCodec { encode(value: string): Uint8Array; decode(value: Uint8Array): string; }
export interface SelectorVault { load(): Promise<VaultResult>; save(bytes: Uint8Array): Promise<VaultResult>; }
export type SelectorRead = { status: 'empty' | 'ready' | 'unavailable'; entries?: SelectorEntry[] };
export type SelectorWrite = 'saved' | 'invalid' | 'unavailable' | 'uncertain';

const MAX_BYTES = 48 * 1024;
const MAX_ENTRIES = 256;
const MAX_NAME_BYTES = 512;

/** A private, bounded journal. The cross-process lock must be shared by every
 * reader and writer, and the vault must authenticate and atomically commit.
 * The profile identifier must be derived by a trusted caller from the exact
 * saved snapshot; the journal does not establish that provenance. This is
 * intentionally more isolated than the upstream global name-keyed cache.
 * This journal never applies a choice to a running or candidate group. */
export class SelectorJournal {
  private lock: SaveLock;
  private vault: SelectorVault;
  private codec: SelectorCodec;
  constructor(lock: SaveLock, vault: SelectorVault, codec: SelectorCodec) {
    this.lock = lock; this.vault = vault; this.codec = codec;
  }

  private validName(value: string): boolean {
    if (typeof value !== 'string' || value.length === 0 || value.length > 512 || /[\u0000-\u001f\u007f-\u009f]/.test(value)) return false;
    let bytes: Uint8Array | undefined;
    try {
      bytes = this.codec.encode(value);
      return bytes instanceof Uint8Array && bytes.length > 0 && bytes.length <= MAX_NAME_BYTES && this.codec.decode(bytes) === value;
    } catch (_) { return false; }
    finally { if (bytes instanceof Uint8Array) bytes.fill(0); }
  }

  private validSelection(value: string): boolean {
    // Upstream stores an empty selection when an automatic group is unfixed.
    return value === '' || this.validName(value);
  }

  private validProfile(value: string): boolean { return typeof value === 'string' && /^[a-f0-9]{64}$/.test(value); }

  private encode(entries: StoredSelectorEntry[]): Uint8Array {
    if (!Array.isArray(entries) || entries.length > MAX_ENTRIES) throw new Error('selection unavailable');
    const ordered = entries.map((entry: StoredSelectorEntry): StoredSelectorEntry => {
      if (!entry || Object.keys(entry).length !== 3 || !this.validProfile(entry.profile) || !this.validName(entry.group) || !this.validSelection(entry.selected)) throw new Error('selection unavailable');
      return { profile: entry.profile, group: entry.group, selected: entry.selected };
    });
    ordered.sort((a: StoredSelectorEntry, b: StoredSelectorEntry): number => a.profile < b.profile ? -1 : a.profile > b.profile ? 1 : a.group < b.group ? -1 : a.group > b.group ? 1 : 0);
    for (let i = 1; i < ordered.length; i++) if (ordered[i - 1].profile === ordered[i].profile && ordered[i - 1].group === ordered[i].group) throw new Error('selection unavailable');
    const text = JSON.stringify({ version: 1, entries: ordered });
    let bytes: Uint8Array | undefined;
    try {
      bytes = this.codec.encode(text);
      if (!(bytes instanceof Uint8Array) || bytes.length === 0 || bytes.length > MAX_BYTES || this.codec.decode(bytes) !== text) throw new Error('selection unavailable');
      return bytes;
    } catch (_) {
      if (bytes instanceof Uint8Array) bytes.fill(0);
      throw new Error('selection unavailable');
    }
  }

  private decode(bytes: Uint8Array): StoredSelectorEntry[] {
    if (!(bytes instanceof Uint8Array) || bytes.length === 0 || bytes.length > MAX_BYTES) throw new Error('selection unavailable');
    const text = this.codec.decode(bytes);
    const parsed = JSON.parse(text) as { version: number; entries: StoredSelectorEntry[] };
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed) || Object.keys(parsed).length !== 2 || parsed.version !== 1) throw new Error('selection unavailable');
    let check: Uint8Array | undefined;
    try {
      check = this.encode(parsed.entries);
      if (check.length !== bytes.length || !check.every((value: number, i: number): boolean => value === bytes[i])) throw new Error('selection unavailable');
      return parsed.entries.map((entry: StoredSelectorEntry): StoredSelectorEntry => ({ profile: entry.profile, group: entry.group, selected: entry.selected }));
    } finally { if (check !== undefined) check.fill(0); }
  }

  async read(profile: string): Promise<SelectorRead> {
    if (!this.validProfile(profile)) return { status: 'unavailable' };
    let held = false; let result: SelectorRead = { status: 'unavailable' }; let data: Uint8Array | undefined;
    try {
      held = await this.lock.acquire();
      if (!held) return result;
      const loaded = await this.vault.load(); data = loaded.data;
      if (loaded.status === 'empty') result = { status: 'empty' };
      else if (loaded.status === 'ready' && data instanceof Uint8Array) result = { status: 'ready', entries: this.decode(data)
        .filter((entry: StoredSelectorEntry): boolean => entry.profile === profile)
        .map((entry: StoredSelectorEntry): SelectorEntry => ({ group: entry.group, selected: entry.selected })) };
    } catch (_) { result = { status: 'unavailable' }; }
    finally {
      if (data !== undefined) data.fill(0);
      if (held) { try { if (!await this.lock.release()) result = { status: 'unavailable' }; } catch (_) { result = { status: 'unavailable' }; } }
    }
    return result;
  }

  /** Atomic read-modify-write of one group, under the same cross-process lock.
   * Invalid/corrupt prior data never becomes an empty journal. A failed write
   * may have committed and is reported as uncertain. */
  async set(profile: string, group: string, selected: string): Promise<SelectorWrite> {
    if (!this.validProfile(profile) || !this.validName(group) || !this.validSelection(selected)) return 'invalid';
    let held = false; let commit = false; let outcome: SelectorWrite = 'unavailable';
    let old: Uint8Array | undefined; let next: Uint8Array | undefined;
    try {
      held = await this.lock.acquire();
      if (!held) return outcome;
      const prior = await this.vault.load(); old = prior.data;
      let entries: StoredSelectorEntry[];
      if (prior.status === 'empty') entries = [];
      else if (prior.status === 'ready' && old instanceof Uint8Array) entries = this.decode(old);
      else throw new Error('selection unavailable');
      const index = entries.findIndex((entry: StoredSelectorEntry): boolean => entry.profile === profile && entry.group === group);
      if (index < 0) entries.push({ profile, group, selected }); else entries[index] = { profile, group, selected };
      next = this.encode(entries);
      commit = true;
      outcome = (await this.vault.save(next)).status === 'saved' ? 'saved' : 'uncertain';
    } catch (_) { outcome = commit ? 'uncertain' : 'unavailable'; }
    finally {
      if (old !== undefined) old.fill(0); if (next !== undefined) next.fill(0);
      if (held) { try { if (!await this.lock.release()) outcome = commit ? 'uncertain' : 'unavailable'; } catch (_) { outcome = commit ? 'uncertain' : 'unavailable'; } }
    }
    return outcome;
  }
}
