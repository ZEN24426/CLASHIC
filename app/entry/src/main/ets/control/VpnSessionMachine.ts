import { formatError, makeError } from './types.ts';
import type { ControlError, ControlVpnState } from './types.ts';

export interface VpnAdapterResult {
  ok: boolean;
  error?: ControlError;
}

export interface VpnRuntimeAdapter {
  supportsHotReload(): boolean;
  activateProfile(profileId: string): VpnAdapterResult;
  start(profileId: string, timeoutMs: number): VpnAdapterResult;
  stop(timeoutMs: number): VpnAdapterResult;
  reload(profileId: string, timeoutMs: number): VpnAdapterResult;
  discardTun(runId: number, tunFd: number): void;
  isActuallyRunning(): boolean;
  currentActiveProfileId(): string | null;
}

export interface VpnTransitionResult {
  ok: boolean;
  runId: number;
  state: ControlVpnState;
  activeProfileId: string | null;
  selectedProfileId: string | null;
  usedHotReload: boolean;
  rolledBack: boolean;
  discardedStaleTun: boolean;
  error: ControlError | null;
}

/**
 * FlClash-inspired lock-free VPN session state machine.
 * Invariants:
 * - 8 observable sub-stages: Idle, PreparingVpn, TunReady, CoreStarting, Running, Switching, Stopping, Error
 * - Monotonic runId invalidates superseded flows and explicitly calls discardTun(runId, tunFd)
 * - canEditOrImport() and canSwitchProfile() are ALWAYS true (never reverse-locks UI)
 */
export class VpnSessionMachine {
  private readonly adapter: VpnRuntimeAdapter;
  private readonly defaultTimeoutMs: number;
  private _nextRunId: number = 0;
  private _intentRunId: number = 0;
  private _wantRunning: boolean = false;
  private _activeTransition: ControlVpnState | null = null;
  private _transitionRunId: number = 0;
  private _pendingTunFd: number = -1;
  private _liveRunId: number = 0;
  private _liveProfileId: string | null = null;
  private _selectedProfileId: string | null = null;
  private _state: ControlVpnState = 'Idle';
  private _lastError: ControlError | null = null;
  private _switchInProgress: boolean = false;

  constructor(adapter: VpnRuntimeAdapter, defaultTimeoutMs: number = 10000) {
    this.adapter = adapter;
    this.defaultTimeoutMs = defaultTimeoutMs > 0 ? defaultTimeoutMs : 10000;
  }

  get state(): ControlVpnState { return this._state; }
  get currentRunId(): number { return this._intentRunId; }
  get activeProfileId(): string | null { return this._liveProfileId ?? this._selectedProfileId; }
  get selectedProfileId(): string | null { return this._selectedProfileId; }
  get lastError(): ControlError | null { return this._lastError; }

  canEditOrImportProfile(): boolean { return true; }
  canSwitchProfile(): boolean { return true; }

  isRunCurrent(runId: number): boolean {
    return runId > 0 && this._intentRunId === runId && this._wantRunning;
  }

  deriveState(): ControlVpnState {
    if (this._activeTransition !== null) return this._activeTransition;
    if (this._liveProfileId !== null) {
      return this._wantRunning && this._liveRunId === this._intentRunId ? 'Running' : 'Stopping';
    }
    if (this._lastError !== null) return 'Error';
    if (this._wantRunning) return 'PreparingVpn';
    return 'Idle';
  }

  private mintRunId(wantRunning: boolean): number {
    this._nextRunId++;
    this._intentRunId = this._nextRunId;
    this._wantRunning = wantRunning;
    return this._intentRunId;
  }

  private discardPendingTun(runId: number): void {
    if (this._pendingTunFd >= 0) {
      const fd = this._pendingTunFd;
      this._pendingTunFd = -1;
      try { this.adapter.discardTun(runId, fd); } catch (_) { /* best effort */ }
    }
  }

  beginStart(profileId: string): VpnTransitionResult {
    if (this._transitionRunId > 0) this.discardPendingTun(this._transitionRunId);
    if (!profileId || profileId.length === 0) {
      const rid = this.mintRunId(false);
      this._activeTransition = null;
      this._transitionRunId = 0;
      this._lastError = makeError('VPN_EMPTY_PROFILE', 'Cannot start VPN without a profile id');
      this._state = 'Error';
      return { ok: false, runId: rid, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: this._lastError };
    }
    const rid = this.mintRunId(true);
    this._selectedProfileId = profileId;
    this._lastError = null;
    this._activeTransition = 'PreparingVpn';
    this._transitionRunId = rid;
    this._state = 'PreparingVpn';
    return { ok: true, runId: rid, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: null };
  }

