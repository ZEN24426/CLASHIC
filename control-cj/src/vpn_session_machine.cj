package clashic_control

import std.collection.ArrayList

/**
 * Observable sub-stages for the VPN session lifecycle.
 * Refined with FlClash's "prepare VPN -> TUN ready -> core start -> running" ordering.
 */
public enum VpnSessionState <: Equatable<VpnSessionState> & ToString {
    | Idle
    | PreparingVpn
    | TunReady
    | CoreStarting
    | Running
    | Switching
    | Stopping
    | Error

    public operator func ==(rhs: VpnSessionState): Bool {
        match ((this, rhs)) {
            case (Idle, Idle) => true
            case (PreparingVpn, PreparingVpn) => true
            case (TunReady, TunReady) => true
            case (CoreStarting, CoreStarting) => true
            case (Running, Running) => true
            case (Switching, Switching) => true
            case (Stopping, Stopping) => true
            case (Error, Error) => true
            case _ => false
        }
    }

    public operator func !=(rhs: VpnSessionState): Bool {
        return !(this == rhs)
    }

    public func toString(): String {
        match (this) {
            case Idle => "Idle"
            case PreparingVpn => "PreparingVpn"
            case TunReady => "TunReady"
            case CoreStarting => "CoreStarting"
            case Running => "Running"
            case Switching => "Switching"
            case Stopping => "Stopping"
            case Error => "Error"
        }
    }
}

public class VpnAdapterResult {
    public let ok: Bool
    public let error: Option<ControlError>

    public init(ok: Bool, error!: Option<ControlError> = None) {
        this.ok = ok
        this.error = error
    }

    public static func success(): VpnAdapterResult {
        return VpnAdapterResult(true)
    }

    public static func fail(code: String, message: String, detail!: String = ""): VpnAdapterResult {
        return VpnAdapterResult(false, error: Some(ControlError(code, message, detail: detail)))
    }
}

/**
 * Abstract VPN runtime driver injected by the host (OHOS shell or unit test mock).
 * Keeps control plane completely independent from OHOS VpnExtensionAbility APIs.
 */
public interface VpnRuntimeAdapter {
    func supportsHotReload(): Bool
    func start(profileId: String, timeoutMs: Int64): VpnAdapterResult
    func stop(timeoutMs: Int64): VpnAdapterResult
    func reload(profileId: String, timeoutMs: Int64): VpnAdapterResult
    func activateProfile(profileId: String): VpnAdapterResult
    func discardTun(runId: Int64, tunFd: Int32): Unit
    func isActuallyRunning(): Bool
    func currentActiveProfileId(): Option<String>
}

/**
 * Latest desired user/system intent with a strictly monotonic generation token (runId).
 */
public class VpnDesiredIntent {
    public let runId: Int64
    public let wantRunning: Bool
    public let profileId: Option<String>

    public init(runId: Int64, wantRunning: Bool, profileId: Option<String>) {
        this.runId = runId
        this.wantRunning = wantRunning
        this.profileId = profileId
    }
}

/**
 * Actually live underlying runtime bound to a specific generation token (runId).
 */
public class VpnLiveRuntime {
    public let runId: Int64
    public let profileId: String
    public let tunFd: Int32

    public init(runId: Int64, profileId: String, tunFd!: Int32 = -1) {
        this.runId = runId
        this.profileId = profileId
        this.tunFd = tunFd
    }
}

public class VpnTransitionResult {
    public let ok: Bool
    public let runId: Int64
    public let state: VpnSessionState
    public let activeProfileId: Option<String>
    public let selectedProfileId: Option<String>
    public let usedHotReload: Bool
    public let rolledBack: Bool
    public let discardedStaleTun: Bool
    public let error: Option<ControlError>

