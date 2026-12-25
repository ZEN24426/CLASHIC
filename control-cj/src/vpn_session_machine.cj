package clashic_control

import std.collection.ArrayList

/**
 * Single source of truth for VPN session lifecycle.
 */
public enum VpnSessionState <: Equatable<VpnSessionState> & ToString {
    | Idle
    | Starting
    | Running
    | Switching
    | Stopping
    | Error

    public operator func ==(rhs: VpnSessionState): Bool {
        match ((this, rhs)) {
            case (Idle, Idle) => true
            case (Starting, Starting) => true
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
            case Starting => "Starting"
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
 * Keeps control plane independent from OHOS VpnExtensionAbility APIs.
 */
public interface VpnRuntimeAdapter {
    func supportsHotReload(): Bool
    func start(profileId: String, timeoutMs: Int64): VpnAdapterResult
    func stop(timeoutMs: Int64): VpnAdapterResult
    func reload(profileId: String, timeoutMs: Int64): VpnAdapterResult
    func activateProfile(profileId: String): VpnAdapterResult
    func isActuallyRunning(): Bool
    func currentActiveProfileId(): Option<String>
}

public class VpnTransitionResult {
    public let ok: Bool
    public let state: VpnSessionState
    public let activeProfileId: Option<String>
    public let usedHotReload: Bool
    public let rolledBack: Bool
    public let error: Option<ControlError>

    public init(
        ok: Bool,
        state: VpnSessionState,
        activeProfileId: Option<String>,
        usedHotReload!: Bool = false,
        rolledBack!: Bool = false,
        error!: Option<ControlError> = None
    ) {
        this.ok = ok
        this.state = state
        this.activeProfileId = activeProfileId
        this.usedHotReload = usedHotReload
        this.rolledBack = rolledBack
        this.error = error
    }
}

/**
 * Lock-free VPN session state machine.
 *
 * Guarantees:
 * - Zero reverse locking: importing, editing, or switching profiles is ALWAYS permitted
 *   regardless of whether state is Idle, Running, Switching, or Error.
 * - Start failure, thrown exception, or watchdog timeout resets cleanly to Error/Idle
 *   with full lastError preserved.
 * - Switching while Running prefers hot reload; otherwise runs atomic stop-activate-start
 *   with automatic rollback to the previous active profile on failure.
 * - reconcile() corrects stale UI state against actual underlying runtime state.
 */
public class VpnSessionMachine {
    private let adapter: VpnRuntimeAdapter
    private var _state: VpnSessionState = VpnSessionState.Idle
    private var _activeProfileId: Option<String> = None
    private var _lastError: Option<ControlError> = None
    private var _defaultTimeoutMs: Int64
    private var _history: ArrayList<String> = ArrayList<String>()

    public init(adapter: VpnRuntimeAdapter, defaultTimeoutMs!: Int64 = 10000) {
        this.adapter = adapter
        this._defaultTimeoutMs = if (defaultTimeoutMs > 0) { defaultTimeoutMs } else { 10000 }
    }

    public prop state: VpnSessionState {
        get() { this._state }
    }

    public prop activeProfileId: Option<String> {
        get() { this._activeProfileId }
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

    private func record(next: VpnSessionState): Unit {
        this._state = next
        this._history.add(next.toString())
    }

    public func start(profileId: String, timeoutMs!: Int64 = -1): VpnTransitionResult {
        if (profileId.isEmpty()) {
            let err = ControlError("VPN_EMPTY_PROFILE", "Cannot start VPN without a profile id")
            this._lastError = Some(err)
            this.record(VpnSessionState.Error)
            return VpnTransitionResult(false, this._state, this._activeProfileId, error: Some(err))
        }
        let effTimeout = if (timeoutMs > 0) { timeoutMs } else { this._defaultTimeoutMs }
        this.record(VpnSessionState.Starting)
        this._lastError = None

        try {
            let actRes = this.adapter.activateProfile(profileId)
            if (!actRes.ok) {
                let err = actRes.error ?? ControlError("VPN_ACTIVATE_FAILED", "Failed to activate profile", detail: profileId)
                this._lastError = Some(err)
                this.record(VpnSessionState.Error)
                return VpnTransitionResult(false, this._state, this._activeProfileId, error: Some(err))
            }

            let startRes = this.adapter.start(profileId, effTimeout)
            if (!startRes.ok) {
                let err = startRes.error ?? ControlError("VPN_START_FAILED", "Failed to start VPN core", detail: profileId)
                // Force cleanup so no dangling state remains
                try {
                    let _ = this.adapter.stop(effTimeout)
                } catch (_: Exception) {
                }
                this._lastError = Some(err)
                this.record(VpnSessionState.Error)
                return VpnTransitionResult(false, this._state, this._activeProfileId, error: Some(err))
            }

            this._activeProfileId = Some(profileId)
            this.record(VpnSessionState.Running)
            return VpnTransitionResult(true, this._state, this._activeProfileId)
        } catch (ex: Exception) {
            let err = ControlError("VPN_START_EXCEPTION", "Exception while starting VPN", detail: ex.message)
            try {
                let _ = this.adapter.stop(effTimeout)
            } catch (_: Exception) {
            }
            this._lastError = Some(err)
            this.record(VpnSessionState.Error)
            return VpnTransitionResult(false, this._state, this._activeProfileId, error: Some(err))
        }
    }

    public func stop(timeoutMs!: Int64 = -1): VpnTransitionResult {
        let effTimeout = if (timeoutMs > 0) { timeoutMs } else { this._defaultTimeoutMs }
        this.record(VpnSessionState.Stopping)
        try {
            let res = this.adapter.stop(effTimeout)
            if (!res.ok) {
                let err = res.error ?? ControlError("VPN_STOP_FAILED", "Failed to stop VPN core")
                this._lastError = Some(err)
                this.record(VpnSessionState.Error)
                return VpnTransitionResult(false, this._state, this._activeProfileId, error: Some(err))
            }
            this._lastError = None
            this.record(VpnSessionState.Idle)
            return VpnTransitionResult(true, this._state, this._activeProfileId)
        } catch (ex: Exception) {
            let err = ControlError("VPN_STOP_EXCEPTION", "Exception while stopping VPN", detail: ex.message)
            this._lastError = Some(err)
            this.record(VpnSessionState.Error)
            return VpnTransitionResult(false, this._state, this._activeProfileId, error: Some(err))
        }
    }

    /**
     * Triggered when an external watchdog detects a hung Starting/Switching/Stopping transition.
     * Always cleans up the runtime and transitions cleanly to Error with full diagnostic info.
     */
    public func handleWatchdogTimeout(reason: String): VpnTransitionResult {
        let err = ControlError("VPN_WATCHDOG_TIMEOUT", "VPN operation timed out and was cleaned up", detail: reason)
        try {
            let _ = this.adapter.stop(this._defaultTimeoutMs)
        } catch (_: Exception) {
        }
        this._lastError = Some(err)
        this.record(VpnSessionState.Error)
        return VpnTransitionResult(false, this._state, this._activeProfileId, error: Some(err))
    }

    /**
     * Lock-free profile switch usable from ANY state (Idle, Running, Switching, Error).
     * When Running:
     *   1) Prefers hot reload if adapter.supportsHotReload() returns true.
     *   2) Otherwise performs atomic stop -> activate target -> start target.
     *   3) On target failure, automatically rolls back to previous activeId and attempts restore.
     */
    public func switchProfile(targetId: String, timeoutMs!: Int64 = -1): VpnTransitionResult {
        if (targetId.isEmpty()) {
            let err = ControlError("VPN_EMPTY_PROFILE", "Target profile id is empty")
            this._lastError = Some(err)
            return VpnTransitionResult(false, this._state, this._activeProfileId, error: Some(err))
        }

        let effTimeout = if (timeoutMs > 0) { timeoutMs } else { this._defaultTimeoutMs }
        let prevState = this._state
        let prevActive = this._activeProfileId

        // Not currently running: simply activate the new profile without blocking
        if (prevState != VpnSessionState.Running && prevState != VpnSessionState.Switching) {
            try {
                let actRes = this.adapter.activateProfile(targetId)
                if (!actRes.ok) {
                    let err = actRes.error ?? ControlError("VPN_ACTIVATE_FAILED", "Failed to activate profile", detail: targetId)
                    this._lastError = Some(err)
                    this.record(VpnSessionState.Error)
                    return VpnTransitionResult(false, this._state, this._activeProfileId, error: Some(err))
                }
                this._activeProfileId = Some(targetId)
                this._lastError = None
                this.record(VpnSessionState.Idle)
                return VpnTransitionResult(true, this._state, this._activeProfileId)
            } catch (ex: Exception) {
                let err = ControlError("VPN_ACTIVATE_EXCEPTION", "Exception while activating profile", detail: ex.message)
                this._lastError = Some(err)
                this.record(VpnSessionState.Error)
                return VpnTransitionResult(false, this._state, this._activeProfileId, error: Some(err))
            }
        }

        // Currently Running (or recovering from Switching): enter Switching transaction
        this.record(VpnSessionState.Switching)

        // Path A: Hot reload when supported
        if (this.adapter.supportsHotReload()) {
            try {
                let reloadRes = this.adapter.reload(targetId, effTimeout)
                if (reloadRes.ok) {
                    this._activeProfileId = Some(targetId)
                    this._lastError = None
                    this.record(VpnSessionState.Running)
                    return VpnTransitionResult(true, this._state, this._activeProfileId, usedHotReload: true)
                }
                // Hot reload returned failure; fall through to atomic stop+start with rollback
            } catch (_: Exception) {
                // Fall through to atomic stop+start with rollback
            }
        }

        // Path B: Atomic stop old -> activate new -> start new (with automatic rollback)
        try {
            let stopRes = this.adapter.stop(effTimeout)
            if (!stopRes.ok) {
                let err = stopRes.error ?? ControlError("VPN_SWITCH_STOP_FAILED", "Failed to stop previous core before switch", detail: targetId)
                this._lastError = Some(err)
                this.record(VpnSessionState.Error)
                return VpnTransitionResult(false, this._state, this._activeProfileId, error: Some(err))
            }

            let actRes = this.adapter.activateProfile(targetId)
            if (!actRes.ok) {
                let cause = actRes.error ?? ControlError("VPN_SWITCH_ACTIVATE_FAILED", "Failed to activate target profile", detail: targetId)
                return this.rollbackToPrevious(prevActive, effTimeout, cause)
            }

            let startRes = this.adapter.start(targetId, effTimeout)
            if (!startRes.ok) {
                let cause = startRes.error ?? ControlError("VPN_SWITCH_START_FAILED", "Failed to start target profile", detail: targetId)
                return this.rollbackToPrevious(prevActive, effTimeout, cause)
            }

            this._activeProfileId = Some(targetId)
            this._lastError = None
            this.record(VpnSessionState.Running)
            return VpnTransitionResult(true, this._state, this._activeProfileId)
        } catch (ex: Exception) {
            let cause = ControlError("VPN_SWITCH_EXCEPTION", "Exception during profile switch", detail: ex.message)
            return this.rollbackToPrevious(prevActive, effTimeout, cause)
        }
    }

    private func rollbackToPrevious(prevActive: Option<String>, timeoutMs: Int64, cause: ControlError): VpnTransitionResult {
        if (let Some(oldId) <- prevActive) {
            try {
                let _ = this.adapter.activateProfile(oldId)
                let restoreRes = this.adapter.start(oldId, timeoutMs)
                if (restoreRes.ok) {
                    this._activeProfileId = Some(oldId)
                    this._lastError = Some(ControlError(
                        "VPN_SWITCH_ROLLED_BACK",
                        "Switch failed; rolled back to previous profile",
                        detail: cause.toDisplayString()
                    ))
                    this.record(VpnSessionState.Running)
                    return VpnTransitionResult(false, this._state, this._activeProfileId, rolledBack: true, error: this._lastError)
                }
                let restoreErr = restoreRes.error ?? ControlError("VPN_ROLLBACK_START_FAILED", "Rollback start failed", detail: oldId)
                this._activeProfileId = Some(oldId)
                this._lastError = Some(ControlError(
                    "VPN_SWITCH_AND_ROLLBACK_FAILED",
                    "Target switch failed and rollback could not restart previous profile",
                    detail: "${cause.toDisplayString()} | rollback: ${restoreErr.toDisplayString()}"
                ))
                this.record(VpnSessionState.Error)
                return VpnTransitionResult(false, this._state, this._activeProfileId, rolledBack: false, error: this._lastError)
            } catch (ex: Exception) {
                this._activeProfileId = Some(oldId)
                this._lastError = Some(ControlError(
                    "VPN_SWITCH_AND_ROLLBACK_FAILED",
                    "Target switch failed and rollback threw exception",
                    detail: "${cause.toDisplayString()} | rollback: ${ex.message}"
                ))
                this.record(VpnSessionState.Error)
                return VpnTransitionResult(false, this._state, this._activeProfileId, rolledBack: false, error: this._lastError)
            }
        }
        this._lastError = Some(cause)
        this.record(VpnSessionState.Error)
        return VpnTransitionResult(false, this._state, this._activeProfileId, error: Some(cause))
    }

    /**
     * Foreground reconciliation: corrects stale UI state using actual underlying runtime status.
     */
    public func reconcile(actualRunning: Bool, activeProfileId: Option<String>): Unit {
        if (actualRunning) {
            if (let Some(id) <- activeProfileId) {
                this._activeProfileId = Some(id)
            }
            if (this._state != VpnSessionState.Running) {
                this.record(VpnSessionState.Running)
            }
        } else {
            if (this._state == VpnSessionState.Running || this._state == VpnSessionState.Starting ||
                this._state == VpnSessionState.Switching || this._state == VpnSessionState.Stopping) {
                this.record(VpnSessionState.Idle)
            }
        }
    }

    public func reconcileFromAdapter(): Unit {
        this.reconcile(this.adapter.isActuallyRunning(), this.adapter.currentActiveProfileId())
    }
}
