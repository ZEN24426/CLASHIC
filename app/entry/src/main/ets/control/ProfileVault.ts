import {
  MAX_PROFILE_BYTES,
  makeError,
  utf8Decode,
  utf8Encode
} from './types.ts';
import type {
  ControlError,
  CorePaths,
  ProfileMetadata,
  StorageBackend,
  TrafficInfo
} from './types.ts';

export class MemoryStorageBackend implements StorageBackend {
  private readonly entries: Map<string, Uint8Array> = new Map();
  private activeCoreConfig: Uint8Array | null = null;
  public failNextWrite: boolean = false;

  writeAtomic(key: string, data: Uint8Array): ControlError | null {
    if (this.failNextWrite) {
      this.failNextWrite = false;
      return makeError('STORAGE_WRITE_INJECTED_FAIL', 'Injected storage write failure', key);
    }
    this.entries.set(key, new Uint8Array(data));
    return null;
  }

  read(key: string): Uint8Array | null {
    const val = this.entries.get(key);
    return val ? new Uint8Array(val) : null;
  }

  delete(key: string): ControlError | null {
    this.entries.delete(key);
    return null;
  }

  listKeys(prefix: string): string[] {
    const out: string[] = [];
    for (const k of this.entries.keys()) {
      if (!prefix || k.startsWith(prefix)) out.push(k);
    }
    return out;
  }

  contains(key: string): boolean {
    return this.entries.has(key);
  }

  writeActiveCoreConfig(data: Uint8Array): ControlError | null {
    this.activeCoreConfig = new Uint8Array(data);
    return null;
  }

  readActiveCoreConfig(): Uint8Array | null {
    return this.activeCoreConfig ? new Uint8Array(this.activeCoreConfig) : null;
  }

  getCorePaths(): CorePaths {
    return {
      activeConfigPath: '/memory/clashic-core/config.yaml',
      coreHomeDir: '/memory/clashic-core',
      vaultDir: '/memory/clashic_vault'
    };
  }
}

interface PersistedIndex {
  activeProfileId: string | null;
  profiles: ProfileMetadata[];
}

export interface CoreNormalizeResult {
  yaml: string;
  removedProxies: number;
}

/**
 * Pass-through kept for compatibility.
 * Unsupported nodes/rules are handled natively by mutsumi's Lenient parser mode.
 */
export function normalizeCoreYamlForMutsumi(yaml: string): CoreNormalizeResult {
  return { yaml, removedProxies: 0 };
}

export class ProfileVault {
  static readonly DEFAULT_MAX_PROFILE_BYTES: number = MAX_PROFILE_BYTES;
  private static readonly INDEX_KEY: string = 'vault_index.json';

  private readonly backend: StorageBackend;
  private readonly maxProfileBytes: number;
  private readonly metadataMap: Map<string, ProfileMetadata> = new Map();
  private orderedIds: string[] = [];
  private _activeProfileId: string | null = null;

  constructor(backend: StorageBackend, maxProfileBytes: number = MAX_PROFILE_BYTES) {
    this.backend = backend;
    this.maxProfileBytes = maxProfileBytes;
    this.loadIndex();
  }

  get activeProfileId(): string | null { return this._activeProfileId; }

  private contentKey(profileId: string): string {
    return `profile_${profileId}.yaml`;
  }

  public refreshActiveCoreMirror(): { removed: number; xhttpMatches: number; byteLen: number } {
    const id = this._activeProfileId;
    if (!id || !this.backend.writeActiveCoreConfig) return { removed: 0, xhttpMatches: 0, byteLen: 0 };
    const content = this.readProfile(id);
    if (!content) return { removed: 0, xhttpMatches: 0, byteLen: 0 };
    const raw = utf8Decode(content);
    // Diagnostic count only (surfaced as xhttpHits in ClashicVpnAbility logs): it never
    // blocks or rewrites nodes. v2.0.0 kernels advertise this capability via the
    // boolean "xhttp" field of GET /version (see KernelVersionDto.xhttpSupported).
    const xhttpMatches = (raw.match(/xhttp|splithttp/gi) ?? []).length;
    this.backend.writeActiveCoreConfig(content);
    return { removed: 0, xhttpMatches, byteLen: content.length };
  }

  public reloadIndex(): void {
    this.loadIndex();
  }

  private loadIndex(): void {
    const raw = this.backend.read(ProfileVault.INDEX_KEY);
    if (!raw || raw.length === 0) return;
    try {
      const parsed = JSON.parse(utf8Decode(raw)) as PersistedIndex;
      if (parsed && Array.isArray(parsed.profiles)) {
        this.metadataMap.clear();
        this.orderedIds = [];
        for (const m of parsed.profiles) {
          if (m && typeof m.id === 'string' && m.id.length > 0) {
            this.metadataMap.set(m.id, m);
            this.orderedIds.push(m.id);
          }
        }
        this._activeProfileId = typeof parsed.activeProfileId === 'string' ? parsed.activeProfileId : null;
      }
    } catch (_) { /* start with empty index if corrupt */ }
  }

  private persistIndex(): void {
    const payload: PersistedIndex = {
      activeProfileId: this._activeProfileId,
      profiles: this.listProfiles()
    };
    this.backend.writeAtomic(ProfileVault.INDEX_KEY, utf8Encode(JSON.stringify(payload)));
  }

