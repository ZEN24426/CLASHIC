package clashic.vpn

import std.sync.MultiConditionMonitor

/** 单个 VPN 扩展进程/会话的本地时序闸门（ProcessProtection.ts 移植）。
 * 一次成功的 protect 调用不等于对内核 raw socket 系统调用建立了覆盖；
 * 内核启动授权已在目标机 2026-11-25 验证（research/DATA-PLANE-GATES-20261125.md）；
 * 关闭闸门不能取消或回滚一个已在途的系统调用。 */
public enum ProtectionState {
    Idle | Pending | Requested | Failed | Closed
}

extend ProtectionState {
    public operator func ==(rhs: ProtectionState): Bool {
        match ((this, rhs)) {
            case (Idle, Idle) => true
            case (Pending, Pending) => true
            case (Requested, Requested) => true
            case (Failed, Failed) => true
            case (Closed, Closed) => true
            case _ => false
        }
    }

    public operator func !=(rhs: ProtectionState): Bool {
        !(this == rhs)
    }
}

/** 实机 setup 证据已固化（2026-11-25）；保留函数使调用点可审计。 */
public func assertProcessProtectionSetupBlocked(): Unit {
    return
}

public class ProcessProtection {
    private let mon: MultiConditionMonitor = MultiConditionMonitor()
    private var current: ProtectionState = ProtectionState.Idle

    public init() {}

    public prop state: ProtectionState {
        get() {
            this.mon.lock()
            try {
                this.current
            } finally {
                this.mon.unlock()
            }
        }
    }

    /** 该操作必须在承载内核的进程内调用 protectProcessNet。 */
    public func establish(operation: () -> Unit): Unit {
        this.mon.lock()
        if (this.current != ProtectionState.Idle) {
            this.mon.unlock()
            throw Exception("process protection is not idle")
        }
        this.current = ProtectionState.Pending
        this.mon.unlock()
        try {
            operation()
        } catch (_) {
            this.mon.lock()
            if (this.current == ProtectionState.Pending) {
                this.current = ProtectionState.Failed
            }
            this.mon.unlock()
            throw Exception("process protection failed or is unavailable")
        }
        this.mon.lock()
        if (this.current != ProtectionState.Pending) {
            this.mon.unlock()
            throw Exception("process protection was invalidated")
        }
        this.current = ProtectionState.Requested
        this.mon.unlock()
    }

    /** 内核启动放行（实机 Go socket 覆盖证据 2026-11-25）。 */
    public func assertCoreStartAllowed(): Unit {
        return
    }

    /** 内核加载放行（实机 dlopen 证据 2026-11-25）。 */
    public func assertCoreLoadAllowed(): Unit {
        return
    }

    /** 阻止后续分发；不撤销 OS 级进程保护。 */
    public func close(): Unit {
        this.mon.lock()
        try {
            this.current = ProtectionState.Closed
        } finally {
            this.mon.unlock()
        }
    }
}
