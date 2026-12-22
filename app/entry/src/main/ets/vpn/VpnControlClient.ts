import { validVpnCommand, validVpnRequestId, validVpnStatus } from './VpnControlProtocol.ts';
import type { VpnControlCommand, VpnControlStatus } from './VpnControlProtocol.ts';

export type SystemVpnObservation = 'present' | 'absent' | 'unknown';
export type RecoveryVpnObservation = number | 'absent' | 'unknown';

/** Platform adapters provide a single UI-process writer. The journal, not an
 * event payload, is authoritative; the notification is only a wake-up hint. */
export interface VpnControlPorts {
  newId(): string;
  /** Must reject unless prior journal state and the system VPN have been
   * reconciled. A process-local idle flag is not sufficient. */
  reconcileStart(): Promise<boolean>;
  /** Stop only this app's settled extension, then independently inspect the
   * system VPN; unknown, failure or a live VPN must return false. */
  reconcileStop(): Promise<boolean>;
  /** Force-retire an unconfirmable generation after graceful reconciliation
   * failed: hint a live extension to stop (best-effort), stop the extension
   * process, then verify the system VPN is absent. */
  forceStopGeneration?(): Promise<boolean>;
  observeSystemVpn?(): Promise<SystemVpnObservation>;
  observeVpnNetId?(): Promise<RecoveryVpnObservation>;
  readCommand?(): Promise<VpnControlCommand | undefined>;
  probeActiveSession?(id: string): Promise<boolean>;
  writeCommand(command: VpnControlCommand): Promise<void>;
  startExtension(): Promise<void>;
  confirmListenerGeneration?(command: VpnControlCommand, isCurrent: () => boolean): Promise<boolean>;
  signalStop(id: string): Promise<void>;
  readStatus(): Promise<VpnControlStatus | undefined>;
}

interface PriorVpnStartPorts {
  enabled: boolean;
  hasNoVpn(): Promise<boolean>;
  readCommand(): Promise<VpnControlCommand | undefined>;
  readStatus(): Promise<VpnControlStatus | undefined>;
  writeCommand(command: VpnControlCommand): Promise<void>;
  signalStop(id: string): Promise<void>;
  stopExtension(): Promise<void>;
  trace(step: number): void;
}

export async function reconcilePriorVpnStart(ports: PriorVpnStartPorts): Promise<boolean> {
  ports.trace(1);
  try {
    if (!ports.enabled) { ports.trace(2); return false; }
    if (!await ports.hasNoVpn()) { ports.trace(3); return false; }
    ports.trace(4);
    const old = await ports.readCommand();
    const status = await ports.readStatus();
    if (old === undefined) {
      const clear = status === undefined && await ports.hasNoVpn();
      ports.trace(clear ? 5 : 6);
      return clear;
    }
    if (status === undefined || status.id !== old.id) { ports.trace(70); return false; }
    if (!validVpnCommand(old) || !validVpnStatus(status)) { ports.trace(73); return false; }
    if (status.phase === 'starting' && old.action === 'stop') { ports.trace(72); return false; }
    // A historical active report can survive the loss of its VPN. Confirm
    // absence again before retiring the exact old generation, even if stop
    // was already written and the extension never acknowledged it.
    if (old.action === 'start' || status.phase === 'active') {
      if (status.phase === 'active' && !await ports.hasNoVpn()) { ports.trace(71); return false; }
      ports.trace(8);
      try {
        await ports.writeCommand({ version: 2, id: old.id, action: 'stop',
          groupIndex: old.groupIndex, timeoutMs: old.timeoutMs, listenerConsent: old.listenerConsent });
        await ports.signalStop(old.id);
        ports.trace(9);
      } catch (_) { ports.trace(10); return false; }
    }
    // A terminal report can precede extension destruction.
    try { await ports.stopExtension(); ports.trace(11); }
    catch (_) { ports.trace(12); return false; }
    const clear = await ports.hasNoVpn();
    ports.trace(clear ? 13 : 14);
    return clear;
  } catch (_) { ports.trace(15); return false; }
}

export type VpnControlClientState = 'idle' | 'starting' | 'reported-active' | 'stopping' | 'cancelled' | 'unavailable' | 'uncertain';
type ActiveVpnOwner = VpnControlCommand | 'unverified' | undefined;
const VPN_RECOVERY_TIMEOUT_MS = 3000;

/** One logical request per instance. A completed or uncertain instance is not
 * automatically reused; a future owner must reconcile the prior extension
 * before creating a new request. `reported-active` is only the last extension
 * report, never an independent proof that the system VPN remains active. */