  markTunReady(runId: number, tunFd: number): VpnTransitionResult {
    if (!this.isRunCurrent(runId)) {
      if (tunFd >= 0) {
        try { this.adapter.discardTun(runId, tunFd); } catch (_) { /* best effort */ }
      }
      const err = makeError('VPN_STALE_RUN_DISCARDED', 'TUN arrived for cancelled or superseded runId', `runId=${runId}, current=${this._intentRunId}`);
      return { ok: false, runId, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: false, discardedStaleTun: true, error: err };
    }
    this._pendingTunFd = tunFd;
    this._activeTransition = 'TunReady';
    this._transitionRunId = runId;
    this._state = 'TunReady';
    return { ok: true, runId, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: null };
  }

  markCoreStarting(runId: number): VpnTransitionResult {
    if (!this.isRunCurrent(runId)) {
      this.discardPendingTun(runId);
      const err = makeError('VPN_STALE_RUN_DISCARDED', 'Core start aborted for superseded runId', `runId=${runId}`);
      return { ok: false, runId, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: false, discardedStaleTun: true, error: err };
    }
    this._activeTransition = 'CoreStarting';
    this._transitionRunId = runId;
    this._state = 'CoreStarting';
    return { ok: true, runId, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: null };
  }

  completeCoreStart(runId: number, profileId: string, tunFd: number = -1): VpnTransitionResult {
    const effFd = tunFd >= 0 ? tunFd : this._pendingTunFd;
    if (!this.isRunCurrent(runId)) {
      if (effFd >= 0) {
        try { this.adapter.discardTun(runId, effFd); } catch (_) { /* best effort */ }
      }
      if (this._pendingTunFd === effFd) this._pendingTunFd = -1;
      try { this.adapter.stop(this.defaultTimeoutMs); } catch (_) { /* best effort */ }
      const err = makeError('VPN_STALE_RUN_DISCARDED', 'Core finished starting after runId invalidated', `runId=${runId}, current=${this._intentRunId}`);
      return { ok: false, runId, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: false, discardedStaleTun: effFd >= 0, error: err };
    }
    this._pendingTunFd = -1;
    this._activeTransition = null;
    this._transitionRunId = 0;
    this._liveRunId = runId;
    this._liveProfileId = profileId || this._selectedProfileId;
    if (profileId) this._selectedProfileId = profileId;
    this._lastError = null;
    this._state = 'Running';
    return { ok: true, runId, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: null };
  }

  failTransition(runId: number, err: ControlError): VpnTransitionResult {
    if (runId !== this._intentRunId) {
      return { ok: false, runId, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: err };
    }
    this.discardPendingTun(runId);
    try { this.adapter.stop(this.defaultTimeoutMs); } catch (_) { /* best effort */ }
    this._wantRunning = false;
    this._activeTransition = null;
    this._transitionRunId = 0;
    this._liveRunId = 0;
    this._liveProfileId = null;
    this._lastError = err;
    this._state = 'Error';
    return { ok: false, runId, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: err };
  }

  stop(timeoutMs: number = -1): VpnTransitionResult {
    const effTimeout = timeoutMs > 0 ? timeoutMs : this.defaultTimeoutMs;
    if (this._transitionRunId > 0) this.discardPendingTun(this._transitionRunId);
    const rid = this.mintRunId(false);
    this._activeTransition = 'Stopping';
    this._transitionRunId = rid;
    this._state = 'Stopping';
    const res = this.adapter.stop(effTimeout);
    this._activeTransition = null;
    this._transitionRunId = 0;
    this._liveRunId = 0;
    this._liveProfileId = null;
    if (!res.ok) {
      this._lastError = res.error ?? makeError('VPN_STOP_FAILED', 'Failed to stop VPN');
      this._state = 'Error';
      return { ok: false, runId: rid, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: this._lastError };
    }
    this._lastError = null;
    this._state = 'Idle';
    return { ok: true, runId: rid, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: null };
  }

  handleWatchdogTimeout(reason: string): VpnTransitionResult {
    if (this._transitionRunId > 0) this.discardPendingTun(this._transitionRunId);
    const rid = this.mintRunId(false);
    try { this.adapter.stop(this.defaultTimeoutMs); } catch (_) { /* best effort */ }
    this._activeTransition = null;
    this._transitionRunId = 0;
    this._liveRunId = 0;
    this._liveProfileId = null;
    this._lastError = makeError('VPN_WATCHDOG_TIMEOUT', 'VPN operation timed out and was cleaned up', reason);
    this._state = 'Error';
    return { ok: false, runId: rid, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: this._lastError };
  }

