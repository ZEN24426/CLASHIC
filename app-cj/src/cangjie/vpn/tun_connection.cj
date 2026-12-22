package clashic.vpn

import std.sync.{AtomicInt64, ConditionID, MultiConditionMonitor}

/**
 * TUN 连接（TunConnection.ts 移植，同步阻塞模型）。
 *
 * 仅可在 VPN 扩展进程内使用；不关闭返回的 fd。后端拒绝可能跟随
 * 部分系统创建；未知所有权必须由平台对账，绝不盲目销毁。
 * destroy() 永久关闭本适配器；新会话需要新适配器。
 *
 * 并发模型：create()/destroy() 在调用线程内联执行；createLive/
 * destroyLive 门（完成事件盒）供 shutdown 工作线程 join。shutdown()
 * 立即返回句柄（spawn 后台任务线程），重入不死锁。
 */

/** TUN 后端端口（原 TunBackend 接口）。消费式证明接口模拟原 WeakMap 单次消费语义。 */
public interface TunBackend {
    func create(): Int64
    func destroy(): Unit
    /** 尽量阻止尚未分发的预创建准备；绝不销毁可能活动的 VPN。 */
    func invalidate(): Unit
    /** 消费式：仅当 error 是本后端铸造的“创建未分发”证明时返回 true（读后即焚）。 */
    func consumeCreateNotDispatchedProof(error: Exception): Bool
    /** 非消费式：仅当 error 是本后端铸造的“销毁结果不确定”证明时返回 true。 */
    func consumeDestroyUncertainProof(error: Exception): Bool
}

public enum TunState {
    | Idle
    | Authorizing
    | Creating
    | Active
    | Destroying
    | Uncertain
    | Closed
}

extend TunState {
    public operator func ==(rhs: TunState): Bool {
        return match ((this, rhs)) {
            case (TunState.Idle, TunState.Idle) => true
            case (TunState.Authorizing, TunState.Authorizing) => true
            case (TunState.Creating, TunState.Creating) => true
            case (TunState.Active, TunState.Active) => true
            case (TunState.Destroying, TunState.Destroying) => true
            case (TunState.Uncertain, TunState.Uncertain) => true
            case (TunState.Closed, TunState.Closed) => true
            case _ => false
        }
    }

    public operator func !=(rhs: TunState): Bool {
        return !(this == rhs)
    }
}

/** 原生 fd ABI 为有符号 32 位整数。 */
public func isValidTunFd(fd: Int64): Bool {
    return fd >= 0 && fd <= 2147483647
}

/** 系统创建已在目标机 2026-11-24/25 由 TUN I/O 探针验证；授权回调仍先行，
 * 使失败的保护回调继续拦截。 */
public func assertSystemTunStartBlocked(authorize: () -> Unit): Unit {
    authorize()
}

let tunOwnerIdSeq: AtomicInt64 = AtomicInt64(0)

/** 已确认系统创建后仍需协调者清理（原 CreatedTunCleanupRequiredError，
 * 归属绑定到铸造它的 TunConnection 实例，非消费式）。 */
public class CreatedTunCleanupRequiredException <: Exception {
    public let ownerId: Int64

    init(ownerId: Int64, message: String) {
        super(message)
        this.ownerId = ownerId
    }
}

/** 创建未分发（原 TunCreateNotDispatchedError，归属绑定同上）。 */
public class TunCreateNotDispatchedException <: Exception {
    public let ownerId: Int64

    init(ownerId: Int64, message: String) {
        super(message)
        this.ownerId = ownerId
    }
}

/** shutdown() 返回的 join 句柄：阻塞等待后台清理完成并重抛其结果。 */
public class TunShutdownHandle {
    private let conn: TunConnection

    init(conn: TunConnection) {
        this.conn = conn
    }

    public func join(): Unit {
        this.conn.joinShutdown()
    }
}

public open class TunConnection <: VpnSystem {
    private let ownerId: Int64
    private let authorizeFn: () -> Unit
    private let backend: TunBackend
    private let mon: MultiConditionMonitor = MultiConditionMonitor()
    private let createDoneCid: ConditionID
    private let destroyDoneCid: ConditionID
    private let shutdownDoneCid: ConditionID
    private var current: TunState = TunState.Idle
    private var closing: Bool = false
    private var createLive: Bool = false
    private var destroyLive: Bool = false
    private var destroyError: Option<Exception> = None
    private var shutdownLive: Bool = false
    private var shutdownError: Option<Exception> = None