export class VpnControlClient {
  private readonly ports: VpnControlPorts;
  private current: VpnControlClientState = 'idle';
  private command: VpnControlCommand | undefined;
  private startWrite: Promise<boolean> | undefined;
  private startDispatch: Promise<void> | undefined;
  private startPending: boolean = false;
  private mayHaveWritten: boolean = false;
  private stopTask: Promise<VpnControlClientState> | undefined;
  private stopReconcile: Promise<VpnControlClientState> | undefined;
  private forceReconcile: Promise<VpnControlClientState> | undefined;
  private refreshCount: number = 0;
  private stopRequested: boolean = false;
  private stopCommandSignaled: boolean = false;
  private recovery: Promise<void> | undefined;
  private recoveredActive: boolean = false;
  private vpnSeenGeneration: VpnControlCommand | undefined;
  private systemVpnCheckGeneration: VpnControlCommand | undefined;

  constructor(ports: VpnControlPorts) { this.ports = ports; }
  get state(): VpnControlClientState { return this.current; }
  private currentState(): VpnControlClientState { return this.current; }
  get currentId(): string | undefined { return this.command?.id; }
  get recoveryPending(): boolean { return this.recovery !== undefined; }
  get stopSettled(): boolean { return this.stopTask === undefined && this.stopReconcile === undefined; }

  private ownsReportedActive(command: VpnControlCommand): boolean {
    return this.command === command && this.current === 'reported-active' && !this.stopRequested;
  }

  private async observeSystemVpn(): Promise<SystemVpnObservation> {
    try { return await this.ports.observeSystemVpn?.() ?? 'unknown'; }
    catch (_) { return 'unknown'; }
  }

  /** Reattach controls to a previously started generation only when its live
   * extension independently confirms ownership of the same ID. */
  recoverActive(): Promise<void> {
    if (this.recovery !== undefined) return this.recovery;
    if (this.forceReconcile !== undefined) return Promise.resolve();
    if ((this.current !== 'idle' && this.current !== 'uncertain') || this.command !== undefined ||
      this.ports.readCommand === undefined || this.ports.probeActiveSession === undefined ||
      this.ports.observeVpnNetId === undefined) return Promise.resolve();
    let finished = false;
    let timer = -1;
    const deadline = new Promise<ActiveVpnOwner>((resolve: (value: ActiveVpnOwner) => void): void => {
      timer = setTimeout((): void => { finished = true; resolve('unverified'); }, VPN_RECOVERY_TIMEOUT_MS);
    });
    const owner = Promise.resolve().then((): Promise<ActiveVpnOwner> => this.readActiveOwner((): boolean => !finished))
      .catch((): ActiveVpnOwner => 'unverified');
    const task = Promise.race([owner, deadline]).then((result: ActiveVpnOwner): void => {
      if (result === undefined || result === 'unverified') {
        this.current = result === undefined ? 'idle' : 'uncertain';
        return;
      }
      this.command = result;
      this.mayHaveWritten = true;
      this.recoveredActive = true;
      this.vpnSeenGeneration = result;
      this.current = 'reported-active';
    }).finally((): void => { finished = true; clearTimeout(timer); });
    this.recovery = task;
    void task.then((): void => { if (this.recovery === task) this.recovery = undefined; });
    return task;
  }

  private async readActiveOwner(isCurrent: () => boolean): Promise<ActiveVpnOwner> {
    const old = await this.ports.readCommand?.();
    if (!isCurrent() || old === undefined) return undefined;
    if (!validVpnCommand(old)) return 'unverified';
    const owned: VpnControlCommand = { version: 2, id: old.id, action: 'start',
      groupIndex: old.groupIndex, timeoutMs: old.timeoutMs, listenerConsent: old.listenerConsent };
    const status = await this.ports.readStatus();
    if (!isCurrent()) return undefined;
    if (status !== undefined && !validVpnStatus(status)) return 'unverified';
    if (status?.id === owned.id && status.phase === 'cancelled') return undefined;
    const systemVpn = await this.ports.observeVpnNetId?.();
    if (systemVpn === 'absent') return undefined;
    if (!isCurrent() || old.action !== 'start' || status?.id !== owned.id || status.phase !== 'active' ||
      typeof systemVpn !== 'number' || !await this.ports.probeActiveSession?.(owned.id) || !isCurrent()) return 'unverified';
    const confirmedVpn = await this.ports.observeVpnNetId?.();
    if (confirmedVpn === 'absent') return undefined;
    if (!isCurrent() || confirmedVpn !== systemVpn) return 'unverified';
    const latest = await this.ports.readCommand?.();
    if (!isCurrent() || latest === undefined || !validVpnCommand(latest) || latest.action !== 'start' || latest.id !== owned.id ||
      latest.groupIndex !== owned.groupIndex || latest.timeoutMs !== owned.timeoutMs ||
      latest.listenerConsent !== owned.listenerConsent) return 'unverified';
    const latestStatus = await this.ports.readStatus();
    return isCurrent() && latestStatus !== undefined && validVpnStatus(latestStatus) &&
      latestStatus.id === owned.id && latestStatus.phase === 'active' ? owned : 'unverified';
  }

