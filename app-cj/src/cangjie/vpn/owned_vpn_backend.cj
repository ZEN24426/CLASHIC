package clashic.vpn

import std.sync.{AtomicInt64, ConditionID, MultiConditionMonitor}

/**
 * 自有 VPN 后端（OwnedVpnBackend.ts 移植，同步阻塞模型）。
 *
 * 单次使用的系统连接：绝不调用遗留的 destroy-all，也绝不在未确认的
 * 创建后销毁。没有 ID 或平台错误外泄。原 WeakMap 证明改为 id+nonce：
 * backendId 全局唯一，pendingCreateProofNonce 单次消费。
 */

public struct OwnedVpnConfig {
    public let vpnId: String

    public init(vpnId: String) {
        this.vpnId = vpnId
    }
}

public interface OwnedVpnConnection {
    func generateVpnId(): String
    func create(config: OwnedVpnConfig): Int64
    func destroy(vpnId: String): Unit
    func protectProcessNet(): Unit
}

public enum OwnedVpnBackendState {
    | Idle
    | Protecting
    | Protected
    | Preparing
    | Creating
    | Active
    | Destroying
    | Uncertain
    | Closed
}

extend OwnedVpnBackendState {
    public operator func ==(rhs: OwnedVpnBackendState): Bool {
        return match ((this, rhs)) {
            case (OwnedVpnBackendState.Idle, OwnedVpnBackendState.Idle) => true
            case (OwnedVpnBackendState.Protecting, OwnedVpnBackendState.Protecting) => true
            case (OwnedVpnBackendState.Protected, OwnedVpnBackendState.Protected) => true
            case (OwnedVpnBackendState.Preparing, OwnedVpnBackendState.Preparing) => true
            case (OwnedVpnBackendState.Creating, OwnedVpnBackendState.Creating) => true
            case (OwnedVpnBackendState.Active, OwnedVpnBackendState.Active) => true
            case (OwnedVpnBackendState.Destroying, OwnedVpnBackendState.Destroying) => true
            case (OwnedVpnBackendState.Uncertain, OwnedVpnBackendState.Uncertain) => true
            case (OwnedVpnBackendState.Closed, OwnedVpnBackendState.Closed) => true
            case _ => false
        }
    }

    public operator func !=(rhs: OwnedVpnBackendState): Bool {
        return !(this == rhs)
    }
}

let ownedVpnBackendIdSeq: AtomicInt64 = AtomicInt64(0)
let ownedVpnProofNonceSeq: AtomicInt64 = AtomicInt64(0)

/** 创建未分发证明（原 undispatchedErrors WeakMap 条目；携带 backendId+nonce）。 */
public class OwnedVpnCreateNotDispatchedException <: Exception {
    public let backendId: Int64
    public let proofNonce: Int64

    init(backendId: Int64, proofNonce: Int64, message: String) {
        super(message)
        this.backendId = backendId
        this.proofNonce = proofNonce
    }
}

/** 销毁结果不确定证明（原 uncertainDestroyBackends WeakMap 条目；携带 backendId）。 */
public class OwnedVpnDestroyUncertainException <: Exception {
    public let backendId: Int64

    init(backendId: Int64, message: String) {
        super(message)
        this.backendId = backendId
    }
}

/** VPN ID 合法性：字节长 1..256 且每字节 0x21..0x7e（原 /^[\x21-\x7e]{1,256}$/）。 */
public func isValidOwnedVpnId(vpnId: String): Bool {
    let bytes = vpnId.toArray()
    if (bytes.size < 1 || bytes.size > 256) {
        return false
    }
    for (b in bytes) {
        if (b < 0x21 || b > 0x7e) {
            return false
        }
    }
    return true
}

