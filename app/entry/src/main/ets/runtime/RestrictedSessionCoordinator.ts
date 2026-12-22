import type { BundleNative, Deadline, ResourcePlanner, VaultReader, ProfileSnapshotObserver } from './RestrictedStartWorkflow.ts';
import { RestrictedStartWorkflow } from './RestrictedStartWorkflow.ts';
import type { VpnSession } from '../vpn/VpnSession.ts';
import { isValidStopEpoch } from '../vpn/CoreStop.ts';
import { DisabledNodesSync } from './DisabledNodesSync.ts';

export interface SessionHealth {
  check(epoch: string, groupIndex: number, timeoutMs: number): Promise<boolean>;
  cancel(epoch: string): Promise<boolean>;
}
export interface BundleSessionBinding { bindPublishedEpoch(epoch: string): void; }
export interface SessionReadiness {
  /** Reject unless storage, resource provenance and protected fetch are proven. */
  assertPreparationAllowed(): void;
  /** Reject unless the session engine consumes the exact published bundle and protection is proven. */
  assertSessionAllowed(): void;
}
export type CoordinatedResult = 'active' | 'unavailable' | 'cancelled' | 'uncertain' | 'busy';

/** One-shot coordinator. Passing VpnSession does not itself prove its engine is compatible.
 * Readiness is checked before side effects and again before invoking session.start(). */
export class RestrictedSessionCoordinator {
  private used: boolean = false;
  private cancelled: boolean = false;
  private running: Promise<CoordinatedResult> | undefined;
  private cancelTask: Promise<void> | undefined;
  private healthEpoch: string | undefined;
  private flowRunning: boolean = false;
  private flowCancelAccepted: boolean = false;
  private sessionDispatched: boolean = false;
  private published: boolean = false;
  private uncertainReceipt: boolean = false;
  private flow: RestrictedStartWorkflow;
  private native: BundleNative;
  private health: SessionHealth;
  private session: VpnSession;
  private binding: BundleSessionBinding;
  private readiness: SessionReadiness;
  private disabledNodes: DisabledNodesSync | undefined;
  private trace?: (step: number) => void;
  constructor(flow: RestrictedStartWorkflow, native: BundleNative, health: SessionHealth,
    session: VpnSession, binding: BundleSessionBinding, readiness: SessionReadiness, disabledNodes?: DisabledNodesSync,
    trace?: (step: number) => void) {
    this.flow = flow; this.native = native; this.health = health; this.session = session; this.binding = binding; this.readiness = readiness; this.disabledNodes = disabledNodes; this.trace = trace;
  }

  start(vault: VaultReader, planner: ResourcePlanner, deadline: Deadline,
    groupIndex: number, timeoutMs: number, observeProfile?: ProfileSnapshotObserver,
    beforeTun?: (epoch: string) => Promise<void>): Promise<CoordinatedResult> {
    if (this.running !== undefined) return Promise.resolve('busy');
    if (this.used) return Promise.resolve('unavailable');
    if (!Number.isSafeInteger(groupIndex) || groupIndex < 0 || groupIndex > 255 ||
      !Number.isSafeInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 60000) return Promise.resolve('unavailable');
    this.used = true;
    const task = Promise.resolve().then((): Promise<CoordinatedResult> =>
      this.run(vault, planner, deadline, groupIndex, timeoutMs, observeProfile, beforeTun));
    this.running = task;
    void task.then((): void => { if (this.running === task) this.running = undefined; },
      (): void => { if (this.running === task) this.running = undefined; });
    return task;
  }

