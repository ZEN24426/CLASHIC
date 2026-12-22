import type { VpnControlCommand, VpnControlPhase, VpnControlStatus } from './VpnControlProtocol.ts';
import { validVpnCommand, validVpnRequestId } from './VpnControlProtocol.ts';
import type { RegionId } from '../subscription/RegionGroups.ts';

export type ExtensionStartResult = 'active' | 'unavailable' | 'cancelled' | 'uncertain' | 'busy';
export interface ExtensionSession {
  start(groupIndex: number, timeoutMs: number, disabled: RegionId[], listenerConsent?: boolean): Promise<ExtensionStartResult>;
  cancel(): Promise<'cancelled' | 'uncertain'>;
}
export interface ExtensionControlPorts {
  readCommand(): Promise<VpnControlCommand | undefined>;
  writeStatus(status: VpnControlStatus): Promise<void>;
  readDisabled(): Promise<RegionId[]>;
  makeSession(): ExtensionSession;
  activeReady?(): void;
  /** Must reject stale consent after process restart. The production adapter
   * stays gated until durable generation reconciliation is proven. */
  claimListenerGeneration?(request: VpnControlCommand, isCurrent: () => boolean): Promise<boolean>;
  dispatchListenerGeneration?(request: VpnControlCommand, isCurrent: () => boolean,
    dispatch: () => Promise<ExtensionStartResult>): Promise<ExtensionStartResult>;
}

/** Each extension instance owns at most one command generation. Notifications
 * are hints: every hint re-reads the private authoritative command. A late
 * start, foreign generation, read failure, or partial stop is never success. */
export class VpnExtensionControl {
  private ports: ExtensionControlPorts;
  private trace?: (step: number) => void;
  private reading: boolean = false;
  private dirty: boolean = false;
  private statusQueue: Promise<void> = Promise.resolve();
  private current: VpnControlCommand | undefined;
  private session: ExtensionSession | undefined;
  private constructionUncertain: boolean = false;
  private starting: Promise<ExtensionStartResult> | undefined;
  private startFinished: boolean = false;
  private runningActive: boolean = false;
  private activePublishing: boolean = false;
  private activePublished: boolean = false;
  private sessionStartDispatched: boolean = false;
  private stopping: Promise<void> | undefined;
  private stopRequested: boolean = false;
  private pendingStopHints: Set<string> = new Set<string>();
  private stopConfirmed: boolean = false;
  private stopFinished: boolean = false;
  private stopClean: boolean = false;
  private stopAcknowledgementPending: boolean = false;
  private stopConfirmedPublished: boolean = false;
  private stopRetryHint: boolean = false;
  private initialRegions: RegionId[] | undefined;
  private regionReadPending: boolean = false;
  private closed: boolean = false;

  constructor(ports: ExtensionControlPorts, trace?: (step: number) => void) { this.ports = ports; this.trace = trace; }

  activeSessionId(): string | undefined {
    return this.runningActive && !this.stopRequested && !this.closed ? this.current?.id : undefined;
  }

  /** Caller subscribes to notifications before first hint, and may also poll. */
  hint(stopId?: string): void {
    if (this.closed) return;
    // Only a hint for this request may cancel while a journal read is stalled.
    // An unscoped legacy notification still requests an authoritative read.
    if (validVpnRequestId(stopId)) {
      if (this.current === undefined) {
        if (this.pendingStopHints.size < 8) this.pendingStopHints.add(stopId);
      } else {
        if (this.current.id !== stopId) return;
        if (this.stopFinished && !this.stopClean) this.stopRetryHint = true;
        else this.requestStop(false);
      }
    }
    this.dirty = true;
    if (this.reading) return;
    this.reading = true;
    void this.drainHints();
  }

  private async drainHints(): Promise<void> {
    try {
      while (this.dirty && !this.closed) {
        this.dirty = false;
        await this.refresh();
      }
    } catch (_) { if (this.current !== undefined) this.requestStop(false); }
    finally {
      this.reading = false;
      if (this.dirty && !this.closed) this.hint();
    }
  }

