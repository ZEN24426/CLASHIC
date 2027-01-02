package mutsumi_outbound.adapter.outboundgroup_health_test

// 被动熔断 + EWMA 打分的专项单测。
// 时刻全部喂人造毫秒值，因此"毫秒级熔断""半开单次探测""退避封顶"都是
// 确定性判据，不依赖真机计时（噪声会淹没结论）。

import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.utils
import mutsumi_outbound.adapter.outboundgroup.{PassiveHealthTracker, BreakerFailThreshold,
    BreakerBaseOpenMs, BreakerMaxOpenMs}

@Test
class PassiveHealthTrackerTests {
    @TestCase
    func threeConsecutiveFailuresOpenBreakerWithinTheSameMillisecond() {
        let h = PassiveHealthTracker()
        let t: Int64 = 1000

        h.recordFailure("a", t)
        h.recordFailure("a", t)
        @Expect(h.isOpen("a", t), false)
        @Expect(h.available("a", t), true)

        // 第三发失败：同一毫秒内立刻开闸，下一次选路即可绕开
        h.recordFailure("a", t)
        @Expect(h.isOpen("a", t), true)
        @Expect(h.available("a", t), false)
        @Expect(h.failureCount("a"), BreakerFailThreshold)

        // 未记录的节点不受影响
        @Expect(h.available("b", t), true)
        let keep = h.filterAvailable(["a", "b"], t)
        @Expect(keep.size, 1)
        @Expect(keep[0], "b")
    }

    @TestCase
    func halfOpenGrantsExactlyOneProbeAndClosesOnSuccess() {
        let h = PassiveHealthTracker()
        h.recordFailure("a", 0)
        h.recordFailure("a", 0)
        h.recordFailure("a", 0)
        @Expect(h.openUntil("a"), BreakerBaseOpenMs)

        @Expect(h.available("a", BreakerBaseOpenMs - 1), false)
        @Expect(h.available("a", BreakerBaseOpenMs), true) // 半开放行一次探测
        @Expect(h.available("a", BreakerBaseOpenMs + 1), false) // 同一窗口只放行一次

        h.recordSuccess("a", 120)
        @Expect(h.isOpen("a", BreakerBaseOpenMs + 1), false)
        @Expect(h.available("a", BreakerBaseOpenMs + 1), true)
        @Expect(h.failureCount("a"), 0)
        @Expect(h.openUntil("a"), 0)
    }

    @TestCase
    func halfOpenFailureDoublesBackoffUpToCap() {
        let h = PassiveHealthTracker()
        h.recordFailure("a", 0)
        h.recordFailure("a", 0)
        h.recordFailure("a", 0)
        @Expect(h.openUntil("a"), BreakerBaseOpenMs)

        // 半开探测失败 → 退避翻倍
        @Expect(h.available("a", BreakerBaseOpenMs), true)
        h.recordFailure("a", BreakerBaseOpenMs)
        @Expect(h.openUntil("a"), BreakerBaseOpenMs + BreakerBaseOpenMs * 2)

        // 再翻倍
        let t2 = BreakerBaseOpenMs + BreakerBaseOpenMs * 2
        @Expect(h.available("a", t2), true)
        h.recordFailure("a", t2)
        @Expect(h.openUntil("a"), t2 + BreakerMaxOpenMs)

        // 封顶：再失败不再增长
        let t3 = t2 + BreakerMaxOpenMs
        @Expect(h.available("a", t3), true)
        h.recordFailure("a", t3)
        @Expect(h.openUntil("a"), t3 + BreakerMaxOpenMs)
    }

    @TestCase
    func lostProbeIsRegrantedAfterOneBaseWindow() {
        let h = PassiveHealthTracker()
        h.recordFailure("a", 0)
        h.recordFailure("a", 0)
        h.recordFailure("a", 0)

        @Expect(h.available("a", BreakerBaseOpenMs), true)
        // 调用方丢了探测结果：窗口内不再放行，避免半开被并发打满
        @Expect(h.available("a", BreakerBaseOpenMs + 100), false)
        // 超过一个基准窗口后重新授予，节点不会被永久锁死
        @Expect(h.available("a", BreakerBaseOpenMs + BreakerBaseOpenMs), true)
    }

