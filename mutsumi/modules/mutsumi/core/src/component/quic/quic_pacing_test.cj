package mutsumi_core.component.quic

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*

// Pacing / Delayed ACK / DPLPMTUD 三件都是纯逻辑判据，喂人造读数即可穷举，不吃真机计时。
@Test
class QuicPacingTests {
    // DPLPMTUD：逐级爬到 maxMtu 后收手，且探测在途期间不再发新探测。
    @TestCase
    func mtuProbeClimbsToMaxAndStops() {
        let p = PathMtuProber()
        @Assert(p.CurrentMtu() == MtuBaseBytes)
        let sizes = ArrayList<Int64>()
        var now: Int64 = 0
        var guard: Int64 = 0
        while (guard < 16) {
            let s = p.NextProbeSize(now)
            if (s <= 0) {
                break
            }
            sizes.add(s)
            p.OnProbeSent(s, now)
            @Assert(p.IsProbing())
            // 探测在途时不得再发新探测。
            @Assert(p.NextProbeSize(now) == 0)
            p.OnProbeAcked(s)
            @Assert(!p.IsProbing())
            now += 1000
            guard += 1
        }
        @Assert(sizes.size == 8)
        @Assert(sizes[0] == 1232)
        @Assert(sizes[7] == MtuMaxBytes)
        @Assert(p.CurrentMtu() == MtuMaxBytes)
        @Assert(p.NextProbeSize(now) == 0)
    }

    // 黑洞尺寸按指数退避重试，连续 MtuProbeMaxFailures 次丢失后彻底停手；current 只升不降。
    @TestCase
    func mtuProbeRetriesBlackholeSizeThenExhausts() {
        let p = PathMtuProber()
        let s0 = p.NextProbeSize(0)
        @Assert(s0 == 1232)
        p.OnProbeSent(s0, 0)
        p.OnProbeLost(s0)
        @Assert(p.failedSize == 1232)
        @Assert(p.failCount == 1)
        @Assert(!p.IsExhausted())
        @Assert(p.probeIntervalMs == 1000)

        let s1 = p.NextProbeSize(1000)
        @Assert(s1 == 1232)
        p.OnProbeSent(s1, 1000)
        p.OnProbeLost(s1)
        @Assert(p.failCount == 2)
        @Assert(p.probeIntervalMs == 2000)
        @Assert(!p.IsExhausted())

        let s2 = p.NextProbeSize(3000)
        @Assert(s2 == 1232)
        p.OnProbeSent(s2, 3000)
        p.OnProbeLost(s2)
        @Assert(p.failCount == MtuProbeMaxFailures)
        @Assert(p.IsExhausted())
        @Assert(p.NextProbeSize(100000) == 0)
        @Assert(p.CurrentMtu() == MtuBaseBytes)
    }

    // 已知黑洞是上界：后续候选钉在黑洞尺寸上，绝不越过它去试更大的包。
    @TestCase
    func mtuProbeNeverExceedsKnownBlackhole() {
        let p = PathMtuProber()
        var now: Int64 = 0
        var k: Int64 = 0
        while (k < 2) {
            let s = p.NextProbeSize(now)
            p.OnProbeSent(s, now)
            p.OnProbeAcked(s)
            now += 1000
            k += 1
        }
        @Assert(p.CurrentMtu() == 1264)
        let bad = p.NextProbeSize(now)
        @Assert(bad == 1296)
        p.OnProbeSent(bad, now)
        p.OnProbeLost(bad)
        now += 2000
        @Assert(p.NextProbeSize(now) == 1296)
        @Assert(p.CurrentMtu() == 1264)
    }

    // 退避间隔内不许重发探测。
    @TestCase
    func mtuProbeGatesOnInterval() {
        let p = PathMtuProber()
        let s = p.NextProbeSize(0)
        p.OnProbeSent(s, 1000)
        p.OnProbeLost(s)
        @Assert(p.probeIntervalMs == 1000)
        @Assert(p.NextProbeSize(1500) == 0)
        @Assert(p.NextProbeSize(2000) == 1232)
    }

