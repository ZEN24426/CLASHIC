package mutsumi_core.engine

// EngineInstance：可独立创建与销毁的内核上下文容器。
// 集中持有一套独立的统计账本、CA 池、DNS/Resolver 状态、Geo/规则代际、
// Anti-Loop 端口表与 ShrinkMemory 回调钩子；既有全局入口统一委托到 Default()。
// 本包只依赖 std / mutsumi_base / mutsumi_contract，处于依赖图底层，避免与
// component.* / tunnel / dns 形成包级环。

import std.collection.{ArrayList, HashMap, HashSet}
import std.sync.{AtomicInt64, Mutex}

import mutsumi_base.common.netip

public class EngineStatisticLedger {
    private let uploadTotal: AtomicInt64 = AtomicInt64(0)
    private let downloadTotal: AtomicInt64 = AtomicInt64(0)

    public init() {}

    public func PushUploaded(size: Int64): Unit {
        uploadTotal.fetchAdd(size)
    }

    public func PushDownloaded(size: Int64): Unit {
        downloadTotal.fetchAdd(size)
    }

    public func UploadTotal(): Int64 {
        return uploadTotal.load()
    }

    public func DownloadTotal(): Int64 {
        return downloadTotal.load()
    }

    public func Totals(): (Int64, Int64) {
        return (uploadTotal.load(), downloadTotal.load())
    }

    public func Reset(): Unit {
        uploadTotal.store(0)
        downloadTotal.store(0)
    }
}

public class EngineCaPool {
    private let mu: Mutex = Mutex()
    private var pem: String = ""
    private var bytes: Int64 = 0
    private var generation: Int64 = 0

    public init() {}

    public func Generation(): Int64 {
        this.mu.lock()
        try {
            return this.generation
        } finally {
            this.mu.unlock()
        }
    }

    public func Pem(): String {
        this.mu.lock()
        try {
            return this.pem
        } finally {
            this.mu.unlock()
        }
    }

    public func Bytes(): Int64 {
        this.mu.lock()
        try {
            return this.bytes
        } finally {
            this.mu.unlock()
        }
    }

    public func Reset(): Unit {
        this.mu.lock()
        try {
            this.pem = ""
            this.bytes = 0
            this.generation += 1
        } finally {
            this.mu.unlock()
        }
    }

    public func AddPem(normalized: String, limitBytes: Int64): Option<Exception> {
        let addLen = Int64(normalized.toArray().size)
        this.mu.lock()
        try {
            if (this.bytes + addLen > limitBytes) {
                return Some(Exception("ca: global CA PEM pool exceeds limit (${this.bytes + addLen} > ${limitBytes})"))
            }
            this.pem += normalized
            this.bytes += addLen
            this.generation += 1
        } finally {
            this.mu.unlock()
        }
        return None
    }
}

public class EngineDnsState {
    private let mu: Mutex = Mutex()
    private var servers: Array<String> = Array<String>(0, repeat: "")
    private let clearGeneration: AtomicInt64 = AtomicInt64(0)
    private let resetGeneration: AtomicInt64 = AtomicInt64(0)

    public init() {}

    public func SetServers(list: Array<String>): Unit {
        let copy = ArrayList<String>()
        for (s in list) {
            let t = s.trimAscii()
            if (t != "") {
                copy.add(t)
            }
        }
        this.mu.lock()
        try {
            this.servers = copy.toArray()
        } finally {
            this.mu.unlock()
        }
    }

    public func Servers(): Array<String> {
        this.mu.lock()
        try {
            let out = ArrayList<String>()
            for (s in this.servers) {
                out.add(s)
            }
            return out.toArray()
        } finally {
            this.mu.unlock()
        }
    }

    public func ClearServers(): Unit {
        this.mu.lock()
        try {
            this.servers = Array<String>(0, repeat: "")
        } finally {
            this.mu.unlock()
        }
    }

    public func RecordClearCache(): Unit {
        this.clearGeneration.fetchAdd(1)
    }

    public func RecordResetConnection(): Unit {
        this.resetGeneration.fetchAdd(1)
    }

    public func ClearCacheGeneration(): Int64 {
        return this.clearGeneration.load()
    }

    public func ResetConnectionGeneration(): Int64 {
        return this.resetGeneration.load()
    }
}

public class EngineGeoState {
    private let geoSiteGen: AtomicInt64 = AtomicInt64(0)
    private let geoIPGen: AtomicInt64 = AtomicInt64(0)
    private let ruleGen: AtomicInt64 = AtomicInt64(0)
    private let providerGen: AtomicInt64 = AtomicInt64(0)

    public init() {}

    public func GeoSiteGeneration(): Int64 {
        return this.geoSiteGen.load()
    }

    public func GeoIPGeneration(): Int64 {
        return this.geoIPGen.load()
    }

    public func BumpGeoSiteGeneration(): Unit {
        this.geoSiteGen.fetchAdd(1)
    }

    public func BumpGeoIPGeneration(): Unit {
        this.geoIPGen.fetchAdd(1)
    }

    public func RuleGeneration(): Int64 {
        return this.ruleGen.load()
    }

    public func BumpRuleGeneration(): Unit {
        this.ruleGen.fetchAdd(1)
    }

    public func ProviderGeneration(): Int64 {
        return this.providerGen.load()
    }

    public func BumpProviderGeneration(): Unit {
        this.providerGen.fetchAdd(1)
    }
}

class EngineAntiLoopBinding {
    let ports: HashSet<UInt16> = HashSet<UInt16>()
    let addrs: HashSet<netip.Addr> = HashSet<netip.Addr>()
}

