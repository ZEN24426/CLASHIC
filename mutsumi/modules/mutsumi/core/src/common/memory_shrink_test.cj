package mutsumi_core.common

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.pool

@Test
class ShrinkMemoryTests {
    // 非激进：SlabPool 保留极小热水位、钩子收到 aggressive=false、计数照实返回。
    @TestCase
    func shrinkKeepsWarmSlabAndRunsHooks() {
        let seen = ArrayList<Bool>()
        RegisterShrinkHook("c57-warm", { aggressive: Bool =>
            seen.add(aggressive)
            return 7
        })
        let held = ArrayList<Array<Byte>>()
        var i: Int64 = 0
        while (i < 8) {
            held.add(pool.AcquireSlab(512))
            i += 1
        }
        for (b in held) {
            pool.ReleaseSlab(b)
        }
        let before = pool.DefaultSlabPool.CachedBytes()
        @Assert(before >= 8 * 512)

        let rep = ShrinkMemory(false)
        @Assert(rep.hookItemsDropped == 7)
        @Assert(seen.size == 1 && !seen[0])
        let warm = pool.DefaultSlabPool.CachedBytes()
        @Assert(warm > 0 && warm < before)
        @Assert(rep.slabBytesFreed == before - warm)
        @Assert(rep.tlsSessionsPurged >= 0)
        @Assert(rep.gcCountAfter >= rep.gcCountBefore)

        @Assert(UnregisterShrinkHook("c57-warm"))
        pool.DefaultSlabPool.Trim(0)
    }

    // 激进：SlabPool 清空至 0、钩子收到 aggressive=true。
    @TestCase
    func shrinkAggressiveClearsSlabAndPassesFlag() {
        let seen = ArrayList<Bool>()
        RegisterShrinkHook("c57-aggr", { aggressive: Bool =>
            seen.add(aggressive)
            return 3
        })
        let held = ArrayList<Array<Byte>>()
        var i: Int64 = 0
        while (i < 8) {
            held.add(pool.AcquireSlab(2048))
            i += 1
        }
        for (b in held) {
            pool.ReleaseSlab(b)
        }
        @Assert(pool.DefaultSlabPool.CachedBytes() >= 8 * 2048)

        let rep = ShrinkMemory(true)
        @Assert(rep.hookItemsDropped == 3)
        @Assert(seen.size == 1 && seen[0])
        @Assert(pool.DefaultSlabPool.CachedBytes() == 0)
        @Assert(rep.slabBytesFreed >= 8 * 2048)
        @Assert(rep.usedHeapAfter >= 0)

        @Assert(UnregisterShrinkHook("c57-aggr"))
    }

    // 幂等 + 钩子按名覆盖 + 注销后不再计入。
    @TestCase
    func shrinkIsIdempotentAndHookRegistryIsNameKeyed() {
        let base = ShrinkHookCount()
        let pre = ShrinkMemory(false).hookItemsDropped
        RegisterShrinkHook("c57-dup", { _: Bool => 1 })
        RegisterShrinkHook("c57-dup", { _: Bool => 2 })
        @Assert(ShrinkHookCount() == base + 1)

        let r1 = ShrinkMemory(false)
        let r2 = ShrinkMemory(false)
        @Assert(r1.hookItemsDropped - pre == 2)
        @Assert(r2.hookItemsDropped - pre == 2)

        @Assert(UnregisterShrinkHook("c57-dup"))
        @Assert(!UnregisterShrinkHook("c57-dup"))
        @Assert(ShrinkHookCount() == base)
        @Assert(ShrinkMemory(true).hookItemsDropped - pre == 0)
    }
}