public class OwnedVpnBackend <: TunBackend {
    private let backendId: Int64
    private let connect: () -> OwnedVpnConnection
    private let config: (String) -> OwnedVpnConfig
    private let onInvalidate: Option<() -> Unit>
    private let mon: MultiConditionMonitor = MultiConditionMonitor()
    private let destroyDoneCid: ConditionID
    private var stateValue: OwnedVpnBackendState = OwnedVpnBackendState.Idle
    private var closing: Bool = false
    private var connection: Option<OwnedVpnConnection> = None
    private var vpnIdValue: Option<String> = None
    private var pendingCreateProofNonce: Int64 = -1
    private var destroyLive: Bool = false
    private var destroyError: Option<Exception> = None

    public init(connect: () -> OwnedVpnConnection, config: (String) -> OwnedVpnConfig, onInvalidate!: Option<() -> Unit> = None) {
        this.backendId = ownedVpnBackendIdSeq.fetchAdd(1)
        this.connect = connect
        this.config = config
        this.onInvalidate = onInvalidate
        this.mon.lock()
        this.destroyDoneCid = this.mon.newCondition()
        this.mon.unlock()
    }

    public prop state: OwnedVpnBackendState {
        get() {
            this.mon.lock()
            try {
                this.stateValue
            } finally {
                this.mon.unlock()
            }
        }
    }

    private func beforeDispatch(): Exception {
        let nonce = ownedVpnProofNonceSeq.fetchAdd(1)
        this.mon.lock()
        // 另一个 create 可能正在准备或已持有该身份；任一情况下此错误
        // 都不能证明 VPN 未被创建。
        let register = this.stateValue != OwnedVpnBackendState.Preparing && this.vpnIdValue.isNone()
        if (register) {
            this.pendingCreateProofNonce = nonce
        }
        this.mon.unlock()
        return OwnedVpnCreateNotDispatchedException(this.backendId, nonce, "VPN creation not dispatched")
    }

    private func isClosingNow(): Bool {
        this.mon.lock()
        try {
            this.closing
        } finally {
            this.mon.unlock()
        }
    }

    /** 同步关闭新分发；不撤销 OS 级进程保护。 */
    public func invalidate(): Unit {
        this.mon.lock()
        if (this.closing) {
            this.mon.unlock()
            return
        }
        this.closing = true
        this.mon.unlock()
        match (this.onInvalidate) {
            case Some(f) =>
                try {
                    f()
                } catch (_) {
                    // 适配器仍对新分发关闭。
                }
            case None => ()
        }
    }

    /**
     * 保护后续 create/destroy 所用的同一个连接。此 API 无法撤销进程
     * 保护；失效后失败或迟到的完成仍不确定，本实例不可复用。
     */
    public func prepareProtection(protect: (OwnedVpnConnection) -> Unit): Unit {
        this.mon.lock()
        if (this.stateValue != OwnedVpnBackendState.Idle || this.closing) {
            this.mon.unlock()
            throw Exception("VPN protection unavailable")
        }
        this.stateValue = OwnedVpnBackendState.Protecting
        this.mon.unlock()
        try {
            let conn = this.connect()
            this.mon.lock()
            this.connection = Some(conn)
            this.mon.unlock()
            protect(conn)
            if (this.isClosingNow()) {
                throw Exception("VPN protection invalidated")
            }
            this.mon.lock()
            this.stateValue = OwnedVpnBackendState.Protected
            this.mon.unlock()
        } catch (_) {
            this.mon.lock()
            this.stateValue = OwnedVpnBackendState.Uncertain
            this.mon.unlock()
            throw Exception("VPN protection outcome unavailable")
        }
    }

