package clashic.vpn

import std.sync.{ConditionID, MultiConditionMonitor}

/**
 * VPN 会话（VpnSession.ts 移植，同步阻塞模型）。
 *
 * 编排 PacketEngine 与 VpnSystem：先验证引擎就绪，再创建系统 VPN，
 * attach 借来的 fd；stop 先停包 I/O 再拆系统接口。清理失败或创建
 * 结果未知时进入 cleanup-required，绝不盲目销毁。
 *
 * 并发模型：start() spawn 工作线程执行 startInternal（发布 startLive/
 * startDone 结果盒），调用线程阻塞直至结算并重抛其错误；stop() spawn
 * 任务线程执行取消与 stopInternal（发布 stopLive/stopDone/stopError），
 * 调用线程按 waitMs 等待 stopDone，超时抛 'stop still pending'（任务
 * 继续在后台执行）。重入 stop 走合流等待（超时逃逸由调用方处理）。
 */

/** 会话持有的系统连接契约（原 VpnSystem 接口）。 */
public interface VpnSystem {
    /** destroy 是否永久关闭此系统适配器。 */
    func isSingleUse(): Bool
    /** 拒绝具有不确定所有权，除非携带本可信实例在 create 结算后铸造的证明。 */
    func create(): Int64
    func destroy(): Unit
    /** 同步阻止尚未分发的预创建步骤。 */
    func invalidate(): Unit
    /** 仅本实例在 create 结算后铸造的“已确认创建需清理”证明才为 true。 */
    func ownsCreatedTunCleanup(error: Exception): Bool
    /** 仅本实例铸造的“创建未分发”证明才为 true。 */
    func ownsTunCreateNotDispatched(error: Exception): Bool
}

/** 包引擎契约（原 PacketEngine 接口）。 */
public interface PacketEngine {
    /** 验证就绪并在 connect 前为每个出站 socket 安排保护。 */
    func prepare(): Unit
    /** fd 是借来的；本接口不规定所有权或关闭。 */
    func attach(fd: Int64): Unit
    /** 必须及时请求取消在途的 prepare/attach。 */
    func requestCancel(): Unit
    /** 必须在部分 prepare 或 attach 之后安全，且可重复调用。 */
    func stop(): Unit
}

public enum SessionState {
    | Idle
    | Starting
    | Active
    | Stopping
    | CleanupRequired
    | Closed
}

extend SessionState {
    public operator func ==(rhs: SessionState): Bool {
        return match ((this, rhs)) {
            case (SessionState.Idle, SessionState.Idle) => true
            case (SessionState.Starting, SessionState.Starting) => true
            case (SessionState.Active, SessionState.Active) => true
            case (SessionState.Stopping, SessionState.Stopping) => true
            case (SessionState.CleanupRequired, SessionState.CleanupRequired) => true
            case (SessionState.Closed, SessionState.Closed) => true
            case _ => false
        }
    }

    public operator func !=(rhs: SessionState): Bool {
        return !(this == rhs)
    }
}

public class VpnSession {
    private let mon: MultiConditionMonitor = MultiConditionMonitor()
    private let startDoneCid: ConditionID
    private let stopDoneCid: ConditionID
    private var stateValue: SessionState = SessionState.Idle
    private var startLive: Bool = false
    private var startDone: Bool = false
    private var startError: Option<Exception> = None
    private var stopLive: Bool = false
    private var stopDone: Bool = false
    private var stopError: Option<Exception> = None
    private var cancelled: Bool = false
    private var engineCleanup: Bool = false
    private var vpnCleanup: Bool = false
    private var createOutcomeUnknown: Bool = false
    private var closed: Bool = false
    private let system: VpnSystem
    private let engine: Option<PacketEngine>
    private let singleUseSystem: Bool

    public init(system: VpnSystem, engine!: Option<PacketEngine> = None) {
        this.system = system
        this.engine = engine
        this.singleUseSystem = system.isSingleUse()
        this.mon.lock()
        this.startDoneCid = this.mon.newCondition()
        this.stopDoneCid = this.mon.newCondition()
        this.mon.unlock()
    }

