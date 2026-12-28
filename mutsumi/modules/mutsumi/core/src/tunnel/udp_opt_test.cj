package mutsumi_core.tunnel

import std.sync.AtomicInt64
import std.time.MonoTime
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.context
import mutsumi_base.common.net
import mutsumi_contract.constant

class UdpTestAddr <: net.Addr {
    public func Network(): String { return "udp" }
    public func toString(): String { return "127.0.0.1:53" }
}

class UdpTestPacket <: constant.PacketAdapter {
    public let seq: Int64
    private let drops: AtomicInt64
    private let meta: constant.Metadata

    init(seq: Int64, drops: AtomicInt64) {
        this.seq = seq
        this.drops = drops
        this.meta = constant.Metadata()
    }

    public func Data(): Array<Byte> { return [UInt8(seq & 0xff)] }
    public func Drop(): Unit { let _ = drops.fetchAdd(1) }
    public func LocalAddr(): net.Addr { return UdpTestAddr() }
    public func WriteBack(_: Array<Byte>, _: net.Addr): (Int64, Option<Exception>) { return (0, None) }
    public func Metadata(): constant.Metadata { return meta }
    public func Key(): String { return "k" }
}

class UdpCountingPacketConn <: constant.PacketConn {
    public var deadlineCalls: Int64 = 0
    public var lastDeadlineMs: Int64 = 0

    public func ResolveUDP(_: context.Context, _: constant.Metadata): Unit {}
    public func ReadFrom(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, net.Addr, Option<Exception>) {
        let _ = buffer; let _ = offset; let _ = length
        return (0, UdpTestAddr(), None)
    }
    public func WriteTo(buffer: Array<Byte>, offset: Int64, length: Int64, _: net.Addr): (Int64, Option<Exception>) {
        let _ = buffer; let _ = offset
        return (length, None)
    }
    public func WaitReadFrom(): net.WaitReadFromResult {
        return net.WaitReadFromResult(Array<Byte>(0, repeat: 0), { => }, UdpTestAddr(), Some(Exception("eof")))
    }
    public func Close(): Unit {}
    public func LocalAddr(): net.Addr { return UdpTestAddr() }
    public func SetDeadline(_: Int64): Unit {}
    public func SetReadDeadline(t: Int64): Unit {
        deadlineCalls += 1
        lastDeadlineMs = t
    }
    public func SetWriteDeadline(_: Int64): Unit {}
    public func Chains(): constant.Chain { return constant.Chain() }
    public func ProviderChains(): constant.Chain { return constant.Chain() }
    public func AppendToChains(_: constant.ProxyAdapter): Unit {}
    public func RemoteDestination(): String { return "" }
}

@Test
class UdpRingQueueAndThrottleTests {
    @TestCase
    func ringQueueFifoWrapFullDropAndCloseDropsRemaining() {
        let drops = AtomicInt64(0)
        let q = packetQueue(4)

        // 满容丢弃
        @Assert(q.tryPush(UdpTestPacket(1, drops)))
        @Assert(q.tryPush(UdpTestPacket(2, drops)))
        @Assert(q.tryPush(UdpTestPacket(3, drops)))
        @Assert(q.tryPush(UdpTestPacket(4, drops)))
        @Assert(!q.tryPush(UdpTestPacket(5, drops)))
        @Assert(q.size() == 4)

        // 出队 2 个触发后续回绕
        let p1 = (q.pop().getOrThrow() as UdpTestPacket).getOrThrow()
        let p2 = (q.pop().getOrThrow() as UdpTestPacket).getOrThrow()
        @Assert(p1.seq == 1 && p2.seq == 2)
        @Assert(q.size() == 2)

        // 回绕入队
        @Assert(q.tryPush(UdpTestPacket(6, drops)))
        @Assert(q.tryPush(UdpTestPacket(7, drops)))
        @Assert(!q.tryPush(UdpTestPacket(8, drops)))

        // 顺序校验：3, 4, 6, 7
        let p3 = (q.pop().getOrThrow() as UdpTestPacket).getOrThrow()
        let p4 = (q.pop().getOrThrow() as UdpTestPacket).getOrThrow()
        @Assert(p3.seq == 3 && p4.seq == 4)

        // close 清空残留并逐个 Drop
        q.close()
        @Assert(drops.load() == 2)
        @Assert(q.size() == 0)
        @Assert(!q.tryPush(UdpTestPacket(9, drops)))
        @Assert(q.pop().isNone())
    }

    @TestCase
    func ringQueue100kPushPopBenchmark() {
        let drops = AtomicInt64(0)
        let q = packetQueue(128)
        let pkt = UdpTestPacket(42, drops)
        let iters: Int64 = 100000

        let t0 = MonoTime.now()
        var i: Int64 = 0
        while (i < iters) {
            i += 1
            if (!q.tryPush(pkt)) {
                throw Exception("unexpected full ring")
            }
            if (q.pop().isNone()) {
                throw Exception("unexpected empty ring")
            }
        }
        let elapsedMs = (MonoTime.now() - t0).toMilliseconds()
        let elapsedUs = (MonoTime.now() - t0).toMicroseconds()
        println("[BENCH UDP RingQueue] 100000 push/pop elapsed=${elapsedUs}us (${elapsedMs}ms)")
        @Assert(q.size() == 0)
    }

    @TestCase
    func deadlineThrottleReduces1000PacketCallsAndPreservesShortTimeout() {
        // 1) 60s 会话超时 → 节流间隔 = min(5000, max(15000, 100)) = 5000ms
        @Assert(calcDeadlineRefreshIntervalMs(60000) == 5000)
        let pc = UdpCountingPacketConn()
        let throttle = UdpDeadlineThrottle(60000)
        for (i in 0..1000) {
            // 1000 个小包在 1000ms 内连续到达（每包 1ms）
            let _ = throttle.maybeRefresh(pc, 10000 + i)
        }
        println("[BENCH UDP Throttle] 1000 packets / 1s -> SetReadDeadline calls=${pc.deadlineCalls} (before=1000)")
        @Assert(pc.deadlineCalls == 1)
        @Assert(pc.lastDeadlineMs == 70000)

        // 跨越 5s 边界后正常刷新
        let _ = throttle.maybeRefresh(pc, 15000)
        @Assert(pc.deadlineCalls == 2)
        @Assert(pc.lastDeadlineMs == 75000)

        // 2) 短超时 400ms → 节流间隔 = min(5000, max(100, 100)) = 100ms
        @Assert(calcDeadlineRefreshIntervalMs(400) == 100)
        let pc2 = UdpCountingPacketConn()
        let throttle2 = UdpDeadlineThrottle(400)
        let _ = throttle2.maybeRefresh(pc2, 1000)
        let _ = throttle2.maybeRefresh(pc2, 1050)
        let _ = throttle2.maybeRefresh(pc2, 1100)
        @Assert(pc2.deadlineCalls == 2)
        @Assert(pc2.lastDeadlineMs == 1500)
    }
}