    public init(authorize: () -> Unit, backend: TunBackend) {
        this.ownerId = tunOwnerIdSeq.fetchAdd(1)
        this.authorizeFn = authorize
        this.backend = backend
        this.mon.lock()
        this.createDoneCid = this.mon.newCondition()
        this.destroyDoneCid = this.mon.newCondition()
        this.shutdownDoneCid = this.mon.newCondition()
        this.mon.unlock()
    }

    public prop state: TunState {
        get() {
            this.mon.lock()
            try {
                this.current
            } finally {
                this.mon.unlock()
            }
        }
    }

    /** destroy 是否永久关闭本系统适配器。 */
    public func isSingleUse(): Bool {
        return true
    }

    public func create(): Int64 {
        this.mon.lock()
        if (this.closing || this.current != TunState.Idle) {
            this.mon.unlock()
            throw Exception("TUN is not idle")
        }
        // 先发布任务与锁，再调用任何可能重入的适配器。
        this.current = TunState.Authorizing
        this.createLive = true
        this.mon.unlock()
        var fd: Int64 = -1
        try {
            fd = this.createInternal()
        } finally {
            this.mon.lock()
            this.createLive = false
            this.mon.notifyAll(this.createDoneCid)
            this.mon.unlock()
        }
        return fd
    }

    private func createInternal(): Int64 {
        this.mon.lock()
        if (this.closing) {
            this.current = TunState.Closed
            this.mon.unlock()
            throw TunCreateNotDispatchedException(this.ownerId, "TUN is closing")
        }
        this.mon.unlock()
        try {
            // 在请求系统创建 TUN 之前确认保护已就绪。
            this.authorizeFn()
        } catch (_) {
            this.mon.lock()
            this.current = if (this.closing) {
                TunState.Closed
            } else {
                TunState.Idle
            }
            this.mon.unlock()
            // 绝不让授权回调冒充创建后错误。
            throw TunCreateNotDispatchedException(this.ownerId, "TUN authorization denied")
        }
        this.mon.lock()
        if (this.closing) {
            this.current = TunState.Closed
            this.mon.unlock()
            throw TunCreateNotDispatchedException(this.ownerId, "TUN is closing")
        }
        this.current = TunState.Creating
        this.mon.unlock()
        var fd: Int64 = -1
        try {
            fd = this.backend.create()
        } catch (e: Exception) {
            let notDispatched = this.backend.consumeCreateNotDispatchedProof(e)
            this.mon.lock()
            if (notDispatched) {
                this.current = if (this.closing) {
                    TunState.Closed
                } else {
                    TunState.Idle
                }
                this.mon.unlock()
                throw TunCreateNotDispatchedException(this.ownerId, "TUN creation was not dispatched")
            }
            this.current = TunState.Uncertain
            this.mon.unlock()
            throw Exception("TUN create outcome requires reconciliation")
        }
        this.mon.lock()
        this.current = TunState.Active
        let isClosing = this.closing
        this.mon.unlock()
        // 迟到的成功创建属于本实例，但其 fd 绝不能到达调用方。
        // 协调者必须先停包 I/O，再显式销毁已确认的连接。
        if (isClosing) {
            throw CreatedTunCleanupRequiredException(this.ownerId, "TUN creation completed during shutdown")
        }
        // 已结算的 create 即代表所有权，即使返回了畸形 fd；
        // 调用方仍须执行 destroy，且不得把该 fd 交给引擎。
        if (!isValidTunFd(fd)) {
            throw CreatedTunCleanupRequiredException(this.ownerId, "invalid TUN fd after successful create")
        }
        return fd
    }

    public func destroy(): Unit {
        this.mon.lock()
        if (this.destroyLive) {
            // 与在途销毁合流：等待其完成后按同一结果返回/重抛。
            while (this.destroyLive) {
                let _ = this.mon.wait(this.destroyDoneCid, timeout: Duration.second * 5)
            }
            let err = this.destroyError
            this.mon.unlock()
            match (err) {
                case Some(e) => throw e
                case None => ()
            }
            return
        }
        if (this.current == TunState.Closed) {
            this.mon.unlock()
            return
        }
        if (this.current == TunState.Idle) {
            this.current = TunState.Closed
            this.mon.unlock()
            return
        }
        if (this.current != TunState.Active) {
            this.mon.unlock()
            throw Exception("TUN ownership is not confirmed")
        }
        this.current = TunState.Destroying
        this.destroyLive = true
        this.destroyError = None
        this.mon.unlock()
        var err: Option<Exception> = None
        try {
            this.backend.destroy()
            this.mon.lock()
            this.current = TunState.Closed
            this.mon.unlock()
        } catch (e: Exception) {
            let uncertain = this.backend.consumeDestroyUncertainProof(e)
            this.mon.lock()
            this.current = if (uncertain) {
                TunState.Uncertain
            } else {
                TunState.Active
            }
            this.mon.unlock()
            err = Some(Exception("TUN destroy failed"))
        }
        this.mon.lock()
        this.destroyLive = false
        this.destroyError = err
        this.mon.notifyAll(this.destroyDoneCid)
        this.mon.unlock()
        match (err) {
            case Some(e) => throw e
            case None => ()
        }
    }

