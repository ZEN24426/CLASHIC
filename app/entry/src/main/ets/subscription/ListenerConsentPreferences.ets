import { common } from '@kit.AbilityKit';
import { ListenerConsentBackend, ListenerConsentStore } from './ListenerConsentStore';
import { RetryableAsyncCache } from './RegionStartup';
import { OhosStorageAdapter } from '../platform/ohos/OhosStorageAdapter';
import type { PlatformKeyValueHandle } from '../platform/PlatformRuntime';

const STORE = 'clashic_listener_consent_gskv_v1';
const KEY = 'approved_v1';
const shared = new RetryableAsyncCache<ListenerConsentStore>();

class PreferenceBackend implements ListenerConsentBackend {
  private value: PlatformKeyValueHandle;
  constructor(value: PlatformKeyValueHandle) { this.value = value; }
  async read(): Promise<string | undefined> {
    if (!await this.value.has(KEY)) return undefined;
    try {
      return await this.value.getString(KEY, '');
    } catch (_) {
      throw new Error('listener preference unavailable');
    }
  }
  async write(value: string): Promise<void> { await this.value.putString(KEY, value); }
}

/** Same-application GSKV for choice writes and start snapshots. */
export function getListenerConsentStore(context: common.Context): Promise<ListenerConsentStore> {
  return shared.get(async (): Promise<ListenerConsentStore> => {
    const storage = new OhosStorageAdapter(context);
    if (!storage.isSharedStorageSupported()) throw new Error('listener preference unavailable');
    const value = await storage.openKeyValueStore(STORE, true);
    return new ListenerConsentStore(new PreferenceBackend(value));
  });
}

export async function invalidateListenerConsentStore(store: ListenerConsentStore): Promise<void> {
  if (store.lockedForStart) return;
  await shared.invalidate(store);
}
