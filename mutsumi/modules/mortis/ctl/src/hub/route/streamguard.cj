package mortis_ctl.hub.route

// 控制面长连接（/logs、/traffic、/connections、/memory 的 WS 与 NDJSON）资源守卫。
// 并发配额：单端点 16、全局 32；超限返回 429。写侧有界超时由 ResponseWriter / WsWriter
// 执行，慢消费者在超时后由 handler 的 finally 归还配额并关闭连接。

import std.collection.HashMap
import std.sync.Mutex

public let StreamQuotaPerEndpointLimit: Int64 = 16
public let StreamQuotaGlobalLimit: Int64 = 32
public let StreamWriteTimeoutMs: Int64 = 2000

public class StreamQuota {
    private let mux: Mutex = Mutex()
    private var perEndpoint: HashMap<String, Int64> = HashMap<String, Int64>()
    private var total: Int64 = 0
    private let perEndpointLimit: Int64
    private let globalLimit: Int64

    public init() {
        this.perEndpointLimit = StreamQuotaPerEndpointLimit
        this.globalLimit = StreamQuotaGlobalLimit
    }

    public init(perEndpointLimit: Int64, globalLimit: Int64) {
        this.perEndpointLimit = perEndpointLimit
        this.globalLimit = globalLimit
    }

    public func TryAcquire(endpoint: String): Bool {
        mux.lock()
        try {
            let cur = match (perEndpoint.get(endpoint)) {
                case Some(v) => v
                case None => 0
            }
            if (cur >= perEndpointLimit || total >= globalLimit) {
                return false
            }
            perEndpoint.add(endpoint, cur + 1)
            total += 1
            return true
        } finally {
            mux.unlock()
        }
    }

    public func Release(endpoint: String): Unit {
        mux.lock()
        try {
            let cur = match (perEndpoint.get(endpoint)) {
                case Some(v) => v
                case None => 0
            }
            if (cur <= 0) {
                return
            }
            if (cur == 1) {
                perEndpoint.remove(endpoint)
            } else {
                perEndpoint.add(endpoint, cur - 1)
            }
            if (total > 0) {
                total -= 1
            }
        } finally {
            mux.unlock()
        }
    }

    public func Active(endpoint: String): Int64 {
        mux.lock()
        try {
            return match (perEndpoint.get(endpoint)) {
                case Some(v) => v
                case None => 0
            }
        } finally {
            mux.unlock()
        }
    }

    public func ActiveTotal(): Int64 {
        mux.lock()
        try {
            return total
        } finally {
            mux.unlock()
        }
    }

    public func Reset(): Unit {
        mux.lock()
        try {
            perEndpoint = HashMap<String, Int64>()
            total = 0
        } finally {
            mux.unlock()
        }
    }
}

public let GlobalStreamQuota = StreamQuota()

public func WriteTooManyRequests(w: ResponseWriter, req: Request): Unit {
    w.Header().Set("Content-Type", "application/json")
    w.WriteHeader(429)
    renderJSON(w, req, ErrTooManyRequests)
}