  private async refresh(): Promise<void> {
    if (this.closed) return;
    // A read that started before the retry hint cannot authorize another
    // cleanup attempt. The hint schedules another authoritative read.
    const retry = this.stopRetryHint;
    let command: VpnControlCommand | undefined;
    try { command = await this.ports.readCommand(); }
    catch (_) { this.trace?.(207); command = undefined; }
    if (this.closed) return;
    if (command === undefined || !validVpnCommand(command)) {
      this.trace?.(200);
      if (this.current !== undefined) this.requestStop(false);
      return;
    }
    if (this.current !== undefined && (command.id !== this.current.id ||
      command.groupIndex !== this.current.groupIndex || command.timeoutMs !== this.current.timeoutMs ||
      command.listenerConsent !== this.current.listenerConsent)) {
      this.trace?.(206);
      this.requestStop(false);
      return;
    }
    if (this.current === undefined) {
      this.current = { version: 2, id: command.id, action: command.action,
        groupIndex: command.groupIndex, timeoutMs: command.timeoutMs, listenerConsent: command.listenerConsent };
      // Later dispatch uses this owned copy, not the mutable platform result.
      const request = this.current;
      const matchingStop = this.pendingStopHints.has(request.id);
      this.pendingStopHints.clear();
      if (command.action === 'stop') {
        // Nothing in this extension instance was dispatched. This is not a
        // claim that the OS has no pre-existing VPN from another instance.
        this.trace?.(201);
        this.stopRequested = true; this.stopConfirmed = true;
        this.stopFinished = true; this.stopClean = true;
        this.stopping = Promise.resolve();
        await this.acknowledgeStop();
        return;
      }
      if (matchingStop) {
        // Stop arrived during the initial read. Never dispatch a stale start.
        this.trace?.(205);
        this.requestStop(false);
        return;
      }
      let allowed = false;
      try { allowed = await this.ports.claimListenerGeneration?.(request, (): boolean => !this.closed && !this.stopRequested) === true; } catch (_) { /* reject */ }
      if (this.closed || this.stopRequested) return;
      if (!allowed) { this.trace?.(202); await this.publish('unavailable'); return; }
      try { this.session = this.ports.makeSession(); }
      catch (_) { this.trace?.(203); this.constructionUncertain = true; await this.publish('uncertain'); return; }
      this.trace?.(204);
      // Publishing a UI status may stall independently of the session; never
      // block stop-command processing on that optional notification.
      void this.publish('starting').catch((): void => {});
      if (this.closed || this.stopRequested) return;
      const task = Promise.resolve().then(async (): Promise<ExtensionStartResult> => {
        let disabled: RegionId[];
        try { disabled = await this.ports.readDisabled(); }
        catch (_) { return 'unavailable'; }
        if (!Array.isArray(disabled) || disabled.length > 64) return 'unavailable';
        if (this.closed || this.stopRequested) return 'cancelled';
        this.initialRegions = disabled.slice();
        try {
          if (this.ports.dispatchListenerGeneration === undefined) return 'unavailable';
          return await this.ports.dispatchListenerGeneration(request, (): boolean => !this.closed && !this.stopRequested,
            (): Promise<ExtensionStartResult> => {
              this.sessionStartDispatched = true;
              return (this.session as ExtensionSession).start(request.groupIndex, request.timeoutMs, disabled, request.listenerConsent);
            });
        } catch (_) { this.requestStop(false); return 'uncertain'; }
      }).catch((): ExtensionStartResult => 'uncertain');
      this.starting = task;
      void task.then(async (result: ExtensionStartResult): Promise<void> => {
        this.startFinished = true;
        if (this.closed || this.stopRequested) return;
        this.runningActive = result === 'active';
        // Once start was dispatched, even a rejection may follow a partial
        // core publication. Only an explicit cancelled result can narrow it.
        if (this.runningActive) await this.publishActive();
        else await this.publish(result === 'cancelled' ? 'cancelled' : 'uncertain');
      }).catch((): void => {});
    } else if (command.action === 'stop') {
      if (retry) this.stopRetryHint = false;
      if (!this.stopConfirmed || retry) this.trace?.(209);
      this.requestStop(true, retry);
    } else if (this.runningActive) {
      // The authoritative matching start still owns this in-memory session.
      void this.publishActive();
    }
  }

