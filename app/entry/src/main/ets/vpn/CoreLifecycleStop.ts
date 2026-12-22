import { CoreStop, isValidStopEpoch } from './CoreStop.ts';
import type { CheckedStop } from './CoreStop.ts';

export type CancelLifecycle = () => Promise<string>;

/**
 * Coalesces cancellation and waits for the returned native epoch before
 * requesting checked stop. Only checked stop can prove core quiescence.
 */
export class CoreLifecycleStop {
  #cancel: CancelLifecycle;
  #checkedStop: CheckedStop;
  #timeoutMs: number;
  #cancelTask: Promise<string> | null = null;
  #stopTask: Promise<void> | null = null;
  #epoch: string | null = null;
  #checked: CoreStop | null = null;

  constructor(cancel: CancelLifecycle, checkedStop: CheckedStop, timeoutMs: number) {
    if (!Number.isSafeInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 60000) {
      throw new Error('invalid core stop timeout');
    }
    this.#cancel = cancel;
    this.#checkedStop = checkedStop;
    this.#timeoutMs = timeoutMs;
    // No Object.freeze(this): this runtime silently drops post-freeze private
    // field writes (device evidence 2026-11-27).
  }

  #beginCancel(): Promise<string> {
    if (this.#epoch !== null) return Promise.resolve(this.#epoch);
    if (this.#cancelTask !== null) return this.#cancelTask;
    const task = Promise.resolve().then(async (): Promise<string> => {
      let value: string;
      try { value = await this.#cancel(); }
      catch (_) { throw new Error('core lifecycle cancellation unverified'); }
      if (typeof value !== 'string' || !isValidStopEpoch(value)) {
        throw new Error('invalid core lifecycle epoch');
      }
      this.#epoch = value;
      return value;
    });
    this.#cancelTask = task;
    void task.then((): void => { if (this.#cancelTask === task) this.#cancelTask = null; },
      (): void => { if (this.#cancelTask === task) this.#cancelTask = null; });
    return task;
  }

  /** A synchronous cancellation hook may safely return without waiting. */
  requestCancel(): void {
    void this.#beginCancel().catch((): void => { /* stop() reports the failure or retries */ });
  }

  stop(): Promise<void> {
    if (this.#stopTask !== null) return this.#stopTask;
    const task = Promise.resolve().then(async (): Promise<void> => {
      const epoch = await this.#beginCancel();
      if (this.#checked === null) this.#checked = new CoreStop(epoch, this.#timeoutMs, this.#checkedStop);
      await this.#checked.stop();
    });
    this.#stopTask = task;
    void task.then((): void => { if (this.#stopTask === task) this.#stopTask = null; },
      (): void => { if (this.#stopTask === task) this.#stopTask = null; });
    return task;
  }
}
