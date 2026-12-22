package clashic.vpn

import std.sync.MultiConditionMonitor
import clashic.kernel.isValidStopEpoch

/**
 * 核心包引擎（CorePacketEngine.ts 移植，同步阻塞模型）。
 *
 * 本进程内核心生命周期的单次使用适配器。prepare 验证配置/保护/平台
 * 行为后发射核心；attach 借用 fd 启动 TUN。所有底层细节以固定消息
 * 隐藏，绝不外泄。取消经 CoreLifecycleStop 走受检停止。
 */

/** 核心绑定端口（原 CorePacketBindings 接口）。 */
public interface CorePacketBindings {
    /** 在配置、socket 保护与平台行为验证通过之前必须拒绝。 */
    func assertReady(): Unit
    func lifecycleEpoch(): String
    func launch(epoch: String): Int64
    func startTun(borrowedFd: Int64, epoch: String): Int64
    func cancelLifecycle(): String
    func stopChecked(epoch: String, timeoutMs: Int64): Int64
}

public enum EngineState {
    | Idle
    | Preparing
    | Prepared
    | Attaching
    | Active
    | Failed
    | Stopping
    | Closed
}

extend EngineState {
    public operator func ==(rhs: EngineState): Bool {
        return match ((this, rhs)) {
            case (EngineState.Idle, EngineState.Idle) => true
            case (EngineState.Preparing, EngineState.Preparing) => true
            case (EngineState.Prepared, EngineState.Prepared) => true
            case (EngineState.Attaching, EngineState.Attaching) => true
            case (EngineState.Active, EngineState.Active) => true
            case (EngineState.Failed, EngineState.Failed) => true
            case (EngineState.Stopping, EngineState.Stopping) => true
            case (EngineState.Closed, EngineState.Closed) => true
            case _ => false
        }
    }

    public operator func !=(rhs: EngineState): Bool {
        return !(this == rhs)
    }
}

public class CorePacketEngine <: PacketEngine {
    private let bindings: CorePacketBindings
    private let lifecycle: CoreLifecycleStop
    private let mon: MultiConditionMonitor = MultiConditionMonitor()
    private var stateValue: EngineState = EngineState.Idle
    private var cancelled: Bool = false
    private var launchDispatched: Bool = false
    private var epochValue: Option<String> = None

    public init(bindings: CorePacketBindings, stopTimeoutMs: Int64) {
        this.bindings = bindings
        this.lifecycle = CoreLifecycleStop(
            { => bindings.cancelLifecycle() },
            { epoch, timeout => bindings.stopChecked(epoch, timeout) },
            stopTimeoutMs)
    }

    public prop state: EngineState {
        get() {
            this.mon.lock()
            try {
                this.stateValue
            } finally {
                this.mon.unlock()
            }
        }
    }

    private func isCancelledNow(): Bool {
        this.mon.lock()
        try {
            this.cancelled
        } finally {
            this.mon.unlock()
        }
    }

    public func prepare(): Unit {
        this.mon.lock()
        if (this.stateValue != EngineState.Idle || this.cancelled) {
            this.mon.unlock()
            throw Exception("core engine is not idle")
        }
        this.stateValue = EngineState.Preparing
        this.mon.unlock()
        try {
            this.bindings.assertReady()
            if (this.isCancelledNow()) {
                throw Exception("cancelled")
            }
            let epoch = this.bindings.lifecycleEpoch()
            if (this.isCancelledNow() || !isValidStopEpoch(epoch)) {
                throw Exception("invalidated core epoch")
            }
            this.mon.lock()
            this.epochValue = Some(epoch)
            // 即使 launch 的 promise 拒绝或返回 0，它也可能已分配资源。
            this.launchDispatched = true
            this.mon.unlock()
            let result = this.bindings.launch(epoch)
            if (this.isCancelledNow() || result != 1) {
                throw Exception("core launch failed")
            }
            this.mon.lock()
            this.stateValue = EngineState.Prepared
            this.mon.unlock()
        } catch (_) {
            this.mon.lock()
            this.stateValue = EngineState.Failed
            this.mon.unlock()
            throw Exception("core preparation failed")
        }
    }

    public func attach(fd: Int64): Unit {
        this.mon.lock()
        let epoch = this.epochValue
        if (this.stateValue != EngineState.Prepared || this.cancelled || epoch.isNone() || !isValidTunFd(fd)) {
            this.mon.unlock()
            throw Exception("core engine cannot attach")
        }
        this.stateValue = EngineState.Attaching
        this.mon.unlock()
        try {
            let result = this.bindings.startTun(fd, epoch.getOrThrow())
            if (this.isCancelledNow() || result != 1) {
                throw Exception("core TUN start failed")
            }
            this.mon.lock()
            this.stateValue = EngineState.Active
            this.mon.unlock()
        } catch (_) {
            this.mon.lock()
            this.stateValue = EngineState.Failed
            this.mon.unlock()
            throw Exception("core TUN attachment failed")
        }
    }

    public func requestCancel(): Unit {
        this.mon.lock()
        this.cancelled = true
        let dispatched = this.launchDispatched
        this.mon.unlock()
        if (dispatched) {
            this.lifecycle.requestCancel()
        }
    }

    public func stop(): Unit {
        this.requestCancel()
        this.mon.lock()
        let dispatched = this.launchDispatched
        this.mon.unlock()
        if (!dispatched) {
            this.mon.lock()
            this.stateValue = EngineState.Closed
            this.mon.unlock()
            return
        }
        this.mon.lock()
        this.stateValue = EngineState.Stopping
        this.mon.unlock()
        // 受检停止证明静止之前，会话保留 TUN 所有权。
        this.lifecycle.stop()
    }
}