  private publish(phase: VpnControlPhase): Promise<void> {
    const id = this.current?.id;
    if (id === undefined) return Promise.resolve();
    const task = this.statusQueue.then(async (): Promise<void> => {
      // A pending starting/active result cannot overtake an admitted stop.
      if (this.stopRequested && (phase === 'starting' || phase === 'active')) return;
      await this.ports.writeStatus({ version: 1, id, phase });
    });
    this.statusQueue = task.catch((): void => {});
    return task;
  }

  private async acknowledgeStop(): Promise<void> {
    if (this.closed || this.stopAcknowledgementPending || this.stopConfirmedPublished) return;
    this.stopAcknowledgementPending = true;
    try {
      await this.publish('cancelled');
      this.stopConfirmedPublished = true;
    } catch (_) { /* retry on the next matching stop read */ }
    finally { this.stopAcknowledgementPending = false; }
  }

  private async publishActive(): Promise<void> {
    if (this.activePublishing || this.activePublished || this.activeSessionId() === undefined) return;
    this.activePublishing = true;
    try {
      await this.publish('active');
      if (this.activeSessionId() === undefined) return;
      this.activePublished = true;
      this.trace?.(210);
      this.ports.activeReady?.();
    } catch (_) { /* retry publication on the next matching start read */ }
    finally { this.activePublishing = false; }
  }

  private requestStop(confirmed: boolean, retry: boolean = false): void {
    if (confirmed) this.stopConfirmed = true;
    this.stopRequested = true;
    if (this.stopping !== undefined) {
      if (confirmed && this.stopFinished && this.stopClean) void this.acknowledgeStop();
      if (!retry || !this.stopFinished || this.stopClean || this.closed) return;
    }
    this.stopFinished = false;
    const session = this.session; const starting = this.starting; const wasStartFinished = this.startFinished;
    // Uncertain is visible while cleanup is pending; only a confirmed cancel
    // and a settled start can later publish cancelled.
    void this.publish('uncertain').catch((): void => {});
    const task = Promise.resolve().then(async (): Promise<void> => {
      let clean = !this.constructionUncertain;
      if (session !== undefined) {
        try { if (await session.cancel() !== 'cancelled') clean = false; }
        catch (_) { clean = false; }
      }
      if (starting !== undefined) {
        try {
          const outcome = await starting;
          if (outcome === 'uncertain' || outcome === 'busy' || (outcome === 'unavailable' && this.sessionStartDispatched) ||
            (outcome === 'active' && !wasStartFinished)) clean = false;
        }
        catch (_) { clean = false; }
      }
      this.stopFinished = true; this.stopClean = clean;
      if (this.closed) return;
      if (clean && this.stopConfirmed) await this.acknowledgeStop();
      else await this.publish('uncertain');
    }).catch(async (): Promise<void> => { if (!this.closed) await this.publish('uncertain').catch((): void => {}); });
    this.stopping = task;
  }

  /** Until live policy reconciliation is wired, a region change cancels the
   * current session instead of continuing with stale enabled-node settings. */
  policyChanged(): void {
    if (!this.closed && this.current !== undefined) this.requestStop(false);
  }

  /** Re-read settings in case a same-bundle change event was lost. This is a
   * fail-closed fallback, not proof of instantaneous live policy enforcement. */
  policyHint(): void {
    if (this.closed || this.stopRequested || this.initialRegions === undefined || this.regionReadPending) return;
    this.regionReadPending = true;
    const initial = this.initialRegions.slice();
    const timer = setTimeout((): void => {
      if (this.regionReadPending && !this.closed) this.requestStop(false);
    }, 5000);
    void Promise.resolve().then((): Promise<RegionId[]> => this.ports.readDisabled()).then((current: RegionId[]): void => {
      if (this.closed || this.stopRequested) return;
      if (!Array.isArray(current) || current.length !== initial.length || current.some((value: RegionId, i: number): boolean => value !== initial[i])) {
        this.requestStop(false);
      }
    }, (): void => { if (!this.closed) this.requestStop(false); }).finally((): void => {
      clearTimeout(timer); this.regionReadPending = false;
    });
  }

  /** onDestroy is not awaitable; cancellation is requested but never claimed
   * complete just because the platform delivered its destruction callback. */
  close(): void {
    if (this.closed) return;
    this.closed = true; this.stopRequested = true;
    if (this.session !== undefined) void this.session.cancel().catch((): void => {});
  }
}
