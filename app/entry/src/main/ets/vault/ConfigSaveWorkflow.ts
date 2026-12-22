import type { InspectionAdapters, InspectionOutcome, InspectionResult } from '../subscription/ConfigInspectionWorkflow';
import { MAX_SAVED_PROFILE_BYTES } from './VaultTransaction.ts';
import type { VaultResult } from './VaultTransaction.ts';

export interface SaveLock {
  acquire(): Promise<boolean>;
  release(): Promise<boolean>;
}
export interface SaveStore { save(data: Uint8Array): Promise<VaultResult>; }
export interface InspectionRunner {
  cancel(): void;
  inspect(adapters: InspectionAdapters, limit: number): Promise<InspectionOutcome>;
}
export interface SaveOutcome {
  status: 'saved' | 'cancelled' | 'too-large' | 'empty' | 'invalid-content' | 'unavailable' |
    'uncertain' | 'key-missing' | 'orphan' | 'corrupt';
  inspection?: InspectionResult;
}

/** Single-operation coordinator; the supplied lock must also exclude other
 * app processes. Cancelling after commit begins returns uncertainty. */
export class ConfigSaveWorkflow {
  private generation: number = 0;
  private busy: boolean = false;
  private commitActive: boolean = false;
  private reader: InspectionRunner;
  constructor(reader: InspectionRunner) { this.reader = reader; }
  get commitInProgress(): boolean { return this.commitActive; }

  cancel(): void { this.generation++; this.reader.cancel(); }

  async save(adapters: InspectionAdapters, lock: SaveLock, store: SaveStore): Promise<SaveOutcome> {
    if (this.busy) return { status: 'unavailable' };
    this.busy = true;
    const generation = this.generation;
    let held: boolean = false;
    let commitStarted: boolean = false;
    let pending: Uint8Array | undefined;
    let outcome: SaveOutcome = { status: 'unavailable' };
    try {
      const wrapped: InspectionAdapters = {
        open: () => adapters.open(),
        check: async (bytes: Uint8Array): Promise<InspectionResult> => {
          const result = await adapters.check(bytes);
          if (result.code !== 0) pending = bytes.slice();
          return result;
        }
      };
      const checked = await this.reader.inspect(wrapped, MAX_SAVED_PROFILE_BYTES);
      if (checked.status === 'cancelled') outcome = { status: 'cancelled' };
      else if (checked.status === 'too-large') outcome = { status: 'too-large' };
      else if (checked.status === 'empty') outcome = { status: 'empty' };
      else if (checked.status !== 'checked' || checked.value === undefined) outcome = { status: 'unavailable' };
      else if (checked.value.code === 0) outcome = { status: 'invalid-content' };
      else if (pending === undefined) outcome = { status: 'unavailable' };
      else if (this.generation !== generation) outcome = { status: 'cancelled' };
      else if (!await lock.acquire()) outcome = { status: 'unavailable' };
      else {
        held = true;
        if (this.generation !== generation) outcome = { status: 'cancelled' };
        else {
          commitStarted = true;
          this.commitActive = true;
          const result = await store.save(pending);
          if (this.generation !== generation) outcome = { status: 'uncertain' };
          else if (result.status === 'saved') outcome = { status: 'saved', inspection: checked.value };
          else if (result.status === 'key-missing' || result.status === 'orphan' || result.status === 'corrupt') outcome = { status: result.status };
          else outcome = { status: 'uncertain' };
        }
      }
    } catch (_) {
      outcome = { status: commitStarted ? 'uncertain' : 'unavailable' };
    } finally {
      if (held) {
        try { if (!await lock.release()) outcome = { status: commitStarted ? 'uncertain' : 'unavailable' }; }
        catch (_) { outcome = { status: commitStarted ? 'uncertain' : 'unavailable' }; }
      }
      // A lifecycle cancellation can arrive while the asynchronous release is
      // pending, after the commit result was already examined above.
      if (commitStarted && this.generation !== generation) outcome = { status: 'uncertain' };
      if (pending !== undefined) pending.fill(0);
      this.commitActive = false;
      this.busy = false;
    }
    return outcome;
  }
}