  /** A historical active report alone cannot prove a VPN appeared or disappeared. */
  async reconcileForeground(): Promise<void> {
    const command = this.command;
    if (command === undefined) await this.recoverActive();
    else if (!this.startPending) await this.checkSystemVpn(command, true);
  }

  private async checkSystemVpn(command: VpnControlCommand, allowStop: boolean): Promise<void> {
    if (this.systemVpnCheckGeneration === command || !this.ownsReportedActive(command)) return;
    this.systemVpnCheckGeneration = command;
    try {
      // Initial visibility can lag the extension's ready report. A later
      // foreground can establish presence before considering any loss.
      if (!allowStop || this.vpnSeenGeneration !== command) {
        if (await this.observeSystemVpn() === 'present' && this.ownsReportedActive(command)) {
          this.vpnSeenGeneration = command;
        }
        return;
      }
      if (await this.observeSystemVpn() !== 'absent' || !this.ownsReportedActive(command)) return;
      if (await this.observeSystemVpn() !== 'absent' || !this.ownsReportedActive(command)) return;
      await this.stop();
      if (this.command === command && this.currentState() === 'stopping') await this.refresh();
    } finally { if (this.systemVpnCheckGeneration === command) this.systemVpnCheckGeneration = undefined; }
  }

  async start(groupIndex: number, timeoutMs: number, listenerConsent: boolean = false): Promise<VpnControlClientState> {
    if (this.recovery !== undefined || this.current !== 'idle' || this.command !== undefined) return this.current;
    let id: string;
    try { id = this.ports.newId(); } catch (_) { return this.current; }
    if (!validVpnRequestId(id)) return this.current;
    const command: VpnControlCommand = { version: 2, id, action: 'start', groupIndex, timeoutMs, listenerConsent };
    if (!validVpnCommand(command)) return this.current;
    this.command = command;
    this.current = 'starting';
    this.startPending = true;
    // A new process cannot assume an older extension or journal is gone.
    // Retain preparation so stop cannot overwrite an unreconciled old command.
    let reconcileRejected = false;
    const write = Promise.resolve().then(async (): Promise<boolean> => {
      try {
        if (!await this.ports.reconcileStart()) throw new Error('VPN state unavailable');
      } catch (error) {
        // A failed or throwing reconciliation describes an unknown prior VPN
        // or journal state; it must not be conflated with a failed write of
        // this request (which owns nothing and may retry).
        reconcileRejected = true;
        throw error;
      }
      if (this.stopRequested) return false;
      this.mayHaveWritten = true; // a rejected write can still have committed
      await this.ports.writeCommand(command);
      return true;
    });
    this.startWrite = write;
    try {
      const written = await write;
      if (!written) return this.current;
      if (this.stopRequested) return this.current;
      const dispatch = Promise.resolve().then((): Promise<void> => this.ports.startExtension());
      this.startDispatch = dispatch;
      await dispatch;
      if (!this.stopRequested && this.currentState() === 'starting') {
        let approved = false;
        try {
          approved = await this.ports.confirmListenerGeneration?.(command,
            (): boolean => !this.stopRequested && this.current === 'starting' && this.command === command) === true;
        } catch (_) { /* unknown outcome still requires stop */ }
        if ((!approved || this.currentState() === 'uncertain') && !this.stopRequested) {
          this.current = 'uncertain';
          // Approval may have committed despite a rejected or lost response.
          // Ask the owning extension to stop without claiming cleanup ended.
          void this.stop();
        }
      } else if (!this.stopRequested && this.currentState() === 'uncertain') {
        // An uncertain report can arrive while extension dispatch is still
        // pending. Do not approve that request after uncertainty is known.
        void this.stop();
      }
      return this.current;
    } catch (_) {
      // A rejected write or dispatch may already have taken effect. A rejected
      // reconciliation precedes every write of this request; without a write
      // this request owns nothing, so it is released for a fresh retry. An
      // unknown prior state (rejected reconciliation) is never reusable: the
      // client cannot verify the old generation is gone and reports uncertainty.
      if (!this.stopRequested) {
        if (this.mayHaveWritten || reconcileRejected) this.current = 'uncertain';
        else { this.command = undefined; this.current = 'idle'; }
      }
      return this.current;
    } finally { this.startPending = false; }
  }

