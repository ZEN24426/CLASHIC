package mutsumi_base.common.pool

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*

@Test
class TieredSlabPoolTests {
    @TestCase
    func acquireRoundsUpToTierAndReusesReturnedBlock() {
        let pool = TieredSlabPool([SlabTier(512, 4), SlabTier(4096, 4)])
        let a = pool.Acquire(100)
        @Expect(a.size, 512)
        let b = pool.Acquire(100)
        @Expect(b.size, 512)
        // 两块都还在租约中，池里没有空闲块可复用
        @Expect(pool.Stats().hits, 0)
        @Expect(pool.Stats().misses, 2)
        @Expect(pool.Release(a), true)
        let c = pool.Acquire(100)
        @Expect(c.size, 512)
        @Expect(pool.Stats().hits, 1)
        @Expect(pool.Release(b), true)
        @Expect(pool.Release(c), true)
    }

    @TestCase
    func releaseRejectsForeignSliceAndOversizeBuffer() {
        let pool = TieredSlabPool([SlabTier(512, 4), SlabTier(4096, 4)])
        // 异尺寸切片：长度不是任何档位，拒收，绝不污染池
        @Expect(pool.Release(Array<Byte>(100, repeat: 0)), false)
        // 超大请求的裸分配同样拒收
        let big = pool.Acquire(65535)
        @Expect(big.size, 65535)
        @Expect(pool.Release(big), false)
        @Expect(pool.Stats().rejected, 2)
        @Expect(pool.Stats().cachedBlocks, 0)
    }

    @TestCase
    func bucketStaysBoundedAtMaxCached() {
        let pool = TieredSlabPool([SlabTier(512, 2)])
        let b0 = pool.Acquire(512)
        let b1 = pool.Acquire(512)
        let b2 = pool.Acquire(512)
        let b3 = pool.Acquire(512)
        @Expect(pool.Release(b0), true)
        @Expect(pool.Release(b1), true)
        @Expect(pool.Release(b2), false)
        @Expect(pool.Release(b3), false)
        @Expect(pool.Stats().cachedBlocks, 2)
    }

    @TestCase
    func trimZeroReleasesEverythingAndTrimKeepsWarm() {
        let pool = TieredSlabPool([SlabTier(512, 4), SlabTier(4096, 4)])
        let keep = ArrayList<Array<Byte>>()
        for (_ in 0..3) {
            keep.add(pool.Acquire(512))
        }
        for (_ in 0..2) {
            keep.add(pool.Acquire(4096))
        }
        for (b in keep) {
            @Expect(pool.Release(b), true)
        }
        @Expect(pool.CachedBytes(), 3 * 512 + 2 * 4096)

        // 保留每档 1 块热水位
        let freedWarm = pool.Trim(1)
        @Expect(freedWarm, 2 * 512 + 1 * 4096)
        @Expect(pool.CachedBytes(), 512 + 4096)

        // aggressive：清空到 0，且幂等
        let freedAll = pool.Trim(0)
        @Expect(freedAll, 512 + 4096)
        @Expect(pool.CachedBytes(), 0)
        @Expect(pool.Trim(0), 0)
        @Expect(pool.Stats().trimmed, freedWarm + freedAll)
    }

    @TestCase
    func exceptionPathStillReturnsLease() {
        let pool = TieredSlabPool([SlabTier(4096, 4)])
        let before = pool.Stats().cachedBlocks
        try {
            let buf = pool.Acquire(4096)
            try {
                throw Exception("boom")
            } finally {
                @Expect(pool.Release(buf), true)
            }
        } catch (e: Exception) {
            @Expect(e.message, "boom")
        }
        @Expect(pool.Stats().cachedBlocks, before + 1)
        @Expect(pool.Stats().misses, 1)
    }

    @TestCase
    func defaultPoolCoversHotSizes() {
        let b = DefaultSlabPool.Acquire(65535)
        @Expect(b.size, 65535)
        @Expect(DefaultSlabPool.Release(b), true)
        let s = AcquireSlab(100)
        @Expect(s.size, 512)
        @Expect(ReleaseSlab(s), true)
        @Expect(DefaultSlabPool.Trim(0) >= 0, true)
    }
}
