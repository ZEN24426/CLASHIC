package clashic.vpn

import std.sync.{AtomicBool, MultiConditionMonitor}
import clashic.subscription.RegionId

/** 受保护会话启动的端口（ProtectedSessionLaunch.ts 的 ProtectedSessionPorts 移植）。 */
public interface ProtectedSessionPorts {
    func prepare(): Unit
    func assertLoadAllowed(): Unit
    func loadFactory(): (Bool) -> ExtensionSession
    func invalidate(): Unit
}

/** 单个扩展会话的时序编排（ProtectedSessionLaunch.ts 移植）：
 * 不在导入期加载内核；已分发的保护请求或模块加载可能有不可逆副作用，
 * 取消绝不声称二者已被回滚。同步阻塞模型：start 在专用线程执行时，
 * cancel 可从其它线程调用，阶段间的 cancelled 检查点即原异步续体边界。 */
public class ProtectedSessionLaunch <: ExtensionSession {
    private let ports: ProtectedSessionPorts
    private let traceFn: Option<(Int64) -> Unit>
    private let attempted: AtomicBool = AtomicBool(false)
    private let cancelled: AtomicBool = AtomicBool(false)
    private let protectionDispatched: AtomicBool = AtomicBool(false)
    private let loadDispatched: AtomicBool = AtomicBool(false)
    private let mon: MultiConditionMonitor = MultiConditionMonitor()
    private var session: Option<ExtensionSession> = None

    public init(ports: ProtectedSessionPorts, trace!: Option<(Int64) -> Unit> = None) {
        this.ports = ports
        this.traceFn = trace
    }

    private func traceStep(step: Int64): Unit {
        match (this.traceFn) {
            case Some(f) => f(step)
            case None => ()
        }
    }

    private func setSession(value: ExtensionSession): Unit {
        this.mon.lock()
        try {
            this.session = Some(value)
        } finally {
            this.mon.unlock()
        }
    }

    public func start(groupIndex: Int64, timeoutMs: Int64, disabled: Array<RegionId>, listenerConsent: Bool): ExtensionStartResult {
        if (this.attempted.load() || this.cancelled.load()) {
            return ExtensionStartResult.Cancelled
        }
        this.attempted.store(true)
        try {
            this.protectionDispatched.store(true)
            this.traceStep(2)
            this.ports.prepare()
            if (this.cancelled.load()) {
                return ExtensionStartResult.Uncertain
            }
            this.ports.assertLoadAllowed()
            if (this.cancelled.load()) {
                return ExtensionStartResult.Uncertain
            }
            this.loadDispatched.store(true)
            this.traceStep(3)
            let factory = this.ports.loadFactory()
            if (this.cancelled.load()) {
                return ExtensionStartResult.Uncertain
            }
            this.traceStep(4)
            let built = factory(listenerConsent)
            this.setSession(built)
            if (this.cancelled.load()) {
                try {
                    let _ = built.cancel()
                } catch (_) {
                    // 结果保持 uncertain。
                }
                return ExtensionStartResult.Uncertain
            }
            this.traceStep(5)
            let result = built.start(groupIndex, timeoutMs, disabled, listenerConsent)
            if (this.cancelled.load()) {
                return ExtensionStartResult.Uncertain
            }
            if (!(result == ExtensionStartResult.Active)) {
                this.ports.invalidate()
                return ExtensionStartResult.Uncertain
            }
            return ExtensionStartResult.Active
        } catch (_) {
            try {
                this.ports.invalidate()
            } catch (_) {
                // 结果保持 uncertain。
            }
            return ExtensionStartResult.Uncertain
        }
    }

    public func cancel(): ExtensionCancelResult {
        this.cancelled.store(true)
        try {
            this.ports.invalidate()
        } catch (_) {
            return ExtensionCancelResult.Uncertain
        }
        this.mon.lock()
        let held = this.session
        this.mon.unlock()
        match (held) {
            case Some(s) =>
                try {
                    let _ = s.cancel()
                } catch (_) {
                    return ExtensionCancelResult.Uncertain
                }
            case None => ()
        }
        // 进程可能保留系统保护或内核初始化效果。
        if (this.protectionDispatched.load() || this.loadDispatched.load()) {
            return ExtensionCancelResult.Uncertain
        }
        return ExtensionCancelResult.Cancelled
    }
}
