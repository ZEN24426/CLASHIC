/**
 * The checked stop adapter accepts code 0 after all core domains and the TUN
 * join cleanly. Other results leave VpnSession's cleanup obligation outstanding.
 */

export type CheckedStop = (epoch: string, timeoutMs: number) => Promise<number>;
export type CoreStopState = 'ready' | 'waiting' | 'unverified';

const MAX_EPOCH = '18446744073709551615';

export function isValidStopEpoch(value: string): boolean {
  if (!/^(0|[1-9][0-9]*)$/.test(value)) return false;
  return value.length < MAX_EPOCH.length || (value.length === MAX_EPOCH.length && value <= MAX_EPOCH);
}

export class CoreStop {
  #current: CoreStopState = 'ready';
  #pending: Promise<void> | null = null;
  #epoch: string;
  #timeoutMs: number;
  #invoke: CheckedStop;

  constructor(epoch: string, timeoutMs: number, invoke: CheckedStop) {
    if (!isValidStopEpoch(epoch)) throw new Error('invalid core epoch');
    if (!Number.isSafeInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 60000) {
      throw new Error('invalid core stop timeout');
    }
    this.#epoch = epoch;
    this.#timeoutMs = timeoutMs;
    this.#invoke = invoke;
    // No Object.freeze(this): this runtime silently drops post-freeze private
    // field writes (device evidence 2026-11-27).
  }

  get state(): CoreStopState { return this.#current; }

  stop(): Promise<void> {
    if (this.#pending !== null) return this.#pending;
    this.#current = 'waiting';
    // Publish before calling an injected implementation, which may re-enter.
    const task = Promise.resolve().then(async (): Promise<void> => {
      let result: number;
      try {
        result = await this.#invoke(this.#epoch, this.#timeoutMs);
      } catch (_) {
        this.#current = 'unverified'; throw new Error('core stop not verified');
      }
      // Zero is the coordinated stop's quiescence proof: every domain and the
      // TUN joined cleanly. Any other code leaves the stop unproved.
      if (result !== 0) {
        this.#current = 'unverified';
        throw new Error('core stop not verified');
      }
      this.#current = 'ready';
    });
    this.#pending = task;
    void task.then((): void => { if (this.#pending === task) this.#pending = null; },
      (): void => { if (this.#pending === task) this.#pending = null; });
    return task;
  }
}
