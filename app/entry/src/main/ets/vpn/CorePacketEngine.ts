import { CoreLifecycleStop } from './CoreLifecycleStop.ts';
import { isValidStopEpoch } from './CoreStop.ts';
import { isValidTunFd } from './TunConnection.ts';
import type { PacketEngine } from './VpnSession.ts';

export interface CorePacketBindings {
  /** Must reject until configuration, socket protection and platform behavior are verified. */
  assertReady(): void;
  lifecycleEpoch(): Promise<string>;
  launch(epoch: string): Promise<number>;
  startTun(borrowedFd: number, epoch: string): Promise<number>;
  cancelLifecycle(): Promise<string>;
  stopChecked(epoch: string, timeoutMs: number): Promise<number>;
}

type EngineState = 'idle' | 'preparing' | 'prepared' | 'attaching' | 'active' | 'failed' | 'stopping' | 'closed';

/** Single-use adapter for the core lifecycle in this process. */
export class CorePacketEngine implements PacketEngine {
  #bindings: CorePacketBindings;
  #lifecycle: CoreLifecycleStop;
  #state: EngineState = 'idle';
  #cancelled = false;
  #launchDispatched = false;
  #epoch: string | null = null;

  constructor(bindings: CorePacketBindings, stopTimeoutMs: number) {
    this.#bindings = bindings;
    this.#lifecycle = new CoreLifecycleStop(
      (): Promise<string> => bindings.cancelLifecycle(),
      (epoch: string, timeout: number): Promise<number> => bindings.stopChecked(epoch, timeout),
      stopTimeoutMs);
    // No Object.freeze(this): this runtime silently drops post-freeze private
    // field writes (device evidence 2026-11-27).
  }

  async prepare(): Promise<void> {
    if (this.#state !== 'idle' || this.#cancelled) throw new Error('core engine is not idle');
    this.#state = 'preparing';
    try {
      this.#bindings.assertReady();
      if (this.#cancelled) throw new Error('cancelled');
      const epoch = await this.#bindings.lifecycleEpoch();
      if (this.#cancelled || !isValidStopEpoch(epoch)) throw new Error('invalidated core epoch');
      this.#epoch = epoch;
      // Launch may allocate resources even if its promise rejects or returns 0.
      this.#launchDispatched = true;
      const result = await this.#bindings.launch(epoch);
      if (this.#cancelled || result !== 1) throw new Error('core launch failed');
      this.#state = 'prepared';
    } catch (_) {
      this.#state = 'failed';
      throw new Error('core preparation failed');
    }
  }

  async attach(fd: number): Promise<void> {
    if (this.#state !== 'prepared' || this.#cancelled || this.#epoch === null || !isValidTunFd(fd)) {
      throw new Error('core engine cannot attach');
    }
    this.#state = 'attaching';
    try {
      const result = await this.#bindings.startTun(fd, this.#epoch);
      if (this.#cancelled || result !== 1) throw new Error('core TUN start failed');
      this.#state = 'active';
    } catch (_) {
      this.#state = 'failed';
      throw new Error('core TUN attachment failed');
    }
  }

  requestCancel(): void {
    this.#cancelled = true;
    if (this.#launchDispatched) this.#lifecycle.requestCancel();
  }

  async stop(): Promise<void> {
    this.requestCancel();
    if (!this.#launchDispatched) {
      this.#state = 'closed';
      return;
    }
    this.#state = 'stopping';
    // The session retains TUN ownership until checked stop proves quiescence.
    await this.#lifecycle.stop();
  }
}
