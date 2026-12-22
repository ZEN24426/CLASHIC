import type { PacketEngine } from './VpnSession.ts';
import { CoreLifecycleStop } from './CoreLifecycleStop.ts';
import { isValidStopEpoch } from './CoreStop.ts';
import { isValidTunFd } from './TunConnection.ts';

export interface RestrictedBundlePacketBindings {
  assertReady(): void;
  lifecycleEpoch(): Promise<string>;
  /** Must atomically confirm the matching published restricted bundle and epoch
   * before starting TUN. A generic epoch-only TUN entry is insufficient. */
  startRestrictedTun(fd: number, epoch: string): Promise<number>;
  cancelLifecycle(): Promise<string>;
  stopChecked(epoch: string, timeoutMs: number): Promise<number>;
}

/** Single-use engine for an already published in-memory bundle. Never reads a
 * config file and has no launch method. Cancellation does not prove quiescence. */
export class RestrictedBundlePacketEngine implements PacketEngine {
  private bindings: RestrictedBundlePacketBindings;
  private lifecycle: CoreLifecycleStop;
  private epoch: string | undefined;
  private state: 'idle' | 'preparing' | 'prepared' | 'attaching' | 'active' | 'failed' | 'stopping' = 'idle';
  private cancelled: boolean = false;
  private trace?: (step: number) => void;
  constructor(bindings: RestrictedBundlePacketBindings, stopTimeoutMs: number, trace?: (step: number) => void) {
    this.bindings = bindings;
    this.trace = trace;
    this.lifecycle = new CoreLifecycleStop((): Promise<string> => bindings.cancelLifecycle(),
      (epoch: string, timeout: number): Promise<number> => bindings.stopChecked(epoch, timeout), stopTimeoutMs);
  }
  bindPublishedEpoch(epoch: string): void {
    if (this.state !== 'idle' || this.cancelled || this.epoch !== undefined || !isValidStopEpoch(epoch)) throw new Error('bundle unavailable');
    this.epoch = epoch;
  }
  async prepare(): Promise<void> {
    if (this.state !== 'idle' || this.cancelled || this.epoch === undefined) throw new Error('bundle unavailable');
    this.state = 'preparing';
    try {
      this.bindings.assertReady();
      const current = await this.bindings.lifecycleEpoch();
      if (this.cancelled || current !== this.epoch) throw new Error('bundle unavailable');
      this.state = 'prepared';
      this.trace?.(36);
    } catch (_) { this.state = 'failed'; this.trace?.(37); throw new Error('bundle unavailable'); }
  }
  async attach(fd: number): Promise<void> {
    if (this.state !== 'prepared' || this.cancelled || this.epoch === undefined || !isValidTunFd(fd)) throw new Error('bundle unavailable');
    this.state = 'attaching';
    try {
      const result = await this.bindings.startRestrictedTun(fd, this.epoch);
      if (result !== 1 || this.cancelled) throw new Error('bundle unavailable');
      this.state = 'active';
    } catch (_) { this.state = 'failed'; this.trace?.(38); throw new Error('bundle unavailable'); }
  }
  requestCancel(): void {
    this.cancelled = true;
    if (this.epoch !== undefined) this.lifecycle.requestCancel();
  }
  async stop(): Promise<void> {
    this.requestCancel();
    if (this.epoch === undefined) return;
    this.state = 'stopping';
    await this.lifecycle.stop();
  }
}