  stop(): Promise<VpnControlClientState> {
    if (this.stopTask !== undefined) return this.stopTask;
    if (this.forceReconcile !== undefined) return this.forceReconcile;
    if (this.command === undefined || this.current === 'idle') return Promise.resolve(this.current);
    if (this.current === 'cancelled') return Promise.resolve(this.current);
    this.stopRequested = true;
    this.current = 'stopping';
    const previous = this.command;
    const command: VpnControlCommand = { version: 2, id: previous.id, action: 'stop', groupIndex: previous.groupIndex,
      timeoutMs: previous.timeoutMs, listenerConsent: previous.listenerConsent };
    const pendingStartWrite = this.startWrite;
    // If start may already be visible, request cancellation even while a
    // terminal journal write is contended or pending. It remains only a hint.
    const earlyHint = this.mayHaveWritten ?
      Promise.resolve().then((): Promise<void> => this.ports.signalStop(command.id)).catch((): void => {}) : undefined;
    const task = Promise.resolve().then(async (): Promise<VpnControlClientState> => {
      // A failed first write may still have committed; the later stop write
      // must be ordered after it, even when the earlier result is uncertain.
      let stoppedBeforeWrite = false;
      if (pendingStartWrite !== undefined) {
        try { stoppedBeforeWrite = (await pendingStartWrite) === false; } catch (_) {}
      }
      if (!this.mayHaveWritten) {
        // Only a successful prior reconciliation can resolve startWrite to
        // false. A rejected reconciliation leaves the older owner unknown.
        this.current = stoppedBeforeWrite ? 'cancelled' : 'uncertain';
        return this.current;
      }
      try {
        if (earlyHint === undefined) {
          void Promise.resolve().then((): Promise<void> => this.ports.signalStop(command.id)).catch((): void => {});
        }
        await this.ports.writeCommand(command);
        await this.ports.signalStop(command.id);
        this.stopCommandSignaled = true;
        // Even without this client's dispatch, an older extension might have
        // polled the start command. Await an authoritative terminal report.
        if (this.startDispatch === undefined && !this.recoveredActive) this.current = 'uncertain';
      } catch (_) {
        if (this.current !== 'cancelled') this.current = 'uncertain';
      }
      return this.current;
    });
    this.stopTask = task;
    void task.then((): void => { if (this.stopTask === task) this.stopTask = undefined; },
      (): void => { if (this.stopTask === task) this.stopTask = undefined; });
    return task;
  }

  async refresh(): Promise<VpnControlClientState> {
    if (this.command === undefined) return this.current;
    if (this.forceReconcile !== undefined) return this.current;
    const id = this.command.id;
    this.refreshCount++;
    try {
      const value = await this.ports.readStatus();
      if (this.command?.id !== id) return this.current;
      if (value === undefined) {
        // A missing terminal report after a signaled stop cannot be waited
        // out; let independent reconciliation settle the stop.
        if (this.current === 'stopping' && this.stopCommandSignaled && !this.startPending) {
          return await this.confirmCancelled(true);
        }
        return this.current;
      }
      // A status belonging to a distinct, syntactically valid request is
      // stale even when its remaining fields are malformed.
      if (typeof value.id === 'string' && validVpnRequestId(value.id) && value.id !== id) return this.current;
      if (!validVpnStatus(value)) { this.current = 'uncertain'; return this.current; }
      // A stopped request is never revived by a late report. Likewise a
      // delayed starting report cannot overwrite active or uncertain state.
      if (this.current === 'cancelled' || this.current === 'unavailable') return this.current;
      switch (value.phase) {
        case 'starting': {
          if (this.current === 'stopping' && this.stopCommandSignaled && !this.startPending) {
            // The extension may have died before replacing its last starting
            // report. Let the independent system check settle this stop.
            return await this.confirmCancelled(true);
          }
          break;
        }
        case 'active': {
          if (!this.stopRequested && this.current === 'starting') {
            this.current = 'reported-active';
            void this.checkSystemVpn(this.command, false);
          } else if (this.current === 'stopping' && this.stopCommandSignaled && !this.startPending) {
            // The extension may have died before replacing its last active
            // report. Let the independent system check settle this stop.
            return await this.confirmCancelled(true);
          }
          break;
        }
        case 'cancelled': return await this.confirmCancelled();
        case 'unavailable':
          // The journal cannot prove that a rejected write, a previously
          // dispatched extension, or an earlier owner had no side effects.
          // Never turn uncertainty or a pending stop into a reusable state.
          this.current = 'uncertain';
          break;
        case 'uncertain':
          // After an explicit stop, an uncertain extension report is the final
          // report of a dispatched session; only independent reconciliation
          // (stop this extension, then inspect the system VPN) may narrow it.
          // Without a stop request the unknown start stays uncertain.
          if (this.stopRequested) return await this.confirmCancelled();
          this.current = 'uncertain';
          break;
      }
      return this.current;
    } catch (_) {
      if (this.command?.id === id && this.current !== 'cancelled' && this.current !== 'unavailable') this.current = 'uncertain';
      return this.current;
    } finally { this.refreshCount--; }
  }