    @TestCase
    func ewmaScorePrefersStableNodeOverJitteryOne() {
        let h = PassiveHealthTracker()
        var i: Int64 = 0
        while (i < 10) {
            h.recordSuccess("stable", 100)
            if (i % 2 == 0) {
                h.recordSuccess("jittery", 60)
            } else {
                h.recordSuccess("jittery", 140)
            }
            i += 1
        }

        let s = h.score("stable")
        let j = h.score("jittery")
        @Expect(s.isSome(), true)
        @Expect(j.isSome(), true)
        // 两个节点均值同为 100ms，但抖动把 jittery 的综合分抬到 100 以上
        @Expect(s.getOrThrow() > 99.9999, true)
        @Expect(s.getOrThrow() < 100.0001, true)
        @Expect(j.getOrThrow() > s.getOrThrow(), true)
    }

    @TestCase
    func nodeWithoutSamplesHasNoScoreAndStaysSelectable() {
        let h = PassiveHealthTracker()
        @Expect(h.score("unknown").isNone(), true)
        @Expect(h.available("unknown", 0), true)
        let keep = h.filterAvailable(["x", "y", "z"], 0)
        @Expect(keep.size, 3)
        @Expect(h.size(), 0)
    }

    @TestCase
    func allNodesOpenDegradesToEarliestExpiringInsteadOfEmptyArray() {
        let h = PassiveHealthTracker()
        h.recordFailure("a", 0)
        h.recordFailure("a", 0)
        h.recordFailure("a", 0)
        h.recordFailure("b", 1000)
        h.recordFailure("b", 1000)
        h.recordFailure("b", 1000)

        let keep = h.filterAvailable(["a", "b"], 2000)
        // 绝不返回空数组（否则上层越界/NPE）；退化到开闸最早到期者
        @Expect(keep.size, 1)
        @Expect(keep[0], "a")
    }

    @TestCase
    func filterAvailablePreservesInputOrder() {
        let h = PassiveHealthTracker()
        h.recordFailure("b", 0)
        h.recordFailure("b", 0)
        h.recordFailure("b", 0)

        let keep = h.filterAvailable(["a", "b", "c"], 0)
        @Expect(keep.size, 2)
        @Expect(keep[0], "a")
        @Expect(keep[1], "c")
    }

    @TestCase
    func clearDropsEveryNodeState() {
        let h = PassiveHealthTracker()
        h.recordFailure("a", 0)
        h.recordFailure("a", 0)
        h.recordFailure("a", 0)
        h.recordSuccess("b", 50)
        @Expect(h.size(), 2)

        h.clear()
        @Expect(h.size(), 0)
        @Expect(h.isOpen("a", 0), false)
        @Expect(h.score("b").isNone(), true)
    }

    @TestCase
    func concurrentRecordsKeepDeterministicFinalState() {
        let h = PassiveHealthTracker()
        let workers: Int64 = 8
        let rounds: Int64 = 50
        let wg = utils.WaitGroup()
        var i: Int64 = 0
        while (i < workers) {
            wg.Add(1)
            let name = "n${i}"
            spawn {
                var r: Int64 = 0
                while (r < rounds) {
                    h.recordSuccess(name, 100)
                    r += 1
                }
                wg.Done()
            }
            i += 1
        }
        wg.Wait()

        @Expect(h.size(), workers)
        var k: Int64 = 0
        while (k < workers) {
            let s = h.score("n${k}")
            @Expect(s.isSome(), true)
            @Expect(s.getOrThrow() > 99.9999, true)
            @Expect(s.getOrThrow() < 100.0001, true)
            k += 1
        }
    }
}