    /** 同步拒绝后续工作，不销毁可能活动的 TUN。 */
    public func invalidate(): Unit {
        this.mon.lock()
        this.closing = true
        this.mon.unlock()
        try {
            this.backend.invalidate()
        } catch (_) {
            // 所有权在 create 结算时仍会被检查。
        }
        this.mon.lock()
        if (this.current == TunState.Idle) {
            this.current = TunState.Closed
        }
        this.mon.unlock()
    }

    /** 后台清理任务是否仍在进行。 */
    public func isShutdownPending(): Bool {
        this.mon.lock()
        try {
            this.shutdownLive
        } finally {
            this.mon.unlock()
        }
    }

    /**
     * 同步失效本适配器，随后仅清理已确认归属的连接。尽力而为：
     * 平台 onDestroy 回调是 void 的，不保证在该任务结算期间维持进程存活。
     * 未来的包引擎必须先停 I/O 再调用本方法。立即返回句柄；
     * 从 authorize 回调重入不会死锁。
     */
    public func shutdown(): TunShutdownHandle {
        this.invalidate()
        this.mon.lock()
        let already = this.shutdownLive
        this.mon.unlock()
        if (!already) {
            this.mon.lock()
            if (!this.shutdownLive) {
                this.shutdownLive = true
                this.shutdownError = None
                this.mon.unlock()
                spawn {
                    var err: Option<Exception> = None
                    try {
                        this.shutdownInternal()
                    } catch (e: Exception) {
                        err = Some(e)
                    }
                    this.mon.lock()
                    this.shutdownLive = false
                    this.shutdownError = err
                    this.mon.notifyAll(this.shutdownDoneCid)
                    this.mon.unlock()
                }
                return TunShutdownHandle(this)
            }
            this.mon.unlock()
        }
        return TunShutdownHandle(this)
    }

    func joinShutdown(): Unit {
        this.mon.lock()
        while (this.shutdownLive) {
            let _ = this.mon.wait(this.shutdownDoneCid, timeout: Duration.second * 5)
        }
        let err = this.shutdownError
        this.mon.unlock()
        match (err) {
            case Some(e) => throw e
            case None => ()
        }
    }

    private func shutdownInternal(): Unit {
        this.mon.lock()
        while (this.createLive) {
            let _ = this.mon.wait(this.createDoneCid, timeout: Duration.second * 5)
        }
        this.mon.unlock()
        this.mon.lock()
        while (this.destroyLive) {
            let _ = this.mon.wait(this.destroyDoneCid, timeout: Duration.second * 5)
        }
        this.mon.unlock()
        this.mon.lock()
        let st = this.current
        this.mon.unlock()
        if (st == TunState.Active) {
            this.destroy()
        }
        this.mon.lock()
        let final = this.current
        this.mon.unlock()
        if (final == TunState.Uncertain) {
            throw Exception("TUN ownership requires reconciliation")
        }
        if (final == TunState.Idle) {
            this.mon.lock()
            this.current = TunState.Closed
            this.mon.unlock()
        }
    }

    /** 仅识别为本实例铸造的“需清理”证明。 */
    public func ownsCreatedTunCleanup(error: Exception): Bool {
        if (error is CreatedTunCleanupRequiredException) {
            let e = error as CreatedTunCleanupRequiredException
            if (e.isSome()) {
                return (e.getOrThrow()).ownerId == this.ownerId
            }
        }
        return false
    }

    /** 仅识别为本实例铸造的“创建未分发”证明。 */
    public func ownsTunCreateNotDispatched(error: Exception): Bool {
        if (error is TunCreateNotDispatchedException) {
            let e = error as TunCreateNotDispatchedException
            if (e.isSome()) {
                return (e.getOrThrow()).ownerId == this.ownerId
            }
        }
        return false
    }
}

/** 便捷谓词（原模块函数形态；归属判定委托给实例）。 */
public func isCreatedTunCleanupRequiredFor(error: Exception, owner: TunConnection): Bool {
    return owner.ownsCreatedTunCleanup(error)
}

public func isTunCreateNotDispatchedFor(error: Exception, owner: TunConnection): Bool {
    return owner.ownsTunCreateNotDispatched(error)
}