    public init(
        ok: Bool,
        state: VpnSessionState,
        activeProfileId: Option<String>,
        runId!: Int64 = 0,
        selectedProfileId!: Option<String> = None,
        usedHotReload!: Bool = false,
        rolledBack!: Bool = false,
        discardedStaleTun!: Bool = false,
        error!: Option<ControlError> = None
    ) {
        this.ok = ok
        this.runId = runId
        this.state = state
        this.activeProfileId = activeProfileId
        this.selectedProfileId = selectedProfileId
        this.usedHotReload = usedHotReload
        this.rolledBack = rolledBack
        this.discardedStaleTun = discardedStaleTun
        this.error = error
    }
}

/**
 * Lock-free microkernel VPN session state machine inspired by FlClash invariants.
 *
 * Core invariants:
 * 1) Single-source-of-truth derived state: state is derived from desiredIntent,
 *    activeTransition, liveRuntime, and lastError — never blindly latched to Running.
 * 2) Monotonic generation token (runId): any new start/stop/switch invalidates the
 *    previous runId immediately. Late TUN descriptors from stale runIds MUST trigger
 *    adapter.discardTun(runId, tunFd) to prevent zombie tunnels.
 * 3) Zero reverse locking: importing, editing, or switching profiles is ALWAYS allowed
 *    regardless of current state (eliminates Harbor connectionSettingsEditable lock).
 * 4) Switch failure preserves user's selectedProfileId while optionally rolling back
 *    the live runtime to the previous healthy profile with readable ControlError.
 */
public class VpnSessionMachine {
    private let adapter: VpnRuntimeAdapter
    private var _nextRunId: Int64 = 0
    private var _desiredIntent: VpnDesiredIntent = VpnDesiredIntent(0, false, None)
    private var _activeTransition: Option<VpnSessionState> = None
    private var _transitionRunId: Int64 = 0
    private var _pendingTunFd: Int32 = -1
    private var _liveRuntime: Option<VpnLiveRuntime> = None
    private var _selectedProfileId: Option<String> = None
    private var _state: VpnSessionState = VpnSessionState.Idle
    private var _lastError: Option<ControlError> = None
    private var _defaultTimeoutMs: Int64
    private var _history: ArrayList<String> = ArrayList<String>()
    private var _switchInProgress: Bool = false

    public init(adapter: VpnRuntimeAdapter, defaultTimeoutMs!: Int64 = 10000) {
        this.adapter = adapter
        this._defaultTimeoutMs = if (defaultTimeoutMs > 0) { defaultTimeoutMs } else { 10000 }
    }

    public prop currentRunId: Int64 {
        get() { this._desiredIntent.runId }
    }

    public prop desiredIntent: VpnDesiredIntent {
        get() { this._desiredIntent }
    }

    public prop activeTransition: Option<VpnSessionState> {
        get() { this._activeTransition }
    }

    public prop liveRuntime: Option<VpnLiveRuntime> {
        get() { this._liveRuntime }
    }

    public prop state: VpnSessionState {
        get() { this._state }
    }

    public prop activeProfileId: Option<String> {
        get() {
            if (let Some(rt) <- this._liveRuntime) {
                return Some(rt.profileId)
            }
            return this._selectedProfileId
        }
    }

    public prop selectedProfileId: Option<String> {
        get() { this._selectedProfileId }
    }

    public prop lastError: Option<ControlError> {
        get() { this._lastError }
    }

    public func transitionHistory(): Array<String> {
        return this._history.toArray()
    }

    /**
     * Profiles are NEVER locked by VPN state (eliminates legacy Harbor connectionSettingsEditable lock).
     */
    public func canEditOrImportProfile(): Bool {
        return true
    }

    public func canSwitchProfile(): Bool {
        return true
    }

    public func isRunCurrent(runId: Int64): Bool {
        return runId > 0 && this._desiredIntent.runId == runId && this._desiredIntent.wantRunning
    }

    private func mintRunId(wantRunning: Bool, profileId: Option<String>): Int64 {
        this._nextRunId++
        let id = this._nextRunId
        this._desiredIntent = VpnDesiredIntent(id, wantRunning, profileId)
        return id
    }

