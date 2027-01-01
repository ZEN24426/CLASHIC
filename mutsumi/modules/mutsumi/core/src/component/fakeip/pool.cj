// fakeip Pool：fake-ip 生成器（对照 mihomo component/fakeip/pool.go）。
// Persistence=false 或 CachePath 为空时保持纯内存行为不变；两者同时开启时使用
// 轻量原子文件持久化（脏标记 + 请求驱动节流刷盘，零后台协程，StoreState/Close 同步刷盘）。
package mutsumi_core.component.fakeip

import mutsumi_base.common.netip
import std.collection.ArrayList
import std.sync.Mutex
import std.time.DateTime

let fakeIpFlushThrottleMs: Int64 = 2000

func fakeNowMs(): Int64 {
    return DateTime.now().toUnixTimeStamp().toMilliseconds()
}

// store 抽象存储（对照 Go store 接口）
public interface Store {
    func GetByHost(host: String): Option<netip.Addr>
    func PutByHost(host: String, ip: netip.Addr): Unit
    func GetByIP(ip: netip.Addr): Option<String>
    func PutByIP(ip: netip.Addr, host: String): Unit
    func DelByIP(ip: netip.Addr): Unit
    func Exist(ip: netip.Addr): Bool
    func CloneTo(store: Store): Unit
    func FlushFakeIP(): Option<Exception>
}

// Pool 对照 Go Pool
public class Pool {
    private let gateway: netip.Addr
    private let first: netip.Addr
    private let last: netip.Addr
    private var offset: netip.Addr
    private var cycle: Bool
    private let mux: Mutex = Mutex()
    private let ipnet: netip.Prefix
    private let pstore: Store
    let persistPath: String
    var persistDirty: Bool = false
    var persistClosed: Bool = false
    private var persistSeq: Int64 = 0
    private var lastFlushMs: Int64 = 0
    private let flushMu: Mutex = Mutex()

    // Lookup 返回 host 对应的 fake ip（RFC4343 大小写不敏感）
    public func Lookup(host0: String): netip.Addr {
        let host = host0.toAsciiLower()
        mux.lock()
        let cached = pstore.GetByHost(host)
        if (cached.isSome()) {
            mux.unlock()
            return cached.getOrThrow()
        }
        let ip = get(host)
        pstore.PutByHost(host, ip)
        markDirtyLocked()
        let doFlush = persistPath.size > 0 && !persistClosed &&
            (fakeNowMs() - lastFlushMs) >= fakeIpFlushThrottleMs
        mux.unlock()
        if (doFlush) {
            flushPersist(force: false)
        }
        return ip
    }

    // LookBack 返回 fake ip 对应的 host
    public func LookBack(ip: netip.Addr): Option<String> {
        mux.lock()
        let r = pstore.GetByIP(ip)
        mux.unlock()
        return r
    }

    // Exist 判断 ip 是否在池中
    public func Exist(ip: netip.Addr): Bool {
        mux.lock()
        let r = pstore.Exist(ip)
        mux.unlock()
        return r
    }

    // Gateway 返回网关 ip
    public func Gateway(): netip.Addr {
        return gateway
    }

    // Broadcast 返回最后一个 ip
    public func Broadcast(): netip.Addr {
        return last
    }

    // IPNet 返回原始前缀
    public func IPNet(): netip.Prefix {
        return ipnet
    }

    // CloneFrom 从旧池克隆缓存（先在旧池锁下快照再写入新池，避免双锁死锁与跨网段污染）
    public func CloneFrom(o: Pool) {
        o.mux.lock()
        let sameRange = (o.first == first && o.last == last)
        if (!sameRange) {
            o.mux.unlock()
            return
        }
        let oOffset = o.offset
        let oCycle = o.cycle
        var snap: Option<MemoryStore> = None
        if (let Some(ms) <- (o.pstore as MemoryStore)) {
            let tmp = MemoryStore(ms.size)
            ms.CloneTo(tmp)
            snap = Some(tmp)
        }
        o.mux.unlock()

        mux.lock()
        try {
            match (snap) {
                case Some(s) =>
                    s.CloneTo(pstore)
                    markDirtyLocked()
                case None =>
                    ()
            }
            offset = oOffset
            cycle = oCycle
        } finally {
            mux.unlock()
        }
    }

    // get 分配下一个 fake ip（须持锁）
    private func get(host: String): netip.Addr {
        offset = offset.Next()
        if (!(offset < last)) {
            cycle = true
            offset = first
        }
        if (cycle || pstore.Exist(offset)) {
            pstore.DelByIP(offset)
        }
        pstore.PutByIP(offset, host)
        return offset
    }

    // FlushFakeIP 清空池（持锁保护 pstore 与游标重置）
    public func FlushFakeIP(): Option<Exception> {
        mux.lock()
        var outErr: Option<Exception> = None
        try {
            let err = pstore.FlushFakeIP()
            outErr = err
            if (err.isNone()) {
                cycle = false
                offset = first.Prev()
                markDirtyLocked()
            }
        } finally {
            mux.unlock()
        }
        if (outErr.isNone() && persistPath.size > 0) {
            flushPersist(force: true)
        }
        return outErr
    }

    // StoreState 同步刷脏落盘（仅在启用持久化且存在未落盘脏数据时写文件）
    public func StoreState(): Unit {
        flushPersist(force: true)
    }