  private confirmCancelled(keepStoppingOnFailure: boolean = false): Promise<VpnControlClientState> {
    if (this.stopReconcile !== undefined) return this.stopReconcile;
    this.stopRequested = true;
    this.current = 'stopping';
    const pendingWrite = this.startWrite;
    const pendingDispatch = this.startDispatch;
    const pendingStop = this.stopTask;
    const task = Promise.resolve().then(async (): Promise<VpnControlClientState> => {
      try {
        if (pendingWrite !== undefined) await pendingWrite;
        if (pendingDispatch !== undefined) await pendingDispatch;
        // An earlier notification failure may be resolved by the later
        // matching extension acknowledgement and independent reconciliation.
        if (pendingStop !== undefined) await pendingStop;
        if (!await this.ports.reconcileStop()) throw new Error('stop unavailable');
        this.current = 'cancelled';
      } catch (_) { if (!keepStoppingOnFailure) this.current = 'uncertain'; }
      return this.current;
    });
    this.stopReconcile = task;
    void task.then((): void => { if (this.stopReconcile === task) this.stopReconcile = undefined; },
      (): void => { if (this.stopReconcile === task) this.stopReconcile = undefined; });
    return task;
  }

  /** An explicit user action, never automatic. Independently reconciles an
   * uncertain or wedged-stopping generation: best-effort journal cleanup,
   * then an authoritative extension stop with system VPN confirmation, and a
   * forced extension stop when the graceful path cannot observe a clear
   * system. Only a verified outcome reopens the client for a fresh start;
   * failure keeps the honest uncertainty. */
  recoverFromUncertain(): Promise<VpnControlClientState> {
    if (this.forceReconcile !== undefined) return this.forceReconcile;
    if ((this.current !== 'uncertain' && this.current !== 'stopping') || this.startPending || this.refreshCount !== 0 ||
      this.stopTask !== undefined || this.stopReconcile !== undefined) return Promise.resolve(this.current);
    const task = this.reconcileUncertain();
    this.forceReconcile = task;
    void task.then((): void => { if (this.forceReconcile === task) this.forceReconcile = undefined; },
      (): void => { if (this.forceReconcile === task) this.forceReconcile = undefined; });
    return task;
  }

  /** Exclusive owner of the state while running: stop, refresh and startup
   * recovery are held off so they cannot interleave mutations. */
  private async reconcileUncertain(): Promise<VpnControlClientState> {
    try {
      try { await this.ports.reconcileStart(); } catch (_) { /* an unreadable prior shape is not fatal */ }
      let settled = false;
      try { settled = await this.ports.reconcileStop(); } catch (_) { settled = false; }
      if (!settled && this.ports.forceStopGeneration !== undefined) {
        try { settled = await this.ports.forceStopGeneration(); } catch (_) { settled = false; }
      }
      if (!settled) return this.current;
    } catch (_) { return this.current; }
    this.command = undefined;
    this.current = 'idle';
    this.startWrite = undefined;
    this.startDispatch = undefined;
    this.mayHaveWritten = false;
    this.stopRequested = false;
    this.stopCommandSignaled = false;
    this.recoveredActive = false;
    this.vpnSeenGeneration = undefined;
    this.systemVpnCheckGeneration = undefined;
    return this.current;
  }

  /** Reuse is an explicit UI action, never automatic. Journal entries are not
   * cleared; the next start must reconcile system and prior journal again. */
  reset(): boolean {
    if ((this.current !== 'cancelled' && this.current !== 'unavailable') || this.startPending ||
      this.stopTask !== undefined || this.stopReconcile !== undefined || this.refreshCount !== 0) return false;
    this.command = undefined;
    this.startWrite = undefined;
    this.startDispatch = undefined;
    this.mayHaveWritten = false;
    this.stopRequested = false;
    this.stopCommandSignaled = false;
    this.recoveredActive = false;
    this.vpnSeenGeneration = undefined;
    this.current = 'idle';
    return true;
  }
}