    private func record(next: VpnSessionState): Unit {
        this._state = next
        this._history.add(next.toString())
    }

    /**
     * Derives the observable state from desiredIntent, activeTransition, liveRuntime, and lastError.
     * Prevents fake "Running" states when no live runtime matches the active intent.
     */
    public func deriveState(): VpnSessionState {
        if (let Some(trans) <- this._activeTransition) {
            return trans
        }
        if (let Some(rt) <- this._liveRuntime) {
            if (this._desiredIntent.wantRunning && rt.runId == this._desiredIntent.runId) {
                return VpnSessionState.Running
            }
            return VpnSessionState.Stopping
        }
        if (this._lastError.isSome()) {
            return VpnSessionState.Error
        }
        if (this._desiredIntent.wantRunning) {
            return VpnSessionState.PreparingVpn
        }
        return VpnSessionState.Idle
    }

    private func discardPendingTunIfAny(runId: Int64): Unit {
        if (this._pendingTunFd >= 0) {
            let fd = this._pendingTunFd
            this._pendingTunFd = -1
            try {
                this.adapter.discardTun(runId, fd)
            } catch (_: Exception) {
            }
        }
    }

    // ------------------------------------------------------------------
    // Step-wise FlClash-style async lifecycle APIs (generation-guarded)
    // ------------------------------------------------------------------

    /**
     * Step 1: Claims a new generation runId and enters PreparingVpn.
     * Any previous in-flight runId becomes immediately stale.
     */
    public func beginStart(profileId: String): Int64 {
        let oldRunId = this._transitionRunId
        if (oldRunId > 0) {
            this.discardPendingTunIfAny(oldRunId)
        }
        if (profileId.isEmpty()) {
            let runId = this.mintRunId(false, None)
            this._activeTransition = None
            this._transitionRunId = 0
            this._lastError = Some(ControlError("VPN_EMPTY_PROFILE", "Cannot start VPN without a profile id"))
            this.record(VpnSessionState.Error)
            return runId
        }
        let runId = this.mintRunId(true, Some(profileId))
        this._selectedProfileId = Some(profileId)
        this._lastError = None
        this._activeTransition = Some(VpnSessionState.PreparingVpn)
        this._transitionRunId = runId
        this.record(VpnSessionState.PreparingVpn)
        return runId
    }

    /**
     * Step 2: Host notifies that system VPN consent succeeded and tunFd was established.
     * If runId is stale/cancelled, IMMEDIATELY calls adapter.discardTun(runId, tunFd).
     */
    public func markTunReady(runId: Int64, tunFd: Int32): VpnTransitionResult {
        if (!this.isRunCurrent(runId)) {
            if (tunFd >= 0) {
                try {
                    this.adapter.discardTun(runId, tunFd)
                } catch (_: Exception) {
                }
            }
            return VpnTransitionResult(
                false,
                this._state,
                this.activeProfileId,
                runId: runId,
                selectedProfileId: this._selectedProfileId,
                discardedStaleTun: true,
                error: Some(ControlError("VPN_STALE_RUN_DISCARDED", "TUN arrived for cancelled or superseded runId", detail: "runId=${runId}, current=${this._desiredIntent.runId}"))
            )
        }
        this._pendingTunFd = tunFd
        this._activeTransition = Some(VpnSessionState.TunReady)
        this._transitionRunId = runId
        this.record(VpnSessionState.TunReady)
        return VpnTransitionResult(
            true,
            this._state,
            this.activeProfileId,
            runId: runId,
            selectedProfileId: this._selectedProfileId
        )
    }