    public prop state: SessionState {
        get() {
            this.mon.lock()
            try {
                this.stateValue
            } finally {
                this.mon.unlock()
            }
        }
    }

    public func start(): Unit {
        this.mon.lock()
        if (this.closed || this.stateValue != SessionState.Idle || this.startLive || this.stopLive) {
            this.mon.unlock()
            throw Exception("session is not idle")
        }
        match (this.engine) {
            case Some(_) => ()
            case None =>
                this.mon.unlock()
                throw Exception("no verified packet engine")
        }
        this.cancelled = false
        this.stateValue = SessionState.Starting
        this.startLive = true
        this.startDone = false
        this.startError = None
        let eng = this.engine.getOrThrow()
        this.mon.unlock()
        // 在调用适配器代码（含同步钩子）之前发布任务。
        spawn {
            var err: Option<Exception> = None
            try {
                this.startInternal(eng)
            } catch (e: Exception) {
                err = Some(e)
            }
            this.mon.lock()
            this.startLive = false
            this.startDone = true
            this.startError = err
            this.mon.notifyAll(this.startDoneCid)
            this.mon.unlock()
        }
        this.mon.lock()
        while (!this.startDone) {
            let _ = this.mon.wait(this.startDoneCid, timeout: Duration.second * 5)
        }
        let err = this.startError
        this.mon.unlock()
        match (err) {
            case Some(e) => throw e
            case None => ()
        }
    }

    private func startInternal(eng: PacketEngine): Unit {
        try {
            this.checkCancelled()
            this.mon.lock()
            this.engineCleanup = true
            this.mon.unlock()
            eng.prepare()
            this.checkCancelled()
            this.mon.lock()
            this.createOutcomeUnknown = true
            this.mon.unlock()
            var fd: Int64 = -1
            var createErr: Option<Exception> = None
            try {
                fd = this.system.create()
            } catch (e: Exception) {
                if (this.system.ownsCreatedTunCleanup(e)) {
                    this.mon.lock()
                    this.createOutcomeUnknown = false
                    this.vpnCleanup = true
                    this.mon.unlock()
                } else {
                    if (this.system.ownsTunCreateNotDispatched(e)) {
                        this.mon.lock()
                        this.createOutcomeUnknown = false
                        this.mon.unlock()
                    }
                }
                createErr = Some(e)
            }
            if (createErr.isSome()) {
                throw createErr.getOrThrow()
            }
            this.mon.lock()
            this.createOutcomeUnknown = false
            this.vpnCleanup = true
            this.mon.unlock()
            if (!isValidTunFd(fd)) {
                throw Exception("invalid TUN fd")
            }
            this.checkCancelled()
            eng.attach(fd)
            this.checkCancelled()
            this.mon.lock()
            this.stateValue = SessionState.Active
            this.mon.unlock()
        } catch (original: Exception) {
            var cleanupFailed = false
            try {
                this.cleanup()
            } catch (_) {
                cleanupFailed = true
            }
            if (cleanupFailed) {
                throw Exception("start failed and cleanup is required")
            }
            throw original
        }
    }

    private func checkCancelled(): Unit {
        this.mon.lock()
        let c = this.cancelled
        this.mon.unlock()
        if (c) {
            throw Exception("start cancelled")
        }
    }