    public func create(): Int64 {
        this.mon.lock()
        if (this.stateValue != OwnedVpnBackendState.Protected || this.connection.isNone()) {
            this.mon.unlock()
            throw this.beforeDispatch()
        }
        if (this.closing) {
            this.mon.unlock()
            throw this.beforeDispatch()
        }
        this.pendingCreateProofNonce = -1
        this.stateValue = OwnedVpnBackendState.Preparing
        let conn = this.connection.getOrThrow()
        this.mon.unlock()
        var id = ""
        var cfg = OwnedVpnConfig("")
        try {
            id = conn.generateVpnId()
            if (!isValidOwnedVpnId(id) || this.isClosingNow()) {
                throw Exception("unavailable")
            }
            cfg = this.config(id)
            if (cfg.vpnId != id || this.isClosingNow()) {
                throw Exception("unavailable")
            }
        } catch (_) {
            this.mon.lock()
            this.stateValue = if (this.closing) {
                OwnedVpnBackendState.Closed
            } else {
                OwnedVpnBackendState.Protected
            }
            this.mon.unlock()
            throw this.beforeDispatch()
        }
        this.mon.lock()
        this.vpnIdValue = Some(id)
        this.stateValue = OwnedVpnBackendState.Creating
        this.mon.unlock()
        var fd: Int64 = -1
        try {
            fd = conn.create(cfg)
        } catch (_) {
            // 被拒绝的系统调用仍可能有副作用。保留确切的连接与 ID，
            // 但没有所有权确认绝不销毁。
            this.mon.lock()
            this.stateValue = OwnedVpnBackendState.Uncertain
            this.mon.unlock()
            throw Exception("VPN creation outcome unavailable")
        }
        this.mon.lock()
        this.stateValue = OwnedVpnBackendState.Active
        this.mon.unlock()
        return fd
    }

    public func destroy(): Unit {
        this.mon.lock()
        if (this.destroyLive) {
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
        if (this.stateValue == OwnedVpnBackendState.Closed) {
            this.mon.unlock()
            return
        }
        if (this.stateValue != OwnedVpnBackendState.Active || this.connection.isNone() || this.vpnIdValue.isNone()) {
            this.mon.unlock()
            throw Exception("VPN ownership unavailable")
        }
        this.stateValue = OwnedVpnBackendState.Destroying
        this.destroyLive = true
        this.destroyError = None
        let conn = this.connection.getOrThrow()
        let id = this.vpnIdValue.getOrThrow()
        this.mon.unlock()
        var err: Option<Exception> = None
        try {
            conn.destroy(id)
            this.mon.lock()
            this.stateValue = OwnedVpnBackendState.Closed
            this.connection = None
            this.vpnIdValue = None
            this.mon.unlock()
        } catch (_) {
            // 拒绝可能跟随有效或部分的销毁。保留身份，但任何重试
            // 前需要独立对账。
            this.mon.lock()
            this.stateValue = OwnedVpnBackendState.Uncertain
            this.mon.unlock()
            err = Some(OwnedVpnDestroyUncertainException(this.backendId, "VPN destruction outcome unavailable"))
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

    /** 消费式：仅本后端最新铸造且未被消费的“创建未分发”证明才为 true。 */
    public func consumeCreateNotDispatchedProof(error: Exception): Bool {
        if (!(error is OwnedVpnCreateNotDispatchedException)) {
            return false
        }
        let e = error as OwnedVpnCreateNotDispatchedException
        if (e.isNone()) {
            return false
        }
        let proof = e.getOrThrow()
        this.mon.lock()
        let matched = proof.backendId == this.backendId && this.pendingCreateProofNonce != -1 && proof.proofNonce == this.pendingCreateProofNonce
        if (matched) {
            this.pendingCreateProofNonce = -1
        }
        this.mon.unlock()
        return matched
    }

    /** 非消费式：仅本后端铸造的“销毁结果不确定”证明才为 true。 */
    public func consumeDestroyUncertainProof(error: Exception): Bool {
        if (!(error is OwnedVpnDestroyUncertainException)) {
            return false
        }
        let e = error as OwnedVpnDestroyUncertainException
        if (e.isNone()) {
            return false
        }
        return (e.getOrThrow()).backendId == this.backendId
    }
}

/** 便捷谓词（原模块函数形态）。 */
public func isOwnedVpnCreateNotDispatchedFor(error: Exception, backend: OwnedVpnBackend): Bool {
    return backend.consumeCreateNotDispatchedProof(error)
}

public func isOwnedVpnDestroyUncertainFor(error: Exception, backend: OwnedVpnBackend): Bool {
    return backend.consumeDestroyUncertainProof(error)
}