public class EngineAntiLoopTable {
    private let mu: Mutex = Mutex()
    private let sources: HashMap<String, EngineAntiLoopBinding> = HashMap<String, EngineAntiLoopBinding>()

    public init() {}

    public func Update(source: String, ports: HashSet<UInt16>, addrs: HashSet<netip.Addr>): Unit {
        let nb = EngineAntiLoopBinding()
        for (p in ports) {
            nb.ports.add(p)
        }
        for (a in addrs) {
            nb.addrs.add(a)
        }
        this.mu.lock()
        try {
            if (this.sources.contains(source)) {
                this.sources.remove(source)
            }
            this.sources.add(source, nb)
        } finally {
            this.mu.unlock()
        }
    }

    public func ClearSource(source: String): Unit {
        this.mu.lock()
        try {
            if (this.sources.contains(source)) {
                this.sources.remove(source)
            }
        } finally {
            this.mu.unlock()
        }
    }

    public func ClearAll(): Unit {
        this.mu.lock()
        try {
            let names = this.sources.keys().toArray()
            var i: Int64 = 0
            while (i < names.size) {
                this.sources.remove(names[i])
                i += 1
            }
        } finally {
            this.mu.unlock()
        }
    }

    public func ActivePorts(): Array<UInt16> {
        let ports = HashSet<UInt16>()
        this.mu.lock()
        try {
            for ((_, b) in this.sources) {
                for (p in b.ports) {
                    ports.add(p)
                }
            }
        } finally {
            this.mu.unlock()
        }
        let out = ArrayList<UInt16>()
        for (p in ports) {
            out.add(p)
        }
        return out.toArray()
    }

    public func FindActivePortAndAddrs(port: UInt16): (Bool, HashSet<netip.Addr>) {
        let allAddrs = HashSet<netip.Addr>()
        var active = false
        this.mu.lock()
        try {
            for ((_, b) in this.sources) {
                if (b.ports.contains(port)) {
                    active = true
                    break
                }
            }
            if (active) {
                for ((_, b) in this.sources) {
                    for (a in b.addrs) {
                        allAddrs.add(a)
                    }
                }
            }
        } finally {
            this.mu.unlock()
        }
        return (active, allAddrs)
    }
}


let defaultEngineInstance: EngineInstance = EngineInstance("default")

public class EngineInstance {
    public let id: String
    private let mu: Mutex = Mutex()
    private var closed: Bool = false
    private let statistics: EngineStatisticLedger = EngineStatisticLedger()
    private let ca: EngineCaPool = EngineCaPool()
    private let dns: EngineDnsState = EngineDnsState()
    private let geo: EngineGeoState = EngineGeoState()
    private let antiLoop: EngineAntiLoopTable = EngineAntiLoopTable()
    private let hooksMu: Mutex = Mutex()
    private let shrinkHooks: HashMap<String, (Bool) -> Int64> = HashMap<String, (Bool) -> Int64>()

    public init(id: String) {
        this.id = id
    }

    public static func Default(): EngineInstance {
        return defaultEngineInstance
    }

    public static func Create(id: String): EngineInstance {
        return EngineInstance(id)
    }

    public func IsClosed(): Bool {
        this.mu.lock()
        try {
            return this.closed
        } finally {
            this.mu.unlock()
        }
    }

    // Close 幂等销毁：仅清空本实例自身状态，绝不影响其它实例或 Default()。
    public func Close(): Unit {
        this.mu.lock()
        var already = false
        try {
            if (this.closed) {
                already = true
            } else {
                this.closed = true
            }
        } finally {
            this.mu.unlock()
        }
        if (already) {
            return
        }
        this.ca.Reset()
        this.antiLoop.ClearAll()
        this.dns.ClearServers()
        this.statistics.Reset()
        this.hooksMu.lock()
        try {
            let names = this.shrinkHooks.keys().toArray()
            var i: Int64 = 0
            while (i < names.size) {
                this.shrinkHooks.remove(names[i])
                i += 1
            }
        } finally {
            this.hooksMu.unlock()
        }
    }

    public func StatisticLedger(): EngineStatisticLedger {
        return this.statistics
    }

    public func CaPool(): EngineCaPool {
        return this.ca
    }

    public func DnsState(): EngineDnsState {
        return this.dns
    }

    public func GeoState(): EngineGeoState {
        return this.geo
    }

    public func AntiLoop(): EngineAntiLoopTable {
        return this.antiLoop
    }

    public func RegisterShrinkHook(name: String, hook: (Bool) -> Int64): Unit {
        this.hooksMu.lock()
        try {
            if (this.shrinkHooks.contains(name)) {
                this.shrinkHooks.remove(name)
            }
            this.shrinkHooks.add(name, hook)
        } finally {
            this.hooksMu.unlock()
        }
    }

    public func UnregisterShrinkHook(name: String): Bool {
        this.hooksMu.lock()
        try {
            let hit = this.shrinkHooks.contains(name)
            if (hit) {
                this.shrinkHooks.remove(name)
            }
            return hit
        } finally {
            this.hooksMu.unlock()
        }
    }

    public func ShrinkHookCount(): Int64 {
        this.hooksMu.lock()
        try {
            return this.shrinkHooks.size
        } finally {
            this.hooksMu.unlock()
        }
    }

    public func ShrinkMemoryHooks(aggressive: Bool): Int64 {
        let snapshot = ArrayList<(Bool) -> Int64>()
        this.hooksMu.lock()
        try {
            for ((_, h) in this.shrinkHooks) {
                snapshot.add(h)
            }
        } finally {
            this.hooksMu.unlock()
        }
        var total: Int64 = 0
        for (h in snapshot) {
            try {
                total += h(aggressive)
            } catch (_: Exception) {
                ()
            }
        }
        return total
    }
}

