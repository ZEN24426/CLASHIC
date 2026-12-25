import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { fileIo as fs } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { ProfileStore, ProfileSnapshot } from './SubscriptionMigration';
import {
  SubscriptionProfile, TrafficInfo, ProfileMetadata, ProfileIndex,
  PROFILE_STORE_NAME, PROFILE_INDEX_KEY, PROFILE_INDEX_VERSION, MAX_PROFILES,
  generateProfileId, deriveStorageKey, validProfileId, metadataFromProfile, profileFromMetadata
} from './ProfileModel';
import { VaultTransaction, VaultResult, MAX_SAVED_PROFILE_BYTES } from '../vault/VaultTransaction';

export type AddResult = { status: 'saved' | 'uncertain' | 'unavailable'; id?: string };
export type ProfileVaultFactory = (storageKey: string) => VaultTransaction;

function emptyIndex(): ProfileIndex {
  return { version: PROFILE_INDEX_VERSION, profiles: [], activeId: null };
}

function cloneIndex(index: ProfileIndex): ProfileIndex {
  return {
    version: index.version,
    profiles: index.profiles.map((p: ProfileMetadata): ProfileMetadata => ({
      id: p.id, url: p.url, panelType: p.panelType, name: p.name,
      active: p.active, createdAt: p.createdAt, updatedAt: p.updatedAt,
      traffic: p.traffic, revision: p.revision
    })),
    activeId: index.activeId
  };
}

export class ProfileRegistry implements ProfileStore {
  private readonly appFilesDir: string;
  private readonly context: common.Context;
  private readonly vaultFactory: ProfileVaultFactory;

  constructor(appFilesDir: string, context: common.Context, vaultFactory: ProfileVaultFactory) {
    this.appFilesDir = appFilesDir;
    this.context = context;
    this.vaultFactory = vaultFactory;
  }

  private async openStore(): Promise<preferences.Preferences> {
    if (!preferences.isStorageTypeSupported(preferences.StorageType.GSKV)) throw new Error('profile registry unavailable');
    const options: preferences.Options = { name: PROFILE_STORE_NAME, storageType: preferences.StorageType.GSKV };
    await preferences.removePreferencesFromCache(this.context.getApplicationContext(), options);
    return await preferences.getPreferences(this.context.getApplicationContext(), options);
  }

  private async readIndex(): Promise<ProfileIndex> {
    const store = await this.openStore();
    if (!await store.has(PROFILE_INDEX_KEY)) return emptyIndex();
    const value = await store.get(PROFILE_INDEX_KEY, '');
    if (typeof value !== 'string' || value.length === 0) return emptyIndex();
    try {
      const parsed = JSON.parse(value) as ProfileIndex;
      if (parsed === null || typeof parsed !== 'object' || parsed.version !== PROFILE_INDEX_VERSION ||
        !Array.isArray(parsed.profiles)) return emptyIndex();
      const profiles: ProfileMetadata[] = [];
      for (const entry of parsed.profiles) {
        if (typeof entry === 'object' && entry !== null && typeof entry.id === 'string' &&
          typeof entry.url === 'string' && typeof entry.panelType === 'string' &&
          typeof entry.name === 'string' && typeof entry.active === 'boolean' &&
          typeof entry.createdAt === 'number' && typeof entry.updatedAt === 'number' &&
          typeof entry.revision === 'number') {
          profiles.push({
            id: entry.id, url: entry.url, panelType: entry.panelType, name: entry.name,
            active: entry.active, createdAt: entry.createdAt, updatedAt: entry.updatedAt,
            traffic: typeof entry.traffic === 'object' && entry.traffic !== null ? entry.traffic as TrafficInfo : undefined,
            revision: entry.revision
          });
        }
      }
      return { version: PROFILE_INDEX_VERSION, profiles, activeId: typeof parsed.activeId === 'string' ? parsed.activeId : null };
    } catch (_) { return emptyIndex(); }
  }

  private async writeIndex(index: ProfileIndex): Promise<boolean> {
    try {
      const store = await this.openStore();
      await store.put(PROFILE_INDEX_KEY, JSON.stringify(index));
      return true;
    } catch (_) { return false; }
  }

  private vaultFor(storageKey: string): VaultTransaction {
    return this.vaultFactory(storageKey);
  }

  async list(): Promise<SubscriptionProfile[]> {
    const index = await this.readIndex();
    return index.profiles.map((meta: ProfileMetadata): SubscriptionProfile => profileFromMetadata(meta));
  }

  async get(id: string): Promise<SubscriptionProfile | undefined> {
    if (!validProfileId(id)) return undefined;
    const index = await this.readIndex();
    const meta = index.profiles.find((p: ProfileMetadata): boolean => p.id === id);
    return meta === undefined ? undefined : profileFromMetadata(meta);
  }

  async getContent(id: string): Promise<Uint8Array | undefined> {
    if (!validProfileId(id)) return undefined;
    const index = await this.readIndex();
    if (!index.profiles.some((p: ProfileMetadata): boolean => p.id === id)) return undefined;
    const storageKey = deriveStorageKey(id);
    const vault = this.vaultFor(storageKey);
    const result = await vault.load();
    if (result.status !== 'ready' || result.data === undefined) return undefined;
    return result.data;
  }

  async getTraffic(id: string): Promise<TrafficInfo | undefined> {
    if (!validProfileId(id)) return undefined;
    const index = await this.readIndex();
    const meta = index.profiles.find((p: ProfileMetadata): boolean => p.id === id);
    return meta?.traffic;
  }

