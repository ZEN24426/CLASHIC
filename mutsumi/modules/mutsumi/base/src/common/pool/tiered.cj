package mutsumi_base.common.pool

import std.collection.ArrayList
import std.sync.Mutex

// 分级 SlabPool（托管 Array<Byte>）：DNS/HTTP/WS/TLS/TUN 全链路共用的按档复用读写缓冲。
//
// 契约：
//   - Acquire(size) 返回长度 >= size 的档位缓冲，**调用方必须以 size 为可用长度**，
//     不得拿 buf.size 当长度（否则会读到上一位使用者残留的尾部字节）；
//   - Release 只收"档位精确长度"的缓冲：异尺寸切片、裸分配、超大请求一律拒收并返回 false，
//     既不污染池，也不存在双重归还；
//   - 每档 maxCached 有界，池体不会无限膨胀；
//   - 零后台清理协程：收缩只由 Trim 显式触发（移动端退后台钩子调用）；
//   - 复用缓冲不清零：所有接入点都是"先写满/读满，再只消费有效长度"，不依赖零值。

// SlabTier：分档描述（值类型，构造即定档，无堆分配）。
public struct SlabTier {
    public let size: Int64
    public let maxCached: Int64

    public init(size: Int64, maxCached: Int64) {
        this.size = size
        this.maxCached = maxCached
    }
}

// SlabStats：轻量统计快照（值类型，调用方拿到的是拷贝，互不干扰）。
public struct SlabStats {
    public let cachedBytes: Int64
    public let cachedBlocks: Int64
    public let hits: Int64
    public let misses: Int64
    public let rejected: Int64
    public let trimmed: Int64

    public init(cachedBytes: Int64, cachedBlocks: Int64, hits: Int64, misses: Int64,
        rejected: Int64, trimmed: Int64) {
        this.cachedBytes = cachedBytes
        this.cachedBlocks = cachedBlocks
        this.hits = hits
        this.misses = misses
        this.rejected = rejected
        this.trimmed = trimmed
    }
}

class SlabBucket {
    let tier: SlabTier
    private let mu: Mutex = Mutex()
    private let free: ArrayList<Array<Byte>> = ArrayList<Array<Byte>>()
    private var hits: Int64 = 0
    private var misses: Int64 = 0

    init(tier: SlabTier) {
        this.tier = tier
    }

    func acquire(): Array<Byte> {
        mu.lock()
        try {
            if (free.size > 0) {
                hits += 1
                return free.remove(at: free.size - 1)
            }
            misses += 1
            return Array<Byte>(tier.size, repeat: 0)
        } finally {
            mu.unlock()
        }
    }

    func release(buf: Array<Byte>): Bool {
        mu.lock()
        try {
            if (free.size >= tier.maxCached) {
                return false
            }
            free.add(buf)
            return true
        } finally {
            mu.unlock()
        }
    }

    func trim(retain: Int64): Int64 {
        mu.lock()
        try {
            let keep = if (retain < 0) {
                0
            } else if (retain > free.size) {
                free.size
            } else {
                retain
            }
            var freed: Int64 = 0
            while (free.size > keep) {
                free.remove(at: 0)
                freed += tier.size
            }
            return freed
        } finally {
            mu.unlock()
        }
    }

    func cachedBlocks(): Int64 {
        mu.lock()
        let n = free.size
        mu.unlock()
        return n
    }

    func hitCount(): Int64 {
        mu.lock()
        let n = hits
        mu.unlock()
        return n
    }

    func missCount(): Int64 {
        mu.lock()
        let n = misses
        mu.unlock()
        return n
    }
}

public class TieredSlabPool {
    private let buckets: Array<SlabBucket>
    private let statMu: Mutex = Mutex()
    private var oversizeMisses: Int64 = 0
    private var rejected: Int64 = 0
    private var trimmed: Int64 = 0

    public init(tiers: Array<SlabTier>) {
        if (tiers.size == 0) {
            throw IllegalArgumentException("tiered slab pool: empty tier table")
        }
        let t = ArrayList<SlabBucket>()
        var prev: Int64 = 0
        for (tier in tiers) {
            if (tier.size <= 0 || tier.maxCached <= 0 || tier.size <= prev) {
                throw IllegalArgumentException("tiered slab pool: bad tier ${tier.size}/${tier.maxCached}")
            }
            prev = tier.size
            t.add(SlabBucket(tier))
        }
        this.buckets = t.toArray()
    }

    // 最小满足档：档位表按 size 升序，第一条 >= size 的即命中。
    private func bucketFor(size: Int64): Option<SlabBucket> {
        for (b in buckets) {
            if (b.tier.size >= size) {
                return Some(b)
            }
        }
        return None
    }

    // 精确档：只有长度恰为档位大小的缓冲才允许回池。
    private func exactBucket(n: Int64): Option<SlabBucket> {
        for (b in buckets) {
            if (b.tier.size == n) {
                return Some(b)
            }
        }
        return None
    }

    public func Acquire(size: Int64): Array<Byte> {
        if (size < 0) {
            throw IllegalArgumentException("tiered slab pool: negative size ${size}")
        }
        if (size == 0) {
            return Array<Byte>(0, repeat: 0)
        }
        match (bucketFor(size)) {
            case Some(b) => return b.acquire()
            case None =>
                statMu.lock()
                oversizeMisses += 1
                statMu.unlock()
                return Array<Byte>(size, repeat: 0)
        }
    }

    public func Release(buf: Array<Byte>): Bool {
        match (exactBucket(buf.size)) {
            case Some(b) => return b.release(buf)
            case None =>
                statMu.lock()
                rejected += 1
                statMu.unlock()
                return false
        }
    }

    // Trim：每档只保留 retainPerBucket 块，返回本次释放的字节数。幂等。
    public func Trim(retainPerBucket: Int64): Int64 {
        var freed: Int64 = 0
        for (b in buckets) {
            freed += b.trim(retainPerBucket)
        }
        statMu.lock()
        trimmed += freed
        statMu.unlock()
        return freed
    }

    public func Stats(): SlabStats {
        var bytes: Int64 = 0
        var blocks: Int64 = 0
        var hits: Int64 = 0
        var misses: Int64 = 0
        for (b in buckets) {
            let n = b.cachedBlocks()
            blocks += n
            bytes += n * b.tier.size
            hits += b.hitCount()
            misses += b.missCount()
        }
        statMu.lock()
        let over = oversizeMisses
        let rej = rejected
        let trm = trimmed
        statMu.unlock()
        return SlabStats(bytes, blocks, hits, misses + over, rej, trm)
    }

    public func CachedBytes(): Int64 {
        return Stats().cachedBytes
    }
}

// 默认档位：512B / 2KiB / 4KiB / 16KiB / 32KiB 覆盖协议头与中转缓冲；
// 65535 是 DNS/TUN 读循环的精确最大数据报长度（按精确档回收，故单列一档）。
public let DefaultSlabTiers: Array<SlabTier> = [
    SlabTier(512, 64),
    SlabTier(2048, 48),
    SlabTier(4096, 32),
    SlabTier(16384, 16),
    SlabTier(32768, 8),
    SlabTier(65535, 8)
]

public let DefaultSlabPool: TieredSlabPool = TieredSlabPool(DefaultSlabTiers)

public func AcquireSlab(size: Int64): Array<Byte> {
    return DefaultSlabPool.Acquire(size)
}

public func ReleaseSlab(buf: Array<Byte>): Bool {
    return DefaultSlabPool.Release(buf)
}