  switchProfile(targetId: string, autoRollback: boolean = true, keepSelectionOnFailure: boolean = true): VpnTransitionResult {
    if (!targetId) {
      const err = makeError('VPN_EMPTY_PROFILE', 'Target profile id is empty');
      this._lastError = err;
      return { ok: false, runId: this._intentRunId, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: err };
    }
    const prevLive = this._liveProfileId ?? this._selectedProfileId;
    if (this._state !== 'Running' && this._state !== 'Switching') {
      if (this._transitionRunId > 0) this.discardPendingTun(this._transitionRunId);
      const rid = this.mintRunId(false);
      this._activeTransition = null;
      this._transitionRunId = 0;
      this._selectedProfileId = targetId;
      const act = this.adapter.activateProfile(targetId);
      if (!act.ok) {
        this._lastError = act.error ?? makeError('VPN_ACTIVATE_FAILED', 'Failed to activate profile', targetId);
        this._state = 'Error';
        return { ok: false, runId: rid, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: this._lastError };
      }
      this._lastError = null;
      this._state = 'Idle';
      return { ok: true, runId: rid, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: null };
    }

    if (this._switchInProgress) {
      return { ok: false, runId: this._intentRunId, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: makeError('VPN_SWITCH_BUSY', 'Another profile switch is already in flight', targetId) };
    }

    this._switchInProgress = true;
    const rid = this.mintRunId(true);
    this._selectedProfileId = targetId;
    this._activeTransition = 'Switching';
    this._transitionRunId = rid;
    this._state = 'Switching';
    try {
      if (this.adapter.supportsHotReload()) {
        const reloaded = this.adapter.reload(targetId, this.defaultTimeoutMs);
        if (reloaded.ok) {
          this._activeTransition = null;
          this._transitionRunId = 0;
          this._liveRunId = rid;
          this._liveProfileId = targetId;
          this._lastError = null;
          this._state = 'Running';
          return { ok: true, runId: rid, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: true, rolledBack: false, discardedStaleTun: false, error: null };
        }
      }
      const stopRes = this.adapter.stop(this.defaultTimeoutMs);
      if (!stopRes.ok) {
        const err = stopRes.error ?? makeError('VPN_SWITCH_STOP_FAILED', 'Failed to stop previous core before switch', targetId);
        this._activeTransition = null;
        this._transitionRunId = 0;
        this._liveRunId = 0;
        this._liveProfileId = null;
        this._lastError = err;
        this._state = 'Error';
        return { ok: false, runId: rid, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: err };
      }
      const actRes = this.adapter.activateProfile(targetId);
      const startRes = actRes.ok ? this.adapter.start(targetId, this.defaultTimeoutMs) : actRes;
      if (!startRes.ok) {
        const cause = startRes.error ?? makeError('VPN_SWITCH_START_FAILED', 'Failed to start target profile', targetId);
        if (autoRollback && prevLive) {
          this.adapter.activateProfile(prevLive);
          const restored = this.adapter.start(prevLive, this.defaultTimeoutMs);
          if (restored.ok) {
            this._activeTransition = null;
            this._transitionRunId = 0;
            this._liveRunId = rid;
            this._liveProfileId = prevLive;
            if (!keepSelectionOnFailure) this._selectedProfileId = prevLive;
            this._lastError = makeError('VPN_SWITCH_ROLLED_BACK', 'Switch failed; rolled back to previous profile', formatError(cause));
            this._state = 'Running';
            return { ok: false, runId: rid, state: this._state, activeProfileId: prevLive, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: true, discardedStaleTun: false, error: this._lastError };
          }
        }
        this._activeTransition = null;
        this._transitionRunId = 0;
        this._liveRunId = 0;
        this._liveProfileId = null;
        if (!keepSelectionOnFailure && prevLive) this._selectedProfileId = prevLive;
        this._lastError = cause;
        this._state = 'Error';
        return { ok: false, runId: rid, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: cause };
      }
      this._activeTransition = null;
      this._transitionRunId = 0;
      this._liveRunId = rid;
      this._liveProfileId = targetId;
      this._lastError = null;
      this._state = 'Running';
      return { ok: true, runId: rid, state: this._state, activeProfileId: this.activeProfileId, selectedProfileId: this._selectedProfileId, usedHotReload: false, rolledBack: false, discardedStaleTun: false, error: null };
    } finally {
      this._switchInProgress = false;
    }
  }

  reconcile(actualRunning: boolean, activeProfileId: string | null): void {
    if (actualRunning) {
      const pid = activeProfileId || this._selectedProfileId;
      if (pid) {
        this._selectedProfileId = pid;
        this._liveProfileId = pid;
        this._liveRunId = this._wantRunning && this._intentRunId > 0 ? this._intentRunId : this.mintRunId(true);
      }
      this._activeTransition = null;
      this._transitionRunId = 0;
      this._state = 'Running';
    } else {
      this._liveRunId = 0;
      this._liveProfileId = null;
      this._activeTransition = null;
      this._transitionRunId = 0;
      if (this._state !== 'Idle' && this._state !== 'Error') {
        this._wantRunning = false;
        this._state = 'Idle';
      }
    }
  }
}