    /**
     * Step 3: Enters CoreStarting phase before launching mutsumi core on the prepared TUN.
     */
    public func markCoreStarting(runId: Int64): VpnTransitionResult {
        if (!this.isRunCurrent(runId)) {
            this.discardPendingTunIfAny(runId)
            return VpnTransitionResult(
                false,
                this._state,
                this.activeProfileId,
                runId: runId,
                selectedProfileId: this._selectedProfileId,
                discardedStaleTun: true,
                error: Some(ControlError("VPN_STALE_RUN_DISCARDED", "Core start aborted for superseded runId", detail: "runId=${runId}"))
            )
        }
        this._activeTransition = Some(VpnSessionState.CoreStarting)
        this._transitionRunId = runId
        this.record(VpnSessionState.CoreStarting)
        return VpnTransitionResult(
            true,
            this._state,
            this.activeProfileId,
            runId: runId,
            selectedProfileId: this._selectedProfileId
        )
    }

    /**
     * Step 4: Commits a live runtime bound to runId.
     * Rejects and tears down if runId was superseded while core was starting.
     */
    public func completeCoreStart(runId: Int64, profileId: String, tunFd!: Int32 = -1): VpnTransitionResult {
        let effectiveFd = if (tunFd >= 0) { tunFd } else { this._pendingTunFd }
        if (!this.isRunCurrent(runId)) {
            if (effectiveFd >= 0) {
                try {
                    this.adapter.discardTun(runId, effectiveFd)
                } catch (_: Exception) {
                }
            }
            if (this._pendingTunFd == effectiveFd) {
                this._pendingTunFd = -1
            }
            try {
                let _ = this.adapter.stop(this._defaultTimeoutMs)
            } catch (_: Exception) {
            }
            return VpnTransitionResult(
                false,
                this._state,
                this.activeProfileId,
                runId: runId,
                selectedProfileId: this._selectedProfileId,
                discardedStaleTun: effectiveFd >= 0,
                error: Some(ControlError("VPN_STALE_RUN_DISCARDED", "Core finished starting after runId was invalidated", detail: "runId=${runId}, current=${this._desiredIntent.runId}"))
            )
        }
        this._pendingTunFd = -1
        this._activeTransition = None
        this._transitionRunId = 0
        this._liveRuntime = Some(VpnLiveRuntime(runId, profileId, tunFd: effectiveFd))
        this._selectedProfileId = Some(profileId)
        this._lastError = None
        this.record(VpnSessionState.Running)
        return VpnTransitionResult(
            true,
            this._state,
            this.activeProfileId,
            runId: runId,
            selectedProfileId: this._selectedProfileId
        )
    }

    /**
     * Fails an in-flight runId transition cleanly, releasing any pending TUN fd and clearing live state.
     * Ignores stale failures from already-superseded runIds.
     */
    public func failTransition(runId: Int64, err: ControlError): VpnTransitionResult {
        if (runId != this._desiredIntent.runId) {
            return VpnTransitionResult(
                false,
                this._state,
                this.activeProfileId,
                runId: runId,
                selectedProfileId: this._selectedProfileId,
                error: Some(err)
            )
        }
        this.discardPendingTunIfAny(runId)
        try {
            let _ = this.adapter.stop(this._defaultTimeoutMs)
        } catch (_: Exception) {
        }
        this._desiredIntent = VpnDesiredIntent(runId, false, this._selectedProfileId)
        this._activeTransition = None
        this._transitionRunId = 0
        this._liveRuntime = None
        this._lastError = Some(err)
        this.record(VpnSessionState.Error)
        return VpnTransitionResult(
            false,
            this._state,
            this.activeProfileId,
            runId: runId,
            selectedProfileId: this._selectedProfileId,
            error: Some(err)
        )
    }

    // ------------------------------------------------------------------
    // High-level convenience methods (drive the same sub-stages & runId)
    // ------------------------------------------------------------------

