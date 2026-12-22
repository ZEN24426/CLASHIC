package clashic.vpn

import kernel_api.KernelArgumentException
import clashic.kernel.isValidStopEpoch
import std.sync.{ConditionID, MultiConditionMonitor}

/**
 * 受检停止适配器（原 vpn/CoreStop.ts）。
 *
 * 内核在所有域与 TUN 干净汇合后返回 0 才算停止证明；其它结果使
 * VpnSession 的清理义务保持未清。并发 stop 合流为一次内核调用，
 * 完成后的新调用可再次发起（重试语义与原实现一致）。
 */

/** 受检停止回调：返回 0 为熄灭证明。 */
public type CheckedStop = (String, Int64) -> Int64

/** 停止状态机：ready → waiting → ready / unverified。 */
public enum CoreStopState {
    | Ready
    | Waiting
    | Unverified
}

extend CoreStopState {
    public operator func ==(rhs: CoreStopState): Bool {
        return match ((this, rhs)) {
            case (Ready, Ready) => true
            case (Waiting, Waiting) => true
            case (Unverified, Unverified) => true
            case _ => false
        }
    }

    public operator func !=(rhs: CoreStopState): Bool {
        return !(this == rhs)
    }
}

/** 停止未获证明（原 'core stop not verified' 拒绝语义）。 */
public class CoreStopUnverifiedException <: Exception {
    public init() {
        super("core stop not verified")
    }
}

public class CoreStop {
    private let epochValue: String
    private let timeoutMsValue: Int64
    private let invoke: CheckedStop
    private let mon = MultiConditionMonitor()
    private let doneCid: ConditionID
    private var current: CoreStopState = CoreStopState.Ready
    private var inFlight = false
    private var lastFailed = false

    public init(epoch: String, timeoutMs: Int64, invoke: CheckedStop) {
        if (!isValidStopEpoch(epoch)) {
            throw KernelArgumentException("invalid core epoch")
        }
        if (timeoutMs < 1 || timeoutMs > 60000) {
            throw KernelArgumentException("invalid core stop timeout")
        }
        this.epochValue = epoch
        this.timeoutMsValue = timeoutMs
        this.invoke = invoke
        this.mon.lock()
        this.doneCid = this.mon.newCondition()
        this.mon.unlock()
    }

    public prop state: CoreStopState {
        get() {
            return this.current
        }
    }

    public func stop(): Unit {
        this.mon.lock()
        if (this.inFlight) {
            // 与在途停止合流：等待完成后按同一结果返回，不重复调用内核。
            while (this.inFlight) {
                this.mon.wait(this.doneCid, timeout: Duration.millisecond * 50)
            }
            if (this.lastFailed) {
                this.mon.unlock()
                throw CoreStopUnverifiedException()
            }
            this.mon.unlock()
            return
        }
        this.inFlight = true
        this.current = CoreStopState.Waiting
        this.mon.unlock()
        var failed = false
        var result: Int64 = -1
        try {
            result = this.invoke(this.epochValue, this.timeoutMsValue)
        } catch (_) {
            failed = true
        }
        // 零是协同停止的熄灭证明：所有域与 TUN 均干净汇合。
        this.mon.lock()
        this.inFlight = false
        this.lastFailed = failed || result != 0
        this.current = if (this.lastFailed) {
            CoreStopState.Unverified
        } else {
            CoreStopState.Ready
        }
        this.mon.notifyAll(this.doneCid)
        this.mon.unlock()
        if (this.lastFailed) {
            throw CoreStopUnverifiedException()
        }
    }
}
