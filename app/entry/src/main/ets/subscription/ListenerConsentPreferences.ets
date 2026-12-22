import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { ListenerConsentBackend, ListenerConsentStore } from './ListenerConsentStore';
import { RetryableAsyncCache } from './RegionStartup';

const STORE = 'clashic_listener_consent_gskv_v1';
const KEY = 'approved_v1';
const shared = new RetryableAsyncCache<ListenerConsentStore>();

class PreferenceBackend implements ListenerConsentBackend {
  private value: preferences.Preferences;
  constructor(value: preferences.Preferences) { this.value = value; }
  async read(): Promise<string | undefined> {
    if (!await this.value.has(KEY)) return undefined;
    const raw = await this.value.get(KEY, '');
    if (typeof raw !== 'string') throw new Error('listener preference unavailable');
    return raw;
  }
  async write(value: string): Promise<void> { await this.value.put(KEY, value); }
}

/** Same-application GSKV for choice writes and start snapshots. */
export function getListenerConsentStore(context: common.Context): Promise<ListenerConsentStore> {
  return shared.get(async (): Promise<ListenerConsentStore> => {
    if (!preferences.isStorageTypeSupported(preferences.StorageType.GSKV)) throw new Error('listener preference unavailable');
    const value = await preferences.getPreferences(context.getApplicationContext(),
      { name: STORE, storageType: preferences.StorageType.GSKV });
    return new ListenerConsentStore(new PreferenceBackend(value));
  });
}

export async function invalidateListenerConsentStore(store: ListenerConsentStore): Promise<void> {
  if (store.lockedForStart) return;
  await shared.invalidate(store);
}