  /** Queue an entire disabled-node set; before publication it is pending,
   * afterwards it is serialized against other updates and applied to that epoch. */
  async setDisabledNodes(names: string[]): Promise<'pending' | 'applied' | 'unavailable'> {
    if (this.cancelled || this.disabledNodes === undefined || !this.disabledNodes.setDesired(names)) return 'unavailable';
    if (!this.published || !this.disabledNodes.isBound()) return 'pending';
    if (await this.disabledNodes.flush()) return 'applied';
    // The native outcome may be unknown. Do not leave a running session
    // claiming an unapplied group selection; request its normal shutdown.
    try { await this.cancel(); } catch (_) { /* cleanup remains unverified */ }
    return 'unavailable';
  }
  /** Cancellation initiates promptly, and waits for the in-flight operation to settle.
   * A timeout from VpnSession.stop never proves the underlying stop completed. */
  cancel(): Promise<void> {
    if (this.cancelTask !== undefined) return this.cancelTask;
    this.cancelled = true;
    if (this.disabledNodes !== undefined) this.disabledNodes.close();
    const duringFlow = this.flowRunning;
    this.flowCancelAccepted = this.flow.cancel();
    const epoch = this.healthEpoch;
    const dispatched = this.sessionDispatched;
    const pending = this.running;
    const work = Promise.resolve().then(async (): Promise<void> => {
      let failed = false;
      const requests: Promise<void>[] = [];
      if (epoch !== undefined) requests.push(Promise.resolve().then((): Promise<boolean> => this.health.cancel(epoch)).then((ok: boolean): void => { if (!ok) failed = true; }, (): void => { failed = true; }));
      if (!duringFlow && this.published && !dispatched) requests.push(Promise.resolve().then((): Promise<void> => this.native.cancel()).catch((): void => { failed = true; }));
      if (dispatched) requests.push(Promise.resolve().then((): Promise<void> => this.session.stop()).catch((): void => { failed = true; }));
      await Promise.all(requests);
      if (pending !== undefined) {
        try { if (await pending === 'uncertain') failed = true; }
        catch (_) { failed = true; }
      }
      // The workflow may already have resolved while its caller is awaiting
      // the receipt. In that window cancel() returns false; revoke the newly
      // observed publication after the start task has settled.
      if (duringFlow && !this.flowCancelAccepted && (this.published || this.uncertainReceipt) && !this.sessionDispatched) {
        try { await this.native.cancel(); } catch (_) { failed = true; }
      }
      if (failed) throw new Error('session cleanup unverified');
    });
    this.cancelTask = work;
    // A timed-out caller can retry the same session's ordered cleanup. The
    // packet engine retains its checked-stop epoch and any pending work.
    void work.catch((): void => { if (this.cancelTask === work) this.cancelTask = undefined; });
    return work;
  }

  private async run(vault: VaultReader, planner: ResourcePlanner, deadline: Deadline,
    groupIndex: number, timeoutMs: number, observeProfile?: ProfileSnapshotObserver,
    beforeTun?: (epoch: string) => Promise<void>): Promise<CoordinatedResult> {
    let published = false;
    try {
      this.readiness.assertPreparationAllowed();
      if (this.cancelled) return 'cancelled';
      this.flowRunning = true;
      let receipt;
      try { receipt = await this.flow.startWithReceipt(vault, planner, deadline, observeProfile); }
      finally { this.flowRunning = false; }
      if (receipt.status !== 'submitted' || receipt.epoch === undefined || !isValidStopEpoch(receipt.epoch)) {
        this.trace?.(21);
        this.uncertainReceipt = receipt.status === 'uncertain' || receipt.status === 'submitted';
        if (this.uncertainReceipt && !this.cancelled) {
          try { await this.native.cancel(); } catch (_) { /* cleanup remains unverified */ }
        }
        return this.uncertainReceipt ? 'uncertain' : this.cancelled ? 'cancelled' : 'unavailable';
      }
      published = true;
      this.published = true;
      if (this.cancelled) return 'uncertain';
      this.trace?.(22);
      this.binding.bindPublishedEpoch(receipt.epoch);
      this.trace?.(23);
      if (this.disabledNodes !== undefined && !await this.disabledNodes.bind(receipt.epoch)) return 'uncertain';
      this.trace?.(24);
      if (await this.native.epoch() !== receipt.epoch || this.cancelled) return 'uncertain';
      this.healthEpoch = receipt.epoch;
      this.trace?.(25);
      const healthy = await this.health.check(receipt.epoch, groupIndex, timeoutMs);
      this.healthEpoch = undefined;
      if (this.cancelled) return 'uncertain';
      if (!healthy) return 'uncertain';
      this.readiness.assertSessionAllowed();
      if (this.cancelled || await this.native.epoch() !== receipt.epoch || this.cancelled) return 'uncertain';
      if (this.disabledNodes !== undefined && !await this.disabledNodes.flush()) return 'uncertain';
      if (beforeTun !== undefined && !this.cancelled) {
        await beforeTun(receipt.epoch);
        if (this.cancelled || await this.native.epoch() !== receipt.epoch || this.cancelled) return 'uncertain';
      }
      this.trace?.(27);
      this.sessionDispatched = true;
      await this.session.start();
      this.trace?.(28);
      if (this.cancelled) return 'uncertain';
      if (this.session.state === 'active') {
        this.trace?.(29);
        return 'active';
      }
      return 'uncertain';
    } catch (_) {
      return this.cancelled || published || this.sessionDispatched ? 'uncertain' : 'unavailable';
    } finally {
      this.healthEpoch = undefined;
      // Successful active session owns lifecycle cleanup. Every other published
      // outcome invalidates the core, without claiming that cleanup completed.
      if (published && this.session.state !== 'active' && this.cancelTask === undefined) {
        try { await this.native.cancel(); } catch (_) { /* no verified cleanup */ }
      }
    }
  }
}