    public func stop(waitMs!: Int64 = 5000): Unit {
        if (waitMs < 1 || waitMs > 60000) {
            throw Exception("invalid stop wait")
        }
        this.mon.lock()
        let joining = this.stopLive
        if (!joining) {
            this.cancelled = true
            this.stopLive = true
            this.stopDone = false
            this.stopError = None
            // 入口状态必须在 spawn 前读取：停止任务可能并发完成清理
            // 并把状态置回 Idle（TS 微任务保证同步段先行，此处需显式）。
            let st = this.stateValue
            this.mon.unlock()
            // 在调用可能重入的系统钩子之前发布共享停止任务。
            spawn {
                var err: Option<Exception> = None
                try {
                    try {
                        match (this.engine) {
                            case Some(e) => e.requestCancel()
                            case None => ()
                        }
                    } catch (_) {
                        // 清理仍会运行。
                    }
                    this.stopInternal()
                } catch (e: Exception) {
                    err = Some(e)
                }
                this.mon.lock()
                this.stopLive = false
                this.stopDone = true
                this.stopError = err
                this.mon.notifyAll(this.stopDoneCid)
                this.mon.unlock()
            }
            if (st != SessionState.Idle) {
                try {
                    if (this.singleUseSystem) {
                        this.mon.lock()
                        this.closed = true
                        this.mon.unlock()
                    }
                    this.system.invalidate()
                } catch (_) {
                    if (this.singleUseSystem) {
                        this.mon.lock()
                        this.closed = true
                        this.mon.unlock()
                    }
                    // 清理期间所有权仍会被检查。
                }
            }
        } else {
            this.mon.unlock()
        }
        this.mon.lock()
        while (!this.stopDone) {
            if (!(this.mon.wait(this.stopDoneCid, timeout: Duration.millisecond * waitMs))) {
                this.mon.unlock()
                throw Exception("stop still pending")
            }
        }
        let err = this.stopError
        this.mon.unlock()
        match (err) {
            case Some(e) => throw e
            case None => ()
        }
    }

    /** 永久拒绝重启；超时的 stop 仍在后台保持 pending。 */
    public func close(waitMs!: Int64 = 5000): Unit {
        this.mon.lock()
        this.closed = true
        this.mon.unlock()
        this.stop(waitMs: waitMs)
        this.mon.lock()
        if (this.stateValue == SessionState.Idle) {
            this.stateValue = SessionState.Closed
        }
        this.mon.unlock()
    }

    private func stopInternal(): Unit {
        this.mon.lock()
        if (this.startLive) {
            while (!this.startDone) {
                let _ = this.mon.wait(this.startDoneCid, timeout: Duration.second * 5)
            }
        }
        let doCleanup = this.engineCleanup || this.vpnCleanup
        this.mon.unlock()
        if (doCleanup) {
            this.cleanup()
        }
        this.mon.lock()
        let unknown = this.createOutcomeUnknown
        this.mon.unlock()
        if (unknown) {
            throw Exception("VPN ownership requires reconciliation")
        }
    }

    private func cleanup(): Unit {
        this.mon.lock()
        this.stateValue = SessionState.Stopping
        this.mon.unlock()
        // 先停包 I/O 再拆系统接口。被拒绝或 pending 的 stop 不能证明
        // 静止：保留 TUN 并允许重试。清理 pending 时平台可能终止进程。
        var failed = false
        this.mon.lock()
        let doEngine = this.engineCleanup
        let eng = this.engine
        this.mon.unlock()
        if (doEngine) {
            match (eng) {
                case Some(e) =>
                    try {
                        e.stop()
                        this.mon.lock()
                        this.engineCleanup = false
                        this.mon.unlock()
                    } catch (_) {
                        failed = true
                    }
                case None => ()
            }
        }
        this.mon.lock()
        let doVpn = this.vpnCleanup && !failed
        this.mon.unlock()
        if (doVpn) {
            try {
                this.system.destroy()
                this.mon.lock()
                this.vpnCleanup = false
                if (this.singleUseSystem) {
                    this.closed = true
                }
                this.mon.unlock()
            } catch (_) {
                failed = true
            }
        }
        this.mon.lock()
        if (failed || this.createOutcomeUnknown) {
            this.stateValue = SessionState.CleanupRequired
            this.mon.unlock()
            throw Exception("cleanup or VPN ownership reconciliation required")
        }
        this.stateValue = if (this.closed) {
            SessionState.Closed
        } else {
            SessionState.Idle
        }
        this.mon.unlock()
    }
}
