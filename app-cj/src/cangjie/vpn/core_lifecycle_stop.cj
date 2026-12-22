package clashic.vpn

import kernel_api.KernelArgumentException
import clashic.kernel.isValidStopEpoch
import std.sync.{ConditionID, MultiConditionMonitor}

/**
 * 生命周期受检停止（原 vpn/CoreLifecycleStop.ts）。
 *
 * 合流取消调用，等待内核返回的纪元后再发起受检停止——只有受检
 * 停止能证明内核静止。取消成功得到的纪元被永久缓存；失败后
 * 重试会重新取消。CoreStop 实例只创建一次并跨重试复用。
 */

/** 取消回调：返回内核当前的停止纪元。 */
public type CancelLifecycle = () -> String

/** 取消未获证明（原 'core lifecycle cancellation unverified'）。 */
public class CoreLifecycleCancellationException <: Exception {
    public init() {
        super("core lifecycle cancellation unverified")
    }
}

/** 取消返回的纪元非法（原 'invalid core lifecycle epoch'）。 */
public class CoreLifecycleEpochException <: Exception {
    public init() {
        super("invalid core lifecycle epoch")
    }
}

public class CoreLifecycleStop {
    private let cancel: CancelLifecycle
    private let checkedStop: CheckedStop
    private let timeoutMs: Int64
    private let mon = MultiConditionMonitor()
    private let cancelCid: ConditionID
    private let stopCid: ConditionID
    private var cancelInFlight = false
    private var stopInFlight = false
    private var epochValue: Option<String> = None
    private var checked: Option<CoreStop> = None

    public init(cancel: CancelLifecycle, checkedStop: CheckedStop, timeoutMs: Int64) {
        if (timeoutMs < 1 || timeoutMs > 60000) {
            throw KernelArgumentException("invalid core stop timeout")
        }
        this.cancel = cancel
        this.checkedStop = checkedStop
        this.timeoutMs = timeoutMs
        this.mon.lock()
        this.cancelCid = this.mon.newCondition()
        this.stopCid = this.mon.newCondition()
        this.mon.unlock()
    }

    /**
     * 合流取消：已缓存纪元直接返回；在途取消等待完成后按其结果
     * 返回/抛出；否则亲自调用取消回调并校验返回纪元。
     */
    private func beginCancel(): String {
        match (this.epochValue) {
            case Some(epoch) => return epoch
            case None => ()
        }
        this.mon.lock()
        match (this.epochValue) {
            case Some(epoch) =>
                this.mon.unlock()
                return epoch
            case None => ()
        }
        if (this.cancelInFlight) {
            while (this.cancelInFlight) {
                this.mon.wait(this.cancelCid, timeout: Duration.millisecond * 50)
            }
            // 在途取消已完成：成功则纪元已缓存，失败按取消未证明报。
            match (this.epochValue) {
                case Some(epoch) =>
                    this.mon.unlock()
                    return epoch
                case None =>
                    this.mon.unlock()
                    throw CoreLifecycleCancellationException()
            }
        }
        this.cancelInFlight = true
        this.mon.unlock()
        var epoch: Option<String> = None
        var failure: Option<Exception> = None
        try {
            let value = this.cancel()
            if (!isValidStopEpoch(value)) {
                failure = Some(CoreLifecycleEpochException())
            } else {
                epoch = Some(value)
            }
        } catch (_) {
            failure = Some(CoreLifecycleCancellationException())
        }
        this.mon.lock()
        this.cancelInFlight = false
        match (epoch) {
            case Some(value) => this.epochValue = Some(value)
            case None => ()
        }
        this.mon.notifyAll(this.cancelCid)
        this.mon.unlock()
        match (epoch) {
            case Some(value) => return value
            case None => throw failure.getOrThrow()
        }
    }

    /** 同步取消钩子：安全立即返回，不等待完成（失败由 stop 报告或重试）。 */
    public func requestCancel(): Unit {
        spawn {
            try {
                let _ = this.beginCancel()
            } catch (_) {
                // stop() 会报告失败或重试。
            }
        }
    }

    /** 停止：确保取消完成后经 CoreStop 发起受检停止；可重试。 */
    public func stop(): Unit {
        this.mon.lock()
        if (this.stopInFlight) {
            // 与在途停止合流：等待其完成后返回（结果经状态/重试获知）。
            while (this.stopInFlight) {
                this.mon.wait(this.stopCid, timeout: Duration.millisecond * 50)
            }
            this.mon.unlock()
            return
        }
        this.stopInFlight = true
        this.mon.unlock()
        var failure: Option<Exception> = None
        try {
            // 取消先行；只有受检停止能证明内核静止。
            let epoch = this.beginCancel()
            this.mon.lock()
            if (this.checked.isNone()) {
                this.checked = Some(CoreStop(epoch, this.timeoutMs, this.checkedStop))
            }
            this.mon.unlock()
            (this.checked.getOrThrow()).stop()
        } catch (e: Exception) {
            failure = Some(e)
        }
        this.mon.lock()
        this.stopInFlight = false
        this.mon.notifyAll(this.stopCid)
        this.mon.unlock()
        match (failure) {
            case Some(e) => throw e
            case None => ()
        }
    }
}
