/** Automatic VPN self-repair supervisor. Pure decision logic: the owner
 * (the connection page) reports user actions and phase observations, and
 * executes the returned actions. No timers or platform access live here.
 *
 * Policy confirmed by the app owner:
 * - A connection the user started (or a live session reattached at startup)
 *   is the user's connect intent; losing it without an explicit user stop
 *   is an incident that must repair itself.
 * - Per incident the schedule is one immediate action, then bounded backoff
 *   (3 s, 10 s, 30 s). A confirmed active connection ends the incident.
 * - Wedged uncertain/stopping states are force-reconciled automatically
 *   before reconnecting; nothing bypasses preflight, consent or journal
 *   reconciliation — every reconnect runs the full user-facing start path.
 * - Repair is capped so a flapping system can never loop forever. */

export type SelfRepairPhase = 'unverified' | 'starting' | 'reported-active' | 'stopping' |
  'cancelled' | 'unavailable' | 'uncertain';

export type SelfRepairActionKind = 'session-check' | 'reconcile' | 'reconnect';

export interface SelfRepairAction {
  kind: SelfRepairActionKind;
  delayMs: number;
  /** 1-based position within the current incident's schedule. */
  attempt: number;
  total: number;
}

export interface SelfRepairInputs {
  phase: SelfRepairPhase;
  /** Uncertain without a current request id: a read-only session check may
   * reattach to a live session or clear a stale journal report. */
  sessionCheckRetryable: boolean;
  /** Uncertain holding a request id, or a stopping state whose every stop
   * task has settled: only forced reconciliation can make progress. */
  wedged: boolean;
  /** All reconnect prerequisites hold right now (profile ready, controls
   * available, panel startable). When false the supervisor waits. */
  reconnectReady: boolean;
}

/** Immediate first action, then bounded backoff. */
export const SELF_REPAIR_SCHEDULE_MS: number[] = [0, 3000, 10000, 30000];
/** Repair incidents that ended with a restored connection, allowed without
 * an explicit user connect in between. */
export const MAX_SELF_REPAIR_CYCLES: number = 10;

export class VpnSelfRepair {
  private readonly schedule: number[];
  private intentConnected: boolean = false;
  private attemptsUsed: number = 0;
  private incidentDirty: boolean = false;
  private repairCycles: number = 0;

  constructor(schedule: number[] = SELF_REPAIR_SCHEDULE_MS) {
    this.schedule = schedule.slice();
  }

  /** The user asked to connect, or a live session was reattached at startup:
   * the connect intent is active and the incident budget is fresh. */
  noteUserConnect(): void {
    this.intentConnected = true;
    this.attemptsUsed = 0;
    this.incidentDirty = false;
    this.repairCycles = 0;
  }

  /** The user explicitly stopped or force-stopped: the disconnect intent is
   * final and no repair may run until the next user connect. */
  noteUserDisconnect(): void {
    this.intentConnected = false;
    this.attemptsUsed = 0;
    this.incidentDirty = false;
  }

  /** A confirmed active connection: the incident (if any) is over and, when
   * repair work was dispatched to get here, it counts as one restored
   * connection toward the long-term cap. */
  noteConnectionEstablished(): void {
    if (this.intentConnected && this.incidentDirty) this.repairCycles++;
    this.attemptsUsed = 0;
    this.incidentDirty = false;
  }

  /** The owner dispatched a repair action; its outcome decides the next. */
  noteRepairDispatched(): void {
    this.attemptsUsed++;
    this.incidentDirty = true;
  }

  /** A repair reconnect was accepted and is starting: the incident budget
   * refreshes, but the long-term cycle counter keeps counting. */
  noteRepairProgress(): void {
    this.attemptsUsed = 0;
  }

  /** True when the current incident's schedule is exhausted. */
  get givenUp(): boolean {
    return this.intentConnected && this.attemptsUsed >= this.schedule.length;
  }

  get attemptsRemaining(): number {
    if (!this.intentConnected) return 0;
    return Math.max(0, this.schedule.length - this.attemptsUsed);
  }

  decide(inputs: SelfRepairInputs): SelfRepairAction | undefined {
    if (!this.intentConnected) return undefined;
    if (inputs.phase === 'reported-active' || inputs.phase === 'starting') return undefined;
    if (this.attemptsUsed >= this.schedule.length) return undefined;
    if (this.repairCycles >= MAX_SELF_REPAIR_CYCLES) return undefined;
    const attempt = this.attemptsUsed + 1;
    const delayMs = this.schedule[this.attemptsUsed];
    const total = this.schedule.length;
    if (inputs.sessionCheckRetryable) {
      return { kind: 'session-check', delayMs, attempt, total };
    }
    if (inputs.wedged) {
      return { kind: 'reconcile', delayMs, attempt, total };
    }
    if (inputs.phase === 'cancelled' || inputs.phase === 'unavailable' ||
      inputs.phase === 'unverified') {
      if (!inputs.reconnectReady) return undefined;
      return { kind: 'reconnect', delayMs, attempt, total };
    }
    // A stopping state that has not settled, or an unclassifiable shape:
    // wait for the next observation instead of acting on incomplete facts.
    return undefined;
  }
}
