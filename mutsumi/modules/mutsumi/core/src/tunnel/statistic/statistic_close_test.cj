package mutsumi_core.tunnel.statistic

import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.utils
import mutsumi_contract.constant

// 最小 Tracker stub：实现 ClosableTracker，Close 时自摘表；可选抛异常验证隔离。
class StubTracker <: ClosableTracker {
    let id: String
    let info: TrackerInfo
    let mgr: Manager
    let failClose: Bool
    var closed: Bool = false

    init(mgr: Manager, id: String, chainNames: Array<String>, failClose!: Bool = false) {
        this.mgr = mgr
        this.id = id
        this.failClose = failClose
        let chain = constant.Chain()
        var i = 0
        while (i < chainNames.size) {
            chain.Append(chainNames[i])
            i += 1
        }
        this.info = TrackerInfo(utils.NewUUIDV4(), constant.Metadata(), 0, 0, DateTime.now(),
            chain, constant.Chain())
    }

    public func ID(): String {
        return id
    }

    public func Info(): TrackerInfo {
        return info
    }

    public func Close(): Unit {
        closed = true
        mgr.Leave(this)
        if (failClose) {
            throw Exception("stub close failure")
        }
    }
}

@Test
class StatisticCloseTests {
    @TestCase
    func closeIfClosesOnlyMatchingTrackers() {
        let mgr = Manager()
        let a = StubTracker(mgr, "a", ["nodeA"])
        let b = StubTracker(mgr, "b", ["DIRECT"])
        let c = StubTracker(mgr, "c", ["nodeB"])
        mgr.Join(a)
        mgr.Join(b)
        mgr.Join(c)
        let n = mgr.CloseIf({ t: Tracker =>
            let items = t.Info().Chain.Items()
            var i = 0
            while (i < items.size) {
                if (items[i] == "nodeA") {
                    return true
                }
                i += 1
            }
            return false
        })
        @Expect(n, 1)
        @Expect(a.closed, true)
        @Expect(b.closed, false)
        @Expect(c.closed, false)
        @Expect(mgr.Get("a").isNone(), true)
        @Expect(mgr.Get("b").isSome(), true)
        @Expect(mgr.Get("c").isSome(), true)
    }

    @TestCase
    func closeAllCountsAndClears() {
        let mgr = Manager()
        let a = StubTracker(mgr, "a", ["nodeA"])
        let b = StubTracker(mgr, "b", ["DIRECT"])
        mgr.Join(a)
        mgr.Join(b)
        let n = mgr.CloseAll()
        @Expect(n, 2)
        @Expect(a.closed, true)
        @Expect(b.closed, true)
        @Expect(mgr.Get("a").isNone(), true)
        @Expect(mgr.Get("b").isNone(), true)
    }

    @TestCase
    func closeIfContinuesWhenOneCloseThrows() {
        let mgr = Manager()
        let bad = StubTracker(mgr, "bad", ["nodeA"], failClose: true)
        let good = StubTracker(mgr, "good", ["nodeA"])
        mgr.Join(bad)
        mgr.Join(good)
        let n = mgr.CloseIf({ _: Tracker => true })
        @Expect(n, 1)
        @Expect(bad.closed, true)
        @Expect(good.closed, true)
    }
}