    public func start(profileId: String, timeoutMs!: Int64 = -1, tunFd!: Int32 = -1): VpnTransitionResult {
        if (profileId.isEmpty()) {
            let err = ControlError("VPN_EMPTY_PROFILE", "Cannot start VPN without a profile id")
            this._lastError = Some(err)
            this.record(VpnSessionState.Error)
            return VpnTransitionResult(false, this._state, this.activeProfileId, selectedProfileId: this._selectedProfileId, error: Some(err))
        }
        let effTimeout = if (timeoutMs > 0) { timeoutMs } else { this._defaultTimeoutMs }
        let runId = this.beginStart(profileId)

        if (tunFd >= 0) {
            let tunRes = this.markTunReady(runId, tunFd)
            if (!tunRes.ok) {
                return tunRes
            }
        }
        let coreStage = this.markCoreStarting(runId)
        if (!coreStage.ok) {
            return coreStage
        }

        try {
            let actRes = this.adapter.activateProfile(profileId)
            if (!actRes.ok) {
                let err = actRes.error ?? ControlError("VPN_ACTIVATE_FAILED", "Failed to activate profile", detail: profileId)
                return this.failTransition(runId, err)
            }

            let startRes = this.adapter.start(profileId, effTimeout)
            if (!startRes.ok) {
                let err = startRes.error ?? ControlError("VPN_START_FAILED", "Failed to start VPN core", detail: profileId)
                return this.failTransition(runId, err)
            }

            return this.completeCoreStart(runId, profileId, tunFd: tunFd)
        } catch (ex: Exception) {
            let err = ControlError("VPN_START_EXCEPTION", "Exception while starting VPN", detail: ex.message)
            return this.failTransition(runId, err)
        }
    }

    public func stop(timeoutMs!: Int64 = -1): VpnTransitionResult {
        let effTimeout = if (timeoutMs > 0) { timeoutMs } else { this._defaultTimeoutMs }
        let prevTransRunId = this._transitionRunId
        if (prevTransRunId > 0) {
            this.discardPendingTunIfAny(prevTransRunId)
        }
        let stopRunId = this.mintRunId(false, this._selectedProfileId)
        this._activeTransition = Some(VpnSessionState.Stopping)
        this._transitionRunId = stopRunId
        this.record(VpnSessionState.Stopping)
        try {
            let res = this.adapter.stop(effTimeout)
            if (!res.ok) {
                let err = res.error ?? ControlError("VPN_STOP_FAILED", "Failed to stop VPN core")
                this._activeTransition = None
                this._transitionRunId = 0
                this._liveRuntime = None
                this._lastError = Some(err)
                this.record(VpnSessionState.Error)
                return VpnTransitionResult(false, this._state, this.activeProfileId, runId: stopRunId, selectedProfileId: this._selectedProfileId, error: Some(err))
            }
            this._activeTransition = None
            this._transitionRunId = 0
            this._liveRuntime = None
            this._lastError = None
            this.record(VpnSessionState.Idle)
            return VpnTransitionResult(true, this._state, this.activeProfileId, runId: stopRunId, selectedProfileId: this._selectedProfileId)
        } catch (ex: Exception) {
            let err = ControlError("VPN_STOP_EXCEPTION", "Exception while stopping VPN", detail: ex.message)
            this._activeTransition = None
            this._transitionRunId = 0
            this._liveRuntime = None
            this._lastError = Some(err)
            this.record(VpnSessionState.Error)
            return VpnTransitionResult(false, this._state, this.activeProfileId, runId: stopRunId, selectedProfileId: this._selectedProfileId, error: Some(err))
        }
    }

    /**
     * Triggered when an external watchdog detects a hung transition.
     * Invalidates current runId, releases pending TUN fd, stops runtime, and enters Error.
     */
    public func handleWatchdogTimeout(reason: String): VpnTransitionResult {
        let oldRunId = this._transitionRunId
        if (oldRunId > 0) {
            this.discardPendingTunIfAny(oldRunId)
        }
        let wdRunId = this.mintRunId(false, this._selectedProfileId)
        let err = ControlError("VPN_WATCHDOG_TIMEOUT", "VPN operation timed out and was cleaned up", detail: reason)
        try {
            let _ = this.adapter.stop(this._defaultTimeoutMs)
        } catch (_: Exception) {
        }
        this._activeTransition = None
        this._transitionRunId = 0
        this._liveRuntime = None
        this._lastError = Some(err)
        this.record(VpnSessionState.Error)
        return VpnTransitionResult(false, this._state, this.activeProfileId, runId: wdRunId, selectedProfileId: this._selectedProfileId, error: Some(err))
    }

