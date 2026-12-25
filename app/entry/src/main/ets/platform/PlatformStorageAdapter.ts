export interface PlatformKeyValueStore {
  has(key: string): Promise<boolean>;
  getString(key: string, defaultValue: string): Promise<string>;
  putString(key: string, value: string): Promise<void>;
  remove(key: string): Promise<void>;
  flush(): Promise<void>;
}

export interface PlatformStorageAdapter {
  isSharedStorageSupported(): boolean;
  openStore(name: string, shared: boolean): Promise<PlatformKeyValueStore>;
}

export interface SingleKeyStorageBackend {
  read(): Promise<string | undefined>;
  write(value: string): Promise<void>;
}

export function createSingleKeyBackend(store: PlatformKeyValueStore, key: string): SingleKeyStorageBackend {
  const backend: SingleKeyStorageBackend = {
    read: async (): Promise<string | undefined> => {
      const exists = await store.has(key);
      if (!exists) {
        return undefined;
      }
      return await store.getString(key, '');
    },
    write: async (value: string): Promise<void> => {
      await store.putString(key, value);
    }
  };
  return backend;
}
