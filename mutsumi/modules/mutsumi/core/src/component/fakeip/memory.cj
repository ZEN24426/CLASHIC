// memoryStore：fakeip 内存存储（对照 mihomo component/fakeip/memory.go）
package mutsumi_core.component.fakeip

import mutsumi_base.common.lru
import mutsumi_base.common.netip
import std.collection.ArrayList
import std.sync.Mutex

// MemoryStore 双向 LRU 存储（覆盖与淘汰均保持 host<->ip 双向一致，无嵌套锁回调）
public class MemoryStore <: Store {
    let size: Int64
    private let cacheIP: lru.LruCache<String, netip.Addr>
    private let cacheHost: lru.LruCache<netip.Addr, String>
    private let evictMu: Mutex = Mutex()
    private let pendingIPEvicts: ArrayList<(String, netip.Addr)> = ArrayList<(String, netip.Addr)>()
    private let pendingHostEvicts: ArrayList<(netip.Addr, String)> = ArrayList<(netip.Addr, String)>()

    init(size: Int64) {
        this.size = size
        let selfEvictMu = this.evictMu
        let selfIPEvicts = this.pendingIPEvicts
        let selfHostEvicts = this.pendingHostEvicts
        cacheIP = lru.LruCache<String, netip.Addr>([
            lru.WithSize<String, netip.Addr>(size),
            lru.WithEvict<String, netip.Addr>({ h: String, ip: netip.Addr =>
                selfEvictMu.lock()
                selfIPEvicts.add((h, ip))
                selfEvictMu.unlock()
            }),
        ])
        cacheHost = lru.LruCache<netip.Addr, String>([
            lru.WithSize<netip.Addr, String>(size),
            lru.WithEvict<netip.Addr, String>({ ip: netip.Addr, h: String =>
                selfEvictMu.lock()
                selfHostEvicts.add((ip, h))
                selfEvictMu.unlock()
            }),
        ])
    }

    private func drainEvicts(): Unit {
        while (true) {
            evictMu.lock()
            if (pendingIPEvicts.size == 0 && pendingHostEvicts.size == 0) {
                evictMu.unlock()
                return
            }
            let ipBatch = ArrayList<(String, netip.Addr)>()
            for (pair in pendingIPEvicts) {
                ipBatch.add(pair)
            }
            pendingIPEvicts.clear()
            let hostBatch = ArrayList<(netip.Addr, String)>()
            for (pair in pendingHostEvicts) {
                hostBatch.add(pair)
            }
            pendingHostEvicts.clear()
            evictMu.unlock()

            for ((h, ip) in ipBatch) {
                if (cacheHost.Get(ip) == Some(h)) {
                    cacheHost.Delete(ip)
                }
            }
            for ((ip, h) in hostBatch) {
                if (cacheIP.Get(h) == Some(ip)) {
                    cacheIP.Delete(h)
                }
            }
        }
    }

    public func GetByHost(host: String): Option<netip.Addr> {
        match (cacheIP.Get(host)) {
            case Some(ip) =>
                // 确保 ip --> host 在链表头部
                cacheHost.Get(ip)
                return Some(ip)
            case None =>
                return None
        }
    }

    public func PutByHost(host: String, ip: netip.Addr): Unit {
        if (let Some(oldIP) <- cacheIP.Get(host)) {
            if (oldIP != ip && cacheHost.Get(oldIP) == Some(host)) {
                cacheHost.Delete(oldIP)
            }
        }
        if (let Some(oldHost) <- cacheHost.Get(ip)) {
            if (oldHost != host && cacheIP.Get(oldHost) == Some(ip)) {
                cacheIP.Delete(oldHost)
            }
        }
        cacheIP.Set(host, ip)
        drainEvicts()
    }

    public func GetByIP(ip: netip.Addr): Option<String> {
        match (cacheHost.Get(ip)) {
            case Some(host) =>
                // 确保 host --> ip 在链表头部
                cacheIP.Get(host)
                return Some(host)
            case None =>
                return None
        }
    }

    public func PutByIP(ip: netip.Addr, host: String): Unit {
        if (let Some(oldHost) <- cacheHost.Get(ip)) {
            if (oldHost != host && cacheIP.Get(oldHost) == Some(ip)) {
                cacheIP.Delete(oldHost)
            }
        }
        if (let Some(oldIP) <- cacheIP.Get(host)) {
            if (oldIP != ip && cacheHost.Get(oldIP) == Some(host)) {
                cacheHost.Delete(oldIP)
            }
        }
        cacheHost.Set(ip, host)
        drainEvicts()
    }

    public func DelByIP(ip: netip.Addr): Unit {
        match (cacheHost.Get(ip)) {
            case Some(host) =>
                if (cacheIP.Get(host) == Some(ip)) {
                    cacheIP.Delete(host)
                }
            case None =>
                ()
        }
        cacheHost.Delete(ip)
        drainEvicts()
    }

    public func Exist(ip: netip.Addr): Bool {
        return cacheHost.Exist(ip)
    }

    // CloneTo 仅支持 MemoryStore -> MemoryStore
    public func CloneTo(store: Store): Unit {
        if (let Some(ms) <- (store as MemoryStore)) {
            cacheIP.CloneTo(ms.cacheIP)
            cacheHost.CloneTo(ms.cacheHost)
            ms.evictMu.lock()
            ms.pendingIPEvicts.clear()
            ms.pendingHostEvicts.clear()
            ms.evictMu.unlock()
        }
    }

    public func SnapshotHosts(): ArrayList<(String, netip.Addr)> {
        drainEvicts()
        let out = ArrayList<(String, netip.Addr)>()
        for ((h, ip) in cacheIP.Entries()) {
            if (cacheHost.Get(ip) == Some(h)) {
                out.add((h, ip))
            }
        }
        return out
    }

    public func FlushFakeIP(): Option<Exception> {
        cacheIP.Clear()
        cacheHost.Clear()
        evictMu.lock()
        pendingIPEvicts.clear()
        pendingHostEvicts.clear()
        evictMu.unlock()
        return None
    }
}

func newMemoryStore(size: Int64): MemoryStore {
    return MemoryStore(size)
}
