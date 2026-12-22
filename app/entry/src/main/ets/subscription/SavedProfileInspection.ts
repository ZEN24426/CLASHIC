import type { InspectionResult } from './ConfigInspectionWorkflow';
import type { VaultResult } from '../vault/VaultTransaction';

export interface SavedProfileLock {
  acquire(): Promise<boolean>;
  release(): Promise<boolean>;
}
export interface SavedProfileVault { load(): Promise<VaultResult>; }
export interface SavedProfileInspectionOutcome {
  status: 'checked' | 'empty' | 'unavailable' | 'cancelled' | 'busy';
  value?: InspectionResult;
}

/** Read the authoritative encrypted snapshot under the same lock as save,
 * then release the lock before inspecting its private, bounded plaintext copy.
 * Cancellation prevents a late result from replacing a user's newer choice. */
export class SavedProfileInspection {
  private generation: number = 0;
  private busy: boolean = false;
  cancel(): void { this.generation++; }

  async inspect(lock: SavedProfileLock, vault: SavedProfileVault,
    check: (bytes: Uint8Array) => Promise<InspectionResult>): Promise<SavedProfileInspectionOutcome> {
    if (this.busy) return { status: 'busy' };
    this.busy = true;
    const generation = this.generation;
    let held = false;
    let data: Uint8Array | undefined;
    let exact: Uint8Array | undefined;
    let result: SavedProfileInspectionOutcome = { status: 'unavailable' };
    try {
      held = await lock.acquire();
      if (held && generation === this.generation) {
        const loaded = await vault.load();
        data = loaded.data;
        if (generation === this.generation) {
          if (loaded.status === 'empty' && data === undefined) result = { status: 'empty' };
          else if (loaded.status === 'ready' && data instanceof Uint8Array && data.length > 0 && data.length <= 48 * 1024) {
            exact = data.slice();
            result = { status: 'checked' };
          }
        }
      }
    } catch (_) {
      result = { status: 'unavailable' };
    } finally {
      if (data instanceof Uint8Array) data.fill(0);
      if (held) {
        try { if (!await lock.release()) result = { status: 'unavailable' }; }
        catch (_) { result = { status: 'unavailable' }; }
      }
    }
    try {
      if (generation !== this.generation) return { status: 'cancelled' };
      if (result.status !== 'checked' || exact === undefined) return result;
      const value = await check(exact);
      if (generation !== this.generation) return { status: 'cancelled' };
      if (!value || value.code === 0) return { status: 'unavailable' };
      return { status: 'checked', value };
    } catch (_) { return { status: generation === this.generation ? 'unavailable' : 'cancelled' }; }
    finally { if (exact !== undefined) exact.fill(0); this.busy = false; }
  }
}