  async add(profile: SubscriptionProfile, content: Uint8Array, traffic: TrafficInfo | undefined): Promise<AddResult> {
    const index = await this.readIndex();
    if (index.profiles.length >= MAX_PROFILES) return { status: 'uncertain' };
    if (!(content instanceof Uint8Array) || content.length === 0 || content.length > MAX_SAVED_PROFILE_BYTES) {
      return { status: 'uncertain' };
    }
    const id = generateProfileId();
    const storageKey = deriveStorageKey(id);
    const meta: ProfileMetadata = metadataFromProfile(profile);
    meta.id = id;
    meta.traffic = traffic;
    let saved: boolean = false;
    try {
      const vault = this.vaultFor(storageKey);
      const result = await vault.save(content);
      if (result.status !== 'saved') {
        return { status: result.status === 'key-missing' ? 'unavailable' : 'uncertain' };
      }
      saved = true;
      const newIndex = cloneIndex(index);
      newIndex.profiles.push(meta);
      const ok = await this.writeIndex(newIndex);
      if (!ok) return { status: 'uncertain' };
      const verified = await this.readIndex();
      if (!verified.profiles.some((p: ProfileMetadata): boolean => p.id === id)) return { status: 'uncertain' };
      return { status: 'saved', id };
    } finally { content.fill(0); }
  }

  async setActive(id: string): Promise<boolean> {
    if (!validProfileId(id)) return false;
    const index = await this.readIndex();
    if (!index.profiles.some((p: ProfileMetadata): boolean => p.id === id)) return false;
    const newIndex = cloneIndex(index);
    for (const p of newIndex.profiles) p.active = p.id === id;
    newIndex.activeId = id;
    return await this.writeIndex(newIndex);
  }

  async delete(id: string): Promise<boolean> {
    if (!validProfileId(id)) return false;
    const index = await this.readIndex();
    const meta = index.profiles.find((p: ProfileMetadata): boolean => p.id === id);
    if (meta === undefined) return false;
    const wasActive = index.activeId === id;
    const newIndex = cloneIndex(index);
    newIndex.profiles = newIndex.profiles.filter((p: ProfileMetadata): boolean => p.id !== id);
    newIndex.activeId = wasActive ? null : index.activeId;
    const ok = await this.writeIndex(newIndex);
    if (!ok) return false;
    const storageKey = deriveStorageKey(id);
    const dir = this.appFilesDir + '/clashic-vault/profiles/' + storageKey;
    for (const name of ['marker', 'a', 'b']) {
      try { await fs.unlink(dir + '/' + name); } catch (_) {}
    }
    try { await fs.rmdir(dir); } catch (_) {}
    return true;
  }

  async setTraffic(id: string, traffic: TrafficInfo | undefined): Promise<boolean> {
    if (!validProfileId(id)) return false;
    const index = await this.readIndex();
    if (!index.profiles.some((p: ProfileMetadata): boolean => p.id === id)) return false;
    const newIndex = cloneIndex(index);
    for (const p of newIndex.profiles) {
      if (p.id === id) { p.traffic = traffic; break; }
    }
    return await this.writeIndex(newIndex);
  }

  async updateProfile(id: string, content: Uint8Array, traffic: TrafficInfo | undefined): Promise<boolean> {
    if (!validProfileId(id)) return false;
    if (!(content instanceof Uint8Array) || content.length === 0 || content.length > MAX_SAVED_PROFILE_BYTES) {
      return false;
    }
    const index = await this.readIndex();
    const meta = index.profiles.find((p: ProfileMetadata): boolean => p.id === id);
    if (meta === undefined) return false;
    const storageKey = deriveStorageKey(id);
    const vault = this.vaultFor(storageKey);
    const result = await vault.save(content);
    if (result.status !== 'saved') return false;
    const newIndex = cloneIndex(index);
    for (const p of newIndex.profiles) {
      if (p.id === id) {
        if (traffic !== undefined) p.traffic = traffic;
        p.updatedAt = Date.now();
        p.revision = meta.revision + 1;
        break;
      }
    }
    return await this.writeIndex(newIndex);
  }

  async begin(profileId: string): Promise<ProfileSnapshot> {
    if (!validProfileId(profileId)) throw new Error('profile registry unavailable');
    const index = await this.readIndex();
    const meta = index.profiles.find((p: ProfileMetadata): boolean => p.id === profileId);
    if (meta === undefined) throw new Error('profile registry unavailable');
    const newRevision = meta.revision + 1;
    const newIndex = cloneIndex(index);
    for (const p of newIndex.profiles) {
      if (p.id === profileId) { p.revision = newRevision; break; }
    }
    const ok = await this.writeIndex(newIndex);
    if (!ok) throw new Error('profile registry unavailable');
    return { revision: String(newRevision), url: meta.url, approvedRedirects: [] };
  }

  async commit(profileId: string, revision: string, url: string, body: Uint8Array): Promise<boolean> {
    if (!validProfileId(profileId)) return false;
    if (!(body instanceof Uint8Array) || body.length === 0 || body.length > MAX_SAVED_PROFILE_BYTES) return false;
    const index = await this.readIndex();
    const meta = index.profiles.find((p: ProfileMetadata): boolean => p.id === profileId);
    if (meta === undefined) return false;
    if (String(meta.revision) !== revision) return false;
    const storageKey = deriveStorageKey(profileId);
    const vault = this.vaultFor(storageKey);
    const result = await vault.save(body);
    if (result.status !== 'saved') return false;
    const newRevision = meta.revision + 1;
    const newIndex = cloneIndex(index);
    for (const p of newIndex.profiles) {
      if (p.id === profileId) { p.url = url; p.updatedAt = Date.now(); p.revision = newRevision; break; }
    }
    return await this.writeIndex(newIndex);
  }
}