    /**
     * Lock-free serial profile switch usable from ANY state (Idle, PreparingVpn, Running, Switching, Error).
     * When Running:
     *   1) Prefers hot reload if adapter.supportsHotReload() returns true.
     *   2) Otherwise performs atomic stop -> activate target -> start target.
     *   3) On failure:
     *      - If keepSelectionOnFailure is true (FlClash style), selectedProfileId stays targetId
     *        so the user sees which switch failed without silent revert.
     *      - If autoRollback is true, attempts to restore previous healthy runtime profile.
     */
    public func switchProfile(
        targetId: String,
        timeoutMs!: Int64 = -1,
        autoRollback!: Bool = true,
        keepSelectionOnFailure!: Bool = false
    ): VpnTransitionResult {
        if (targetId.isEmpty()) {
            let err = ControlError("VPN_EMPTY_PROFILE", "Target profile id is empty")
            this._lastError = Some(err)
            return VpnTransitionResult(false, this._state, this.activeProfileId, runId: this._desiredIntent.runId, selectedProfileId: this._selectedProfileId, error: Some(err))
        }

        let effTimeout = if (timeoutMs > 0) { timeoutMs } else { this._defaultTimeoutMs }
        let prevState = this._state
        let prevLiveProfile = if (let Some(rt) <- this._liveRuntime) { Some(rt.profileId) } else { this._selectedProfileId }

        // Not currently running: activate immediately without blocking
        if (prevState != VpnSessionState.Running && prevState != VpnSessionState.Switching) {
            let oldRunId = this._transitionRunId
            if (oldRunId > 0) {
                this.discardPendingTunIfAny(oldRunId)
            }
            let actRunId = this.mintRunId(false, Some(targetId))
            this._activeTransition = None
            this._transitionRunId = 0
            this._selectedProfileId = Some(targetId)
            try {
                let actRes = this.adapter.activateProfile(targetId)
                if (!actRes.ok) {
                    let err = actRes.error ?? ControlError("VPN_ACTIVATE_FAILED", "Failed to activate profile", detail: targetId)
                    this._lastError = Some(err)
                    this.record(VpnSessionState.Error)
                    return VpnTransitionResult(false, this._state, this.activeProfileId, runId: actRunId, selectedProfileId: this._selectedProfileId, error: Some(err))
                }
                this._lastError = None
                this.record(VpnSessionState.Idle)
                return VpnTransitionResult(true, this._state, this.activeProfileId, runId: actRunId, selectedProfileId: this._selectedProfileId)
            } catch (ex: Exception) {
                let err = ControlError("VPN_ACTIVATE_EXCEPTION", "Exception while activating profile", detail: ex.message)
                this._lastError = Some(err)
                this.record(VpnSessionState.Error)
                return VpnTransitionResult(false, this._state, this.activeProfileId, runId: actRunId, selectedProfileId: this._selectedProfileId, error: Some(err))
            }
        }

        // Prevent re-entrant overlapping switch transactions
        if (this._switchInProgress) {
            let err = ControlError("VPN_SWITCH_BUSY", "Another profile switch is already in flight", detail: targetId)
            return VpnTransitionResult(false, this._state, this.activeProfileId, runId: this._desiredIntent.runId, selectedProfileId: this._selectedProfileId, error: Some(err))
        }

        this._switchInProgress = true
        let switchRunId = this.mintRunId(true, Some(targetId))
        this._selectedProfileId = Some(targetId)
        this._activeTransition = Some(VpnSessionState.Switching)
        this._transitionRunId = switchRunId
        this.record(VpnSessionState.Switching)

        try {
            // Path A: Hot reload when supported
            if (this.adapter.supportsHotReload()) {
                try {
                    let reloadRes = this.adapter.reload(targetId, effTimeout)
                    if (reloadRes.ok) {
                        this._activeTransition = None
                        this._transitionRunId = 0
                        this._liveRuntime = Some(VpnLiveRuntime(switchRunId, targetId))
                        this._lastError = None
                        this.record(VpnSessionState.Running)
                        return VpnTransitionResult(true, this._state, this.activeProfileId, runId: switchRunId, selectedProfileId: this._selectedProfileId, usedHotReload: true)
                    }
                    // Fall through to atomic stop+start
                } catch (_: Exception) {
                    // Fall through to atomic stop+start
                }
            }

            // Path B: Atomic stop old -> activate new -> start new
            let stopRes = this.adapter.stop(effTimeout)
            if (!stopRes.ok) {
                let err = stopRes.error ?? ControlError("VPN_SWITCH_STOP_FAILED", "Failed to stop previous core before switch", detail: targetId)
                this._activeTransition = None
                this._transitionRunId = 0
                this._liveRuntime = None
                this._lastError = Some(err)
                this.record(VpnSessionState.Error)
                return VpnTransitionResult(false, this._state, this.activeProfileId, runId: switchRunId, selectedProfileId: this._selectedProfileId, error: Some(err))
            }

            let actRes = this.adapter.activateProfile(targetId)
            if (!actRes.ok) {
                let cause = actRes.error ?? ControlError("VPN_SWITCH_ACTIVATE_FAILED", "Failed to activate target profile", detail: targetId)
                return this.handleSwitchFailure(switchRunId, prevLiveProfile, effTimeout, cause, autoRollback, keepSelectionOnFailure)
            }

            let startRes = this.adapter.start(targetId, effTimeout)
            if (!startRes.ok) {
                let cause = startRes.error ?? ControlError("VPN_SWITCH_START_FAILED", "Failed to start target profile", detail: targetId)
                return this.handleSwitchFailure(switchRunId, prevLiveProfile, effTimeout, cause, autoRollback, keepSelectionOnFailure)
            }

            this._activeTransition = None
            this._transitionRunId = 0
            this._liveRuntime = Some(VpnLiveRuntime(switchRunId, targetId))
            this._lastError = None
            this.record(VpnSessionState.Running)
            return VpnTransitionResult(true, this._state, this.activeProfileId, runId: switchRunId, selectedProfileId: this._selectedProfileId)
        } catch (ex: Exception) {
            let cause = ControlError("VPN_SWITCH_EXCEPTION", "Exception during profile switch", detail: ex.message)
            return this.handleSwitchFailure(switchRunId, prevLiveProfile, effTimeout, cause, autoRollback, keepSelectionOnFailure)
        } finally {
            this._switchInProgress = false
        }
    }

