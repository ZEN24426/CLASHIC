import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { RegionPreferenceBackend, RegionPreferenceStore, parseStoredRegions } from './RegionPreferenceStore';
import { RegionId } from './RegionGroups';
import { migrateRegionPreferences } from './RegionPreferenceMigration';
import { AppVaultLock } from '../vault/AppVaultLock';
import { RetryableAsyncCache } from './RegionStartup';

const LEGACY_STORE = 'clashic_region_settings';
const SHARED_STORE = 'clashic_region_settings_gskv_v1';
const KEY = 'disabled_regions_v1';
const shared = new RetryableAsyncCache<RegionPreferenceStore>();

class PreferencesBackend implements RegionPreferenceBackend {
  private value: preferences.Preferences;
  constructor(value: preferences.Preferences) { this.value = value; }

  async read(): Promise<string | undefined> {
    try {
      if (!(await this.value.has(KEY))) return undefined;
      const value = await this.value.get(KEY, '');
      if (typeof value !== 'string') throw new Error('region settings unavailable');
      return value;
    } catch (_) { throw new Error('region settings unavailable'); }
  }

  async write(value: string): Promise<void> {
    try {
      await this.value.put(KEY, value);
    } catch (_) { throw new Error('region settings unavailable'); }
  }
}

async function getShared(context: common.Context): Promise<preferences.Preferences> {
  if (!preferences.isStorageTypeSupported(preferences.StorageType.GSKV)) throw new Error('region settings unavailable');
  return await preferences.getPreferences(context.getApplicationContext(), { name: SHARED_STORE, storageType: preferences.StorageType.GSKV });
}

/** Called only from the UI writer process. Migration does not modify the old
 * XML value; GSKV is authoritative only after a verified write. */
export function getRegionPreferenceStore(context: common.Context): Promise<RegionPreferenceStore> {
  return shared.get(async (): Promise<RegionPreferenceStore> => {
    try {
      const app = context.getApplicationContext();
      const target = new PreferencesBackend(await getShared(context));
      const legacy = new PreferencesBackend(await preferences.getPreferences(app, { name: LEGACY_STORE }));
      await migrateRegionPreferences(legacy, target, new AppVaultLock(app.filesDir));
      return new RegionPreferenceStore(target);
    } catch (_) { throw new Error('region settings unavailable'); }
  });
}

/** A store poisons itself on a failed read. Do not hand that same failed
 * instance back on the next page appearance. */
export async function invalidateFailedRegionPreferenceStore(store: RegionPreferenceStore): Promise<void> {
  await shared.invalidate(store);
}

/** Read the authoritative GSKV on each signal. The extension must never
 * migrate, accept event payload as state, or turn a missing value into []. */
export async function readAuthoritativeRegionPreferences(context: common.Context): Promise<RegionId[]> {
  try {
    const raw = await new PreferencesBackend(await getShared(context)).read();
    if (raw === undefined) throw new Error('region settings unavailable');
    return parseStoredRegions(raw);
  } catch (_) { throw new Error('region settings unavailable'); }
}

