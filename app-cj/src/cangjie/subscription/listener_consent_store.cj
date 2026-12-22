package clashic.subscription

import std.sync.MultiConditionMonitor

/** 固定格式的本地偏好。不含任何配置数据或 listener 值。 */
public interface ListenerConsentBackend {
    /** 读取持久化偏好原文；无偏好时返回 None。读取可能已提交后才失败。 */
    func read(): Option<String>
    /** 写入持久化偏好原文。写入可能已提交后才失败。 */
    func write(value: String): Unit
}

/** VPN 侧 startWithListenerChoice 所需的读取端口。
 *  TS 中为跨包结构化接口；仓颉 nominal typing 下由 ListenerConsentStore
 *  显式实现（接口定义于 subscription 包以避免 vpn↔subscription 互导环）。 */
public interface ListenerChoiceReader {
    func startWithSnapshot<T>(dispatch: (Bool) -> T): T
}

/** 仅接受精确的固定格式串；其余一律拒绝。 */
public func parseListenerConsent(value: String): Bool {
    if (value == "{\"version\":1,\"approved\":false}") {
        return false
    }
    if (value == "{\"version\":1,\"approved\":true}") {
        return true
    }
    throw Exception("listener preference unavailable")
}

/** 单一 UI 进程写者。失败的读/写毒化实例，因为被拒绝的写可能已经提交。
 *  绝不从不可读或畸形值推断批准。VPN 命令必须携带新鲜快照。
 *
 *  并发模型（相对 TS promise 队列的同步阻塞映射）：
 *  - queueMon：串行化排队任务（含阻塞 backend 调用），失败毒化实例；
 *  - stateMon：仅保护 startLocked/startPending（start 入口与快照期间可被
 *    其他线程查询 lockedForStart / 尝试 setApproved）；
 *  - loaded/failed/approved 仅在持有 queueMon 时访问，两把锁从不嵌套。 */
public class ListenerConsentStore <: ListenerChoiceReader {
    private let backend: ListenerConsentBackend
    private let queueMon: MultiConditionMonitor = MultiConditionMonitor()
    private let stateMon: MultiConditionMonitor = MultiConditionMonitor()
    private var loaded: Bool = false
    private var failed: Bool = false
    private var approved: Bool = false
    private var startLocked: Bool = false
    private var startPending: Bool = false

    public init(backend: ListenerConsentBackend) {
        this.backend = backend
    }

    /** 串行执行任务；实例已毒化则拒绝执行。任何任务失败毒化实例并统一抛
     *  'listener preference unavailable'（吞原始错误，匹配 TS enqueue catch 语义）。 */
    private func runQueued<T>(task: () -> T): T {
        this.queueMon.lock()
        if (this.failed) {
            this.queueMon.unlock()
            throw Exception("listener preference unavailable")
        }
        try {
            let result = task()
            this.queueMon.unlock()
            return result
        } catch (_) {
            this.failed = true
            this.queueMon.unlock()
            throw Exception("listener preference unavailable")
        }
    }

    /** 仅在持有 queueMon 时调用。缺失的偏好显式视为未批准。 */
    private func ensureLoadedInternal(): Bool {
        if (this.loaded) {
            return this.approved
        }
        let raw = this.backend.read()
        let value = match (raw) {
            case None => false
            case Some(s) => parseListenerConsent(s)
        }
        this.approved = value
        this.loaded = true
        return value
    }

    /** 缺失的偏好显式视为未批准。 */
    public func load(): Bool {
        return this.runQueued({ => this.ensureLoadedInternal() })
    }

    /** 在 VPN 控制器确认停止、或确认 start 未创建请求之前，选择保持锁定。 */
    public prop lockedForStart: Bool {
        get() {
            this.stateMon.lock()
            try {
                this.startLocked
            } finally {
                this.stateMon.unlock()
            }
        }
    }

    /** 快照经队列读取；dispatch 在队列之外运行，其失败不毒化队列。
     *  startPending 在 dispatch 完成前保持为真。 */
    public func startWithSnapshot<T>(dispatch: (Bool) -> T): T {
        this.stateMon.lock()
        if (this.startLocked) {
            this.stateMon.unlock()
            throw Exception("listener choice locked")
        }
        this.startLocked = true
        this.startPending = true
        this.stateMon.unlock()
        try {
            let snapshot = this.runQueued({ => this.ensureLoadedInternal() })
            let result = dispatch(snapshot)
            this.stateMon.lock()
            this.startPending = false
            this.stateMon.unlock()
            return result
        } catch (e: Exception) {
            this.stateMon.lock()
            this.startPending = false
            this.stateMon.unlock()
            throw e
        }
    }

    /** 由 VPN 面板在客户端安定后调用。 */
    public func releaseStartLock(): Bool {
        this.stateMon.lock()
        if (!this.startLocked || this.startPending) {
            this.stateMon.unlock()
            return false
        }
        this.startLocked = false
        this.stateMon.unlock()
        return true
    }

    public func setApproved(value: Bool): Bool {
        this.stateMon.lock()
        if (this.startLocked) {
            this.stateMon.unlock()
            throw Exception("listener choice locked")
        }
        this.stateMon.unlock()
        return this.runQueued({ =>
            this.ensureLoadedInternal()
            let encoded: String
            if (value) {
                encoded = "{\"version\":1,\"approved\":true}"
            } else {
                encoded = "{\"version\":1,\"approved\":false}"
            }
            this.backend.write(encoded)
            let readBack = this.backend.read()
            match (readBack) {
                case Some(s) =>
                    if (s != encoded) {
                        throw Exception("write was not confirmed")
                    }
                case None =>
                    throw Exception("write was not confirmed")
            }
            this.approved = value
            return value
        })
    }
}