    private func handleSwitchFailure(
        switchRunId: Int64,
        prevLiveProfile: Option<String>,
        timeoutMs: Int64,
        cause: ControlError,
        autoRollback: Bool,
        keepSelectionOnFailure: Bool
    ): VpnTransitionResult {
        if (!autoRollback) {
            this._activeTransition = None
            this._transitionRunId = 0
            this._liveRuntime = None
            if (!keepSelectionOnFailure) {
                this._selectedProfileId = prevLiveProfile
            }
            this._lastError = Some(cause)
            this.record(VpnSessionState.Error)
            return VpnTransitionResult(false, this._state, this.activeProfileId, runId: switchRunId, selectedProfileId: this._selectedProfileId, error: Some(cause))
        }

        if (let Some(oldId) <- prevLiveProfile) {
            try {
                let _ = this.adapter.activateProfile(oldId)
                let restoreRes = this.adapter.start(oldId, timeoutMs)
                if (restoreRes.ok) {
                    this._activeTransition = None
                    this._transitionRunId = 0
                    this._liveRuntime = Some(VpnLiveRuntime(switchRunId, oldId))
                    if (!keepSelectionOnFailure) {
                        this._selectedProfileId = Some(oldId)
                    }
                    this._lastError = Some(ControlError(
                        "VPN_SWITCH_ROLLED_BACK",
                        "Switch failed; rolled back to previous profile",
                        detail: cause.toDisplayString()
                    ))
                    this.record(VpnSessionState.Running)
                    return VpnTransitionResult(false, this._state, Some(oldId), runId: switchRunId, selectedProfileId: this._selectedProfileId, rolledBack: true, error: this._lastError)
                }
                let restoreErr = restoreRes.error ?? ControlError("VPN_ROLLBACK_START_FAILED", "Rollback start failed", detail: oldId)
                this._activeTransition = None
                this._transitionRunId = 0
                this._liveRuntime = None
                if (!keepSelectionOnFailure) {
                    this._selectedProfileId = Some(oldId)
                }
                this._lastError = Some(ControlError(
                    "VPN_SWITCH_AND_ROLLBACK_FAILED",
                    "Target switch failed and rollback could not restart previous profile",
                    detail: "${cause.toDisplayString()} | rollback: ${restoreErr.toDisplayString()}"
                ))
                this.record(VpnSessionState.Error)
                return VpnTransitionResult(false, this._state, this.activeProfileId, runId: switchRunId, selectedProfileId: this._selectedProfileId, rolledBack: false, error: this._lastError)
            } catch (ex: Exception) {
                this._activeTransition = None
                this._transitionRunId = 0
                this._liveRuntime = None
                if (!keepSelectionOnFailure) {
                    this._selectedProfileId = Some(oldId)
                }
                this._lastError = Some(ControlError(
                    "VPN_SWITCH_AND_ROLLBACK_FAILED",
                    "Target switch failed and rollback threw exception",
                    detail: "${cause.toDisplayString()} | rollback: ${ex.message}"
                ))
                this.record(VpnSessionState.Error)
                return VpnTransitionResult(false, this._state, this.activeProfileId, runId: switchRunId, selectedProfileId: this._selectedProfileId, rolledBack: false, error: this._lastError)
            }
        }
        this._activeTransition = None
        this._transitionRunId = 0
        this._liveRuntime = None
        this._lastError = Some(cause)
        this.record(VpnSessionState.Error)
        return VpnTransitionResult(false, this._state, this.activeProfileId, runId: switchRunId, selectedProfileId: this._selectedProfileId, error: Some(cause))
    }

