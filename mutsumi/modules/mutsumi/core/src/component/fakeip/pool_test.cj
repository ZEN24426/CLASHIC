package mutsumi_core.component.fakeip

import mutsumi_base.common.netip
import std.sync.AtomicBool
import std.unittest.*
import std.unittest.testmacro.*

@Test
class FakeIPPoolConsistencyTests {
    @TestCase
    func cloneFromSameRangePreservesAndCrossRangeIsolates() {
        let p4a = netip.MustParsePrefix("198.18.0.0/24")
        let p4b = netip.MustParsePrefix("198.19.0.0/24")
        let (srcOpt, e1) = NewPool(Options(p4a, 16, false))
        let (sameOpt, e2) = NewPool(Options(p4a, 16, false))
        let (diffOpt, e3) = NewPool(Options(p4b, 16, false))
        @Expect(e1.isNone() && e2.isNone() && e3.isNone(), true)

        let src = srcOpt.getOrThrow()
        let same = sameOpt.getOrThrow()
        let diff = diffOpt.getOrThrow()

        let ip = src.Lookup("alpha.example.com")
        @Expect(src.LookBack(ip), Some("alpha.example.com"))

        same.CloneFrom(src)
        @Expect(same.LookBack(ip), Some("alpha.example.com"))
        @Expect(same.Lookup("alpha.example.com"), ip)

        diff.CloneFrom(src)
        @Expect(diff.Exist(ip), false)
        @Expect(diff.LookBack(ip).isNone(), true)
        let diffIP = diff.Lookup("alpha.example.com")
        @Expect(p4b.Contains(diffIP), true)
    }

    @TestCase
    func smallPoolOverwriteMaintainsBidirectionalConsistency() {
        let p = netip.MustParsePrefix("198.18.0.0/24")
        let (poolOpt, err) = NewPool(Options(p, 5, false))
        @Expect(err.isNone(), true)
        let pool = poolOpt.getOrThrow()

        for (i in 0..30) {
            let host = "h${i}.example.com"
            let ip = pool.Lookup(host)
            @Expect(pool.LookBack(ip), Some(host))
        }

        // 检查最近 5 个域名均双向一致
        for (i in 25..30) {
            let host = "h${i}.example.com"
            let ip = pool.Lookup(host)
            @Expect(pool.LookBack(ip), Some(host))
        }
    }

    @TestCase
    func concurrentLookupAndFlushIsSafe() {
        let p = netip.MustParsePrefix("198.18.0.0/24")
        let (poolOpt, err) = NewPool(Options(p, 64, false))
        @Expect(err.isNone(), true)
        let pool = poolOpt.getOrThrow()
        let hosts = Array<String>(40, { i => "c${i}.example.com" })

        let stop = AtomicBool(false)
        let th = spawn {
            var k = 0
            while (!stop.load()) {
                let host = hosts[k % 40]
                let ip = pool.Lookup(host)
                let _ = pool.LookBack(ip)
                k += 1
                sleep(Duration.millisecond * 1)
            }
        }
        for (_ in 0..20) {
            let _ = pool.FlushFakeIP()
            sleep(Duration.millisecond * 2)
        }
        stop.store(true)
        th.get()

        let fresh = pool.Lookup("after-flush.example.com")
        @Expect(pool.LookBack(fresh), Some("after-flush.example.com"))
    }
}