    // Close 同步刷盘并关闭持久层（后续内存 Lookup 仍可用，但不再触发任何磁盘写入）
    public func Close(): Unit {
        flushPersist(force: true)
        mux.lock()
        persistClosed = true
        mux.unlock()
    }

    private func markDirtyLocked(): Unit {
        persistDirty = true
        persistSeq += 1
    }

    func restoreState(state: FakeIpPersistState): Unit {
        mux.lock()
        try {
            for ((h, ip) in state.entries) {
                pstore.PutByIP(ip, h)
                pstore.PutByHost(h, ip)
            }
            let minOff = first.Prev()
            if (!(state.offset < minOff) && state.offset < last) {
                offset = state.offset
            } else {
                offset = minOff
            }
            cycle = state.cycle
            persistDirty = false
            lastFlushMs = fakeNowMs()
        } finally {
            mux.unlock()
        }
    }

    private func flushPersist(force!: Bool): Unit {
        if (persistPath.size == 0) {
            return
        }
        flushMu.lock()
        try {
            var snapOpt: Option<(Int64, Array<Byte>)> = None
            mux.lock()
            try {
                if (persistClosed || !persistDirty) {
                    return
                }
                if (!force && fakeNowMs() - lastFlushMs < fakeIpFlushThrottleMs) {
                    return
                }
                var entries = ArrayList<(String, netip.Addr)>()
                if (let Some(ms) <- (pstore as MemoryStore)) {
                    entries = ms.SnapshotHosts()
                }
                snapOpt = Some((persistSeq, encodeFakeIpState(ipnet.toString(), cycle, offset, entries)))
            } finally {
                mux.unlock()
            }
            if (let Some((seqAtSnap, buf)) <- snapOpt) {
                let werr = writeFakeIpFileAtomic(persistPath, buf)
                mux.lock()
                try {
                    lastFlushMs = fakeNowMs()
                    if (werr.isNone() && persistSeq == seqAtSnap) {
                        persistDirty = false
                    }
                } finally {
                    mux.unlock()
                }
            }
        } catch (_: Exception) {
        } finally {
            flushMu.unlock()
        }
    }

    init(gateway: netip.Addr, first: netip.Addr, last: netip.Addr, ipnet: netip.Prefix, store: Store,
        persistPath!: String = "") {
        this.gateway = gateway
        this.first = first
        this.last = last
        this.offset = first.Prev()
        this.cycle = false
        this.ipnet = ipnet
        this.pstore = store
        this.persistPath = persistPath
        this.lastFlushMs = fakeNowMs()
    }
}

// Options 对照 Go Options
public struct Options {
    public let IPNet: netip.Prefix
    // Size 内存最大条目数（Persistence 恒 false 时生效）
    public let Size: Int64
    // Persistence 开启后若 CachePath 非空则将分配映射原子落盘；否则纯内存
    public let Persistence: Bool
    public let CachePath: String

    public init(ipNet: netip.Prefix, size: Int64, persistence: Bool, cachePath!: String = "") {
        IPNet = ipNet
        Size = size
        Persistence = persistence
        CachePath = cachePath
    }
}

// PrefixLastIP 返回前缀最后一个地址（对照 netipx.PrefixLastIP：addr | ~mask）
func prefixLastIP(p: netip.Prefix): netip.Addr {
    let masked = p.Masked()
    let addr = masked.addr
    let bits = p.Bits()
    if (addr.Is4()) {
        // v4：4 字节
        let b = addr.As4()
        var out = Array<UInt8>(4, repeat: 0)
        let hostBits = 32 - bits
        for (idx in 0..4) {
            let hb = hostBits - (3 - idx) * 8
            if (hb >= 8) {
                out[idx] = 0xFF
            } else if (hb > 0) {
                out[idx] = b[idx] | (UInt8((1 << hb) - 1) & 0xFF)
            } else {
                out[idx] = b[idx]
            }
        }
        return netip.AddrFrom4(out)
    } else {
        // v6：16 字节
        let b = addr.As16()
        var out = Array<UInt8>(16, repeat: 0)
        let hostBits = 128 - bits
        for (idx in 0..16) {
            let hb = hostBits - (15 - idx) * 8
            if (hb >= 8) {
                out[idx] = 0xFF
            } else if (hb > 0) {
                out[idx] = b[idx] | (UInt8((1 << hb) - 1) & 0xFF)
            } else {
                out[idx] = b[idx]
            }
        }
        return netip.AddrFrom16(out)
    }
}

// NewPool 构造 Pool（对照 Go fakeip.New）
public func NewPool(options: Options): (Option<Pool>, Option<Exception>) {
    let hostAddr = options.IPNet.Masked().addr
    let gateway = hostAddr.Next()
    // 默认从 198.18.0.4 开始
    let first = gateway.Next().Next().Next()
    let last = prefixLastIP(options.IPNet)
    if (!options.IPNet.IsValid() || !first.IsValid() || !(first < last)) {
        return (None, Some(Exception("ipnet don't have valid ip")))
    }
    let store = newMemoryStore(options.Size)
    let persistPath = if (options.Persistence) { options.CachePath } else { "" }
    let pool = Pool(gateway, first, last, options.IPNet, store, persistPath: persistPath)
    if (persistPath.size > 0) {
        if (let Some(data) <- readFakeIpFileIfSmall(persistPath)) {
            if (let Some(state) <- decodeFakeIpState(data, options.IPNet.toString(), options.IPNet)) {
                pool.restoreState(state)
            }
        }
    }
    return (Some(pool), None)
}