    @TestCase
    func mtuProbeBoundsAndMismatch() {
        let p = PathMtuProber()
        p.enabled = false
        @Assert(p.NextProbeSize(0) == 0)
        let q = PathMtuProber(1200, 1200)
        @Assert(q.NextProbeSize(0) == 0)
        @Assert(q.CurrentMtu() == 1200)

        let r = PathMtuProber()
        let s = r.NextProbeSize(0)
        r.OnProbeSent(s, 0)
        // 尺寸对不上的确认/丢失一律忽略，不能把探测状态机搅乱。
        r.OnProbeAcked(s + 32)
        @Assert(r.IsProbing())
        @Assert(r.CurrentMtu() == 1200)
        r.OnProbeAcked(s)
        @Assert(r.CurrentMtu() == 1232)
    }

    // 探测未确认前，帧预算必须仍是 1150 的保守切帧——DPLPMTUD 只能靠已确认的探测抬预算。
    @TestCase
    func clientFrameBudgetStaysConservativeUntilProbed() {
        let c = QuicClient(QuicClientOptions())
        @Assert(c.CurrentMtu() == MtuBaseBytes)
        @Assert(c.maxPacketBytes() == MtuBaseBytes)
        @Assert(c.maxFrameBytes() == QuicMaxFrameBytes)
        c.SetMtuProbing(false)
        @Assert(c.CurrentMtu() == MtuBaseBytes)
    }

    // 起步预算不被偏小的 cwnd 削掉，否则第一个包就发不出去（自锁）。
    @TestCase
    func paceBudgetPrimesThenThrottles() {
        let b = PaceBudget()
        let rate: Int64 = 1000000
        let cwnd: Int64 = 100000
        @Assert(b.Allow(1200, rate, cwnd, 0, 2400))
        @Assert(b.Allow(1200, rate, cwnd, 0, 2400))
        @Assert(!b.Allow(1200, rate, cwnd, 0, 2400))
        // 1 MB/s 下 1000µs 只补 1000 字节，不够一个包。
        @Assert(!b.Allow(1200, rate, cwnd, 1000, 2400))
        @Assert(b.Allow(1200, rate, cwnd, 2000, 2400))
        @Assert(b.bytes == 800.0)
    }

    @TestCase
    func paceBudgetDisabledOrUnknownRateAlwaysAllows() {
        let off = PaceBudget()
        off.enabled = false
        @Assert(off.Allow(999999, 1, 1, 0, 1))
        let noRate = PaceBudget()
        @Assert(noRate.Allow(999999, 0, 1, 0, 1))
        @Assert(noRate.Allow(999999, -1, 1, 0, 1))
    }

    @TestCase
    func paceBudgetRefillIsCappedByCwnd() {
        let b = PaceBudget()
        @Assert(b.Allow(100, 1000000000, 5000, 0, 2400))
        @Assert(b.bytes == 2300.0)
        @Assert(b.Allow(100, 1000000000, 5000, 100000, 2400))
        @Assert(b.bytes == 4900.0)

        // cwnd 比起步预算还小：起步那一发必须照样放行。
        let small = PaceBudget()
        @Assert(small.Allow(1264, 1000000, 1200, 0, 2400))
        @Assert(!small.Allow(1264, 1000000, 1200, 0, 2400))
    }

    // RFC 9000 §13.2.1：第 1 个 ack-eliciting 包压住，第 2 个或 25ms 到点才回。
    @TestCase
    func ackDelayHoldsFirstPacketUntilSecondOrTimer() {
        let a = AckDelayPolicy()
        @Assert(!a.ShouldAck(0))
        a.OnAckElicitingReceived()
        @Assert(!a.ShouldAck(0))
        @Assert(!a.ShouldAck(10))
        @Assert(a.ShouldAck(25))
        a.OnAckSent(25)
        @Assert(!a.ShouldAck(25))
        a.OnAckElicitingReceived()
        @Assert(!a.ShouldAck(30))
        a.OnAckElicitingReceived()
        @Assert(a.ShouldAck(30))
    }

    @TestCase
    func ackDelayGapIsImmediate() {
        let a = AckDelayPolicy()
        a.OnAckElicitingReceived()
        @Assert(!a.ShouldAck(0))
        a.OnGapDetected()
        @Assert(a.ShouldAck(0))
        a.OnAckSent(0)
        @Assert(!a.ShouldAck(0))
    }

    @TestCase
    func ackDelayTimerStartsFromLastAck() {
        let a = AckDelayPolicy()
        a.OnAckSent(1000)
        @Assert(!a.ShouldAck(1000))
        a.OnAckElicitingReceived()
        @Assert(!a.ShouldAck(1024))
        @Assert(a.ShouldAck(1025))
    }
}
