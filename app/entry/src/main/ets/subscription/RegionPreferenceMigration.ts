import { parseStoredRegions } from './RegionPreferenceStore.ts';
import type { RegionPreferenceBackend } from './RegionPreferenceStore.ts';

export interface RegionMigrationLock {
  acquire(): Promise<boolean>;
  release(): Promise<boolean>;
}

/** Only the UI process migrates. GSKV becomes authoritative once its single
 * value exists; an existing or corrupt GSKV value is never overwritten. The
 * legacy store is never changed. The lock must exclude other app processes. */
export async function migrateRegionPreferences(legacy: RegionPreferenceBackend,
  target: RegionPreferenceBackend, lock: RegionMigrationLock): Promise<void> {
  let locked = false;
  let failed = false;
  try {
    if (!await lock.acquire()) throw new Error('unavailable');
    locked = true;
    const current = await target.read();
    if (current !== undefined) {
      parseStoredRegions(current);
    } else {
      const old = await legacy.read();
      const value = old === undefined ? JSON.stringify({ version: 1, disabled: [] }) : old;
      parseStoredRegions(value);
      await target.write(value);
      const confirmed = await target.read();
      if (confirmed !== value) throw new Error('unavailable');
      parseStoredRegions(confirmed);
    }
  } catch (_) { failed = true; }
  finally {
    if (locked) {
      try { if (!await lock.release()) failed = true; }
      catch (_) { failed = true; }
    }
  }
  if (failed) throw new Error('region settings unavailable');
}
