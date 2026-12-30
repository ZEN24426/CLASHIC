package mutsumi_core.component.nat

// 对齐 mihomo component/nat/table.go。
// 实现 constant/adapters.cj 的 NatTable 接口
// （GetOrCreate 返回 GetOrCreateResult，GetForLocalConn 返回 Option<PacketConn>，
// GetOrCreateLockForLocalConn 返回 utils.CondEntry）。

import std.collection.ArrayList
import std.sync.Mutex
import std.time.DateTime

import mutsumi_base.common.net
import mutsumi_base.common.utils
import mutsumi_base.common.xsync
import mutsumi_contract.constant

class natEntry {
    var PacketSender: constant.PacketSender
    let LocalUDPConnMap = xsync.New<String, net.PacketConn>()
    let LocalLockMap = xsync.New<String, utils.Cond>()
    var lastActiveMs: Int64

    init(packetSender: constant.PacketSender, nowMs: Int64) {
        this.PacketSender = packetSender
        this.lastActiveMs = nowMs
    }
}

class natEvictState {
    var found: Bool = false
    var oldestTs: Int64 = 0
    var oldestKey: String = ""
}

public class Table <: constant.NatTable {
    let mapping = xsync.New<String, natEntry>()
    private let mu: Mutex = Mutex()
    public let maxEntries: Int64
    public let ttlMs: Int64

    public init() {
        this.maxEntries = 4096
        this.ttlMs = 120_000
    }

    public init(maxEntries: Int64, ttlMs: Int64) {
        this.maxEntries = if (maxEntries > 0) { maxEntries } else { 4096 }
        this.ttlMs = if (ttlMs > 0) { ttlMs } else { 120_000 }
    }

    private func nowMs(): Int64 {
        return DateTime.now().toUnixTimeStamp().toMilliseconds()
    }

    public func Get(key: String): Option<constant.PacketSender> {
        mu.lock()
        try {
            match (mapping.Load(key)) {
                case Some(entry) =>
                    entry.lastActiveMs = nowMs()
                    return Some(entry.PacketSender)
                case None =>
                    return None
            }
        } finally {
            mu.unlock()
        }
    }

    public func GetOrCreate(key: String, maker: () -> constant.PacketSender): constant.GetOrCreateResult {
        mu.lock()
        try {
            let now = nowMs()
            if (let Some(entry) <- mapping.Load(key)) {
                entry.lastActiveMs = now
                return constant.GetOrCreateResult(entry.PacketSender, true)
            }
            if (mapping.Size() >= maxEntries) {
                sweepExpiredLocked(now)
                if (mapping.Size() >= maxEntries) {
                    evictOldestLocked()
                }
            }
            let created = natEntry(maker(), now)
            mapping.Store(key, created)
            return constant.GetOrCreateResult(created.PacketSender, false)
        } finally {
            mu.unlock()
        }
    }

    public func Delete(key: String): Unit {
        mu.lock()
        try {
            mapping.Delete(key)
        } finally {
            mu.unlock()
        }
    }

    public func SweepExpired(nowMs: Int64): Int64 {
        mu.lock()
        try {
            return sweepExpiredLocked(nowMs)
        } finally {
            mu.unlock()
        }
    }

    private func sweepExpiredLocked(nowMs: Int64): Int64 {
        let dead = ArrayList<String>()
        mapping.Range({ k: String, v: natEntry =>
            if (nowMs - v.lastActiveMs > ttlMs) {
                dead.add(k)
            }
            return true
        })
        for (k in dead) {
            mapping.Delete(k)
        }
        return Int64(dead.size)
    }

    private func evictOldestLocked(): Unit {
        let st = natEvictState()
        mapping.Range({ k: String, v: natEntry =>
            if (!st.found || v.lastActiveMs < st.oldestTs) {
                st.found = true
                st.oldestTs = v.lastActiveMs
                st.oldestKey = k
            }
            return true
        })
        if (st.found) {
            mapping.Delete(st.oldestKey)
        }
    }

    public func GetForLocalConn(lAddr: String, rAddr: String): Option<net.PacketConn> {
        match (getEntry(lAddr)) {
            case Some(entry) =>
                return entry.LocalUDPConnMap.Load(rAddr)
            case None =>
                return None
        }
    }

    public func AddForLocalConn(lAddr: String, rAddr: String, conn: net.PacketConn): Bool {
        match (getEntry(lAddr)) {
            case Some(entry) =>
                entry.LocalUDPConnMap.Store(rAddr, conn)
                return true
            case None =>
                return false
        }
    }

    public func RangeForLocalConn(lAddr: String, f: (String, net.PacketConn) -> Bool): Unit {
        match (getEntry(lAddr)) {
            case Some(entry) =>
                entry.LocalUDPConnMap.Range(f)
            case None =>
                ()
        }
    }

    public func GetOrCreateLockForLocalConn(lAddr: String, key: String): utils.CondEntry {
        match (getEntry(lAddr)) {
            case Some(entry) =>
                let (cond, loaded) = entry.LocalLockMap.LoadOrStoreFn(key, { => utils.Cond() })
                return utils.CondEntry(cond, loaded)
            case None =>
                return utils.CondEntry(None, false)
        }
    }

    public func DeleteForLocalConn(lAddr: String, key: String): Unit {
        match (getEntry(lAddr)) {
            case Some(entry) =>
                entry.LocalUDPConnMap.Delete(key)
            case None =>
                ()
        }
    }

    public func DeleteLockForLocalConn(lAddr: String, key: String): Unit {
        match (getEntry(lAddr)) {
            case Some(entry) =>
                entry.LocalLockMap.Delete(key)
            case None =>
                ()
        }
    }

    func getEntry(key: String): Option<natEntry> {
        mu.lock()
        try {
            let now = nowMs()
            match (mapping.Load(key)) {
                case Some(entry) =>
                    entry.lastActiveMs = now
                    return Some(entry)
                case None =>
                    return None
            }
        } finally {
            mu.unlock()
        }
    }
}

// New：构造 NAT 表。
public func New(): Table {
    return Table()
}