  getCorePaths(): CorePaths {
    if (this.backend.getCorePaths) {
      return this.backend.getCorePaths();
    }
    return { activeConfigPath: '', coreHomeDir: '', vaultDir: '' };
  }

  private mirrorToActiveCore(content: Uint8Array): ControlError | null {
    if (!this.backend.writeActiveCoreConfig) return null;
    return this.backend.writeActiveCoreConfig(content);
  }

  saveProfile(
    id: string,
    name: string,
    content: Uint8Array,
    opts?: {
      sourceUrl?: string;
      sourceKind?: string;
      panelType?: string;
      updatedAtMs?: number;
      traffic?: TrafficInfo | null;
      setAsActive?: boolean;
    }
  ): { ok: boolean; error?: ControlError } {
    if (!id) return { ok: false, error: makeError('VAULT_EMPTY_ID', 'Profile id cannot be empty') };
    if (!content || content.length === 0) {
      return { ok: false, error: makeError('VAULT_EMPTY_CONTENT', 'Profile content cannot be empty', id) };
    }
    if (content.length > this.maxProfileBytes) {
      return {
        ok: false,
        error: makeError('VAULT_SIZE_EXCEEDED', 'Profile exceeds 16 MiB limit', `size=${content.length}, max=${this.maxProfileBytes}`)
      };
    }
    const writeErr = this.backend.writeAtomic(this.contentKey(id), content);
    if (writeErr) return { ok: false, error: writeErr };

    const existing = this.metadataMap.get(id);
    const meta: ProfileMetadata = {
      id,
      name,
      sourceUrl: opts?.sourceUrl ?? existing?.sourceUrl ?? '',
      sourceKind: opts?.sourceKind ?? existing?.sourceKind ?? 'local',
      panelType: opts?.panelType ?? existing?.panelType ?? '',
      updatedAtMs: opts?.updatedAtMs ?? Date.now(),
      revision: existing ? existing.revision + 1 : 1,
      byteSize: content.length,
      traffic: opts?.traffic !== undefined ? opts.traffic : (existing?.traffic ?? null)
    };
    if (!existing) this.orderedIds.push(id);
    this.metadataMap.set(id, meta);

    if (opts?.setAsActive || this._activeProfileId === null || this._activeProfileId === id) {
      this._activeProfileId = id;
      this.mirrorToActiveCore(content);
    }
    this.persistIndex();
    return { ok: true };
  }

  acceptRefresh(
    id: string,
    expectedSourceUrl: string | undefined,
    expectedRevision: number | undefined
  ): ControlError | null {
    const meta = this.metadataMap.get(id);
    if (!meta) {
      return makeError('SUB_REFRESH_STALE_ABORTED', 'Profile was deleted while refresh was in flight; write aborted', id);
    }
    if (expectedSourceUrl !== undefined && meta.sourceUrl !== expectedSourceUrl) {
      return makeError('SUB_REFRESH_STALE_ABORTED', 'Profile source URL changed while refresh was in flight; write aborted', `id=${id}`);
    }
    if (expectedRevision !== undefined && meta.revision !== expectedRevision) {
      return makeError('SUB_REFRESH_STALE_ABORTED', 'Profile revision changed while refresh was in flight; write aborted', `id=${id}`);
    }
    return null;
  }

  readProfile(id: string): Uint8Array | null {
    return this.backend.read(this.contentKey(id));
  }

  readProfileString(id: string): string | null {
    const bytes = this.readProfile(id);
    return bytes ? utf8Decode(bytes) : null;
  }

  getMetadata(id: string): ProfileMetadata | undefined {
    return this.metadataMap.get(id);
  }

  listProfiles(): ProfileMetadata[] {
    const out: ProfileMetadata[] = [];
    for (const id of this.orderedIds) {
      const m = this.metadataMap.get(id);
      if (m) out.push(m);
    }
    return out;
  }

  setActive(id: string): { ok: boolean; error?: ControlError } {
    if (!this.metadataMap.has(id)) {
      return { ok: false, error: makeError('VAULT_NOT_FOUND', 'Cannot activate missing profile', id) };
    }
    const content = this.readProfile(id);
    if (!content) {
      return { ok: false, error: makeError('VAULT_NOT_FOUND', 'Profile YAML file missing', id) };
    }
    const syncErr = this.mirrorToActiveCore(content);
    if (syncErr) return { ok: false, error: syncErr };
    this._activeProfileId = id;
    this.persistIndex();
    return { ok: true };
  }

  deleteProfile(id: string): { ok: boolean; error?: ControlError } {
    const err = this.backend.delete(this.contentKey(id));
    if (err) return { ok: false, error: err };
    this.metadataMap.delete(id);
    this.orderedIds = this.orderedIds.filter((x) => x !== id);
    if (this._activeProfileId === id) {
      const next = this.orderedIds.length > 0 ? this.orderedIds[0] : null;
      this._activeProfileId = next;
      if (next !== null && this.backend.writeActiveCoreConfig) {
        const nextBytes = this.readProfile(next);
        if (nextBytes) this.mirrorToActiveCore(nextBytes);
      }
    }
    this.persistIndex();
    return { ok: true };
  }
}
