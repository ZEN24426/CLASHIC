import type { SaveLock } from './ConfigSaveWorkflow';
import type { RecoveryAssessment } from './VaultTransaction';

export interface RecoveryInspector { inspectRecovery(): Promise<RecoveryAssessment>; }

/** Non-destructive assessment under the same process-spanning lock as saving.
 * A lock or release failure cannot be presented as a verified result. */
export class VaultRecoveryWorkflow {
  private busy: boolean = false;
  async inspect(lock: SaveLock, vault: RecoveryInspector): Promise<RecoveryAssessment> {
    if (this.busy) return { status: 'busy', candidates: 0 };
    this.busy = true;
    let held = false;
    let result: RecoveryAssessment = { status: 'unavailable', candidates: 0 };
    try {
      if (await lock.acquire()) {
        held = true;
        result = await vault.inspectRecovery();
      }
    } catch (_) { result = { status: 'unavailable', candidates: 0 }; }
    finally {
      if (held) {
        try { if (!await lock.release()) result = { status: 'unavailable', candidates: 0 }; }
        catch (_) { result = { status: 'unavailable', candidates: 0 }; }
      }
      this.busy = false;
    }
    return result;
  }
}
