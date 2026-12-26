import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import type { PlatformKeyValueHandle, PlatformStorageHost } from '../PlatformRuntime';

export class OhosKeyValueHandle implements PlatformKeyValueHandle {
  private readonly store: preferences.Preferences;

  constructor(store: preferences.Preferences) {
    this.store = store;
  }

  async has(key: string): Promise<boolean> {
    return await this.store.has(key);
  }

  async getString(key: string, defaultValue: string): Promise<string> {
    const raw = await this.store.get(key, defaultValue);
    if (typeof raw !== 'string') {
      throw new Error(`preference '${key}' is not a string`);
    }
    return raw;
  }

  async putString(key: string, value: string): Promise<void> {
    await this.store.put(key, value);
  }

  async remove(key: string): Promise<void> {
    await this.store.delete(key);
  }

  async flush(): Promise<void> {
    await this.store.flush();
  }
}

export class OhosStorageAdapter implements PlatformStorageHost {
  private readonly context: common.Context;

  constructor(context: common.Context) {
    this.context = context;
  }

  isSharedStorageSupported(): boolean {
    return preferences.isStorageTypeSupported(preferences.StorageType.GSKV);
  }

  async openKeyValueStore(name: string, shared: boolean): Promise<PlatformKeyValueHandle> {
    const appContext = this.context.getApplicationContext();
    if (shared) {
      if (!this.isSharedStorageSupported()) {
        throw new Error('shared GSKV storage unavailable');
      }
      const sharedStore = await preferences.getPreferences(appContext, {
        name: name,
        storageType: preferences.StorageType.GSKV
      });
      return new OhosKeyValueHandle(sharedStore);
    }
    const store = await preferences.getPreferences(appContext, { name: name });
    return new OhosKeyValueHandle(store);
  }
}