    /**
     * Foreground reconciliation: corrects stale UI state using actual underlying runtime status.
     */
    public func reconcile(actualRunning: Bool, activeProfileId: Option<String>): Unit {
        if (actualRunning) {
            let pid = activeProfileId ?? this._selectedProfileId ?? ""
            if (!pid.isEmpty()) {
                this._selectedProfileId = Some(pid)
                let runId = if (this._desiredIntent.wantRunning && this._desiredIntent.runId > 0) {
                    this._desiredIntent.runId
                } else {
                    this.mintRunId(true, Some(pid))
                }
                this._liveRuntime = Some(VpnLiveRuntime(runId, pid))
            }
            this._activeTransition = None
            this._transitionRunId = 0
            if (this._state != VpnSessionState.Running) {
                this.record(VpnSessionState.Running)
            }
        } else {
            this._liveRuntime = None
            this._activeTransition = None
            this._transitionRunId = 0
            if (this._state == VpnSessionState.Running ||
                this._state == VpnSessionState.PreparingVpn ||
                this._state == VpnSessionState.TunReady ||
                this._state == VpnSessionState.CoreStarting ||
                this._state == VpnSessionState.Switching ||
                this._state == VpnSessionState.Stopping) {
                this._desiredIntent = VpnDesiredIntent(this._desiredIntent.runId, false, this._selectedProfileId)
                this.record(VpnSessionState.Idle)
            }
        }
    }

    public func reconcileFromAdapter(): Unit {
        this.reconcile(this.adapter.isActuallyRunning(), this.adapter.currentActiveProfileId())
    }
}
