package mortis_ctl.embed

import std.sync.Mutex

// 统一结构化错误码（C ABI 返回值仍保留 legacy 0/-1.. 兼容，状态 JSON 暴露本码）。
public const E_OK: Int64 = 0
public const E_INVALID_STATE: Int64 = 1001
public const E_INVALID_CONFIG: Int64 = 1002
public const E_PORT_IN_USE: Int64 = 1003
public const E_LOOP_DETECTED: Int64 = 1004
public const E_START_FAILED: Int64 = 1005
public const E_INTERNAL: Int64 = 1099

public enum LifecycleState {
    | STOPPED
    | STARTING
    | RUNNING
    | RELOADING
    | STOPPING
    | FAILED

    public operator func ==(right: LifecycleState): Bool {
        match (this) {
            case STOPPED => match (right) { case STOPPED => true; case _ => false }
            case STARTING => match (right) { case STARTING => true; case _ => false }
            case RUNNING => match (right) { case RUNNING => true; case _ => false }
            case RELOADING => match (right) { case RELOADING => true; case _ => false }
            case STOPPING => match (right) { case STOPPING => true; case _ => false }
            case FAILED => match (right) { case FAILED => true; case _ => false }
        }
    }

    public operator func !=(right: LifecycleState): Bool {
        return !(this == right)
    }
}

public func LifecycleStateName(state: LifecycleState): String {
    match (state) {
        case STOPPED => return "STOPPED"
        case STARTING => return "STARTING"
        case RUNNING => return "RUNNING"
        case RELOADING => return "RELOADING"
        case STOPPING => return "STOPPING"
        case FAILED => return "FAILED"
    }
}

public func IsLifecycleTransitionAllowed(from: LifecycleState, to: LifecycleState): Bool {
    match (from) {
        case STOPPED =>
            return to == STARTING
        case FAILED =>
            return to == STARTING || to == STOPPING
        case STARTING =>
            return to == RUNNING || to == FAILED
        case RUNNING =>
            return to == RELOADING || to == STOPPING || to == FAILED
        case RELOADING =>
            return to == RUNNING || to == FAILED
        case STOPPING =>
            return to == STOPPED || to == FAILED
    }
}

public class LifecycleStateMachine {
    private let mu: Mutex = Mutex()
    private var current: LifecycleState = LifecycleState.STOPPED

    public init(initial!: LifecycleState = LifecycleState.STOPPED) {
        this.current = initial
    }

    public func Current(): LifecycleState {
        this.mu.lock()
        try {
            return this.current
        } finally {
            this.mu.unlock()
        }
    }

    // Transition 仅接受白名单跃迁，非法跃迁返回 false 且状态不变。
    public func Transition(to: LifecycleState): Bool {
        this.mu.lock()
        try {
            if (!IsLifecycleTransitionAllowed(this.current, to)) {
                return false
            }
            this.current = to
            return true
        } finally {
            this.mu.unlock()
        }
    }

    // ForceReset 仅用于会话销毁/重建时回到 STOPPED。
    public func ForceReset(): Unit {
        this.mu.lock()
        try {
            this.current = LifecycleState.STOPPED
        } finally {
            this.mu.unlock()
        }
    }
}

public func ErrorJson(code: Int64, message: String): String {
    return "{\"code\":${code},\"message\":\"${jsonEsc(message)}\"}"
}
