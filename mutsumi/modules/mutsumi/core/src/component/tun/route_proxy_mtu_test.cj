package mutsumi_core.component.tun

import std.unittest.*
import std.unittest.testmacro.*

import std.collection.ArrayList
import std.sync.Mutex

func mtuTestV4(bytes: Array<Byte>): Array<Byte> {
    return [bytes[0], bytes[1], bytes[2], bytes[3]]
}

class MtuTestHarness {
    let pkts = ArrayList<Array<Byte>>()
    let mux = Mutex()

    func writer(pkt: Array<Byte>): Unit {
        mux.lock()
        pkts.add(pkt)
        mux.unlock()
    }

    func snapshot(): Array<Array<Byte>> {
        mux.lock()
        let out = Array<Array<Byte>>(pkts.size, repeat: Array<Byte>(0, repeat: 0))
        for (i in 0..pkts.size) {
            out[i] = pkts[i]
        }
        mux.unlock()
        return out
    }
}

func mtuSynSeg(version: Int64): TcpSegment {
    let src = if (version == 4) {
        mtuTestV4([10, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    } else {
        Array<Byte>(16, repeat: 0)
    }
    let dst = if (version == 4) {
        mtuTestV4([93, 184, 216, 34, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    } else {
        var v6 = Array<Byte>(16, repeat: 0)
        v6[0] = 0x20
        v6[15] = 0x01
        v6
    }
    return TcpSegment(version, src, dst, 12345, 443, 1000, 0, TcpFlagSYN, 20, 0)
}

func mtuPayloadSize(version: Int64, pkt: Array<Byte>): Int64 {
    let overhead = if (version == 4) { 40 } else { 60 }
    return Int64(pkt.size) - overhead
}

@Test
class RouteProxyMtuTests {
    @TestCase
    func proxyClampsTinyMtuAndKeepsValid() {
        let h = MtuTestHarness()
        let p1 = TcpRouteProxy({ _, _, _, _, _ => () }, { _: Array<Byte> => () }, mtu: 100)
        @Assert(p1.mtu == 1500)
        let p2 = TcpRouteProxy({ _, _, _, _, _ => () }, { _: Array<Byte> => () }, mtu: 576)
        @Assert(p2.mtu == 576)
        let p3 = TcpRouteProxy({ _, _, _, _, _ => () }, { _: Array<Byte> => () })
        @Assert(p3.mtu == 1500)
        let p4 = TcpRouteProxy({ _, _, _, _, _ => () }, h.writer, mtu: 1200)
        @Assert(p4.mtu == 1200)
        p1.Close()
        p2.Close()
        p3.Close()
        p4.Close()
    }

    @TestCase
    func maxSegPayloadUsesVersionOverhead() {
        let h = MtuTestHarness()
        let proxy = TcpRouteProxy({ _, _, _, _, _ => () }, h.writer, mtu: 1200)
        let f4 = RouteTcpFlow(proxy, mtuSynSeg(4), 5000)
        @Assert(f4.maxSegPayload() == 1160)
        let f6 = RouteTcpFlow(proxy, mtuSynSeg(6), 5000)
        @Assert(f6.maxSegPayload() == 1140)
        // mtu<576 在构造期即钳回 1500，保底 512 分支不可达但防御仍在。
        let tight = TcpRouteProxy({ _, _, _, _, _ => () }, h.writer, mtu: 540)
        let ft = RouteTcpFlow(tight, mtuSynSeg(4), 5000)
        @Assert(ft.maxSegPayload() == 1460)
        proxy.Close()
        tight.Close()
    }

    @TestCase
    func writeBufSegmentsByMtuInOrder() {
        let h = MtuTestHarness()
        let proxy = TcpRouteProxy({ _, _, _, _, _ => () }, h.writer, mtu: 1200)
        let flow = RouteTcpFlow(proxy, mtuSynSeg(4), 5000)
        let (wn, werr) = flow.writeBuf(Array<Byte>(3000, repeat: 0x41), 0, 3000)
        @Assert(wn == 3000 && werr.isNone())
        let pkts = h.snapshot()
        let sizes = ArrayList<Int64>()
        for (p in pkts) {
            let ps = mtuPayloadSize(4, p)
            if (ps > 0) {
                sizes.add(ps)
            }
        }
        @Assert(sizes.size == 3)
        @Assert(sizes[0] == 1160 && sizes[1] == 1160 && sizes[2] == 680)
        @Assert(flow.serverNext == 5000 + 1 + 3000)
        @Assert(flow.retx.size == 3)
        flow.closeFlow()
        proxy.Close()
    }

    @TestCase
    func writeBufZeroNegativeAndEmptyNoAllocation() {
        let h = MtuTestHarness()
        let proxy = TcpRouteProxy({ _, _, _, _, _ => () }, h.writer, mtu: 1200)
        let flow = RouteTcpFlow(proxy, mtuSynSeg(4), 5000)
        let (z, zerr) = flow.writeBuf(Array<Byte>(8, repeat: 0), 0, 0)
        @Assert(z == 0 && zerr.isNone())
        let (n, nerr) = flow.writeBuf(Array<Byte>(8, repeat: 0), 0, -5)
        @Assert(n == 0 && nerr.isNone())
        let (only, oerr) = flow.writeBuf(Array<Byte>(10, repeat: 0x42), 0, 10)
        @Assert(only == 10 && oerr.isNone())
        var dataPkts: Int64 = 0
        for (p in h.snapshot()) {
            if (mtuPayloadSize(4, p) > 0) { dataPkts += 1 }
        }
        @Assert(dataPkts == 1)
        flow.closeFlow()
        proxy.Close()
    }

    @TestCase
    func windowStallResumesAfterPeerAck() {
        let h = MtuTestHarness()
        let proxy = TcpRouteProxy({ _, _, _, _, _ => () }, h.writer, mtu: 1200)
        let flow = RouteTcpFlow(proxy, mtuSynSeg(4), 5000)
        flow.window = 100
        let done = Array<Int64>(1, repeat: -1)
        spawn {
            let (n, _) = flow.writeBuf(Array<Byte>(250, repeat: 0x43), 0, 250)
            done[0] = n
        }
        sleep(Duration.millisecond * 60)
        // 窗口耗尽后必须停发等待 ACK（不越窗、不死循环）。
        @Assert(done[0] == -1)
        var stalledData: Int64 = 0
        for (p in h.snapshot()) {
            if (mtuPayloadSize(4, p) > 0) { stalledData += 1 }
        }
        @Assert(stalledData == 1)
        var waited: Int64 = 0
        while (done[0] == -1 && waited < 3000) {
            let ack = TcpSegment(4, flow.srcIP, flow.dstIP, flow.srcPort, flow.dstPort,
                1001, flow.serverNext, TcpFlagACK, 20, 0)
            flow.mux.lock()
            flow.handle(ack)
            flow.mux.unlock()
            sleep(Duration.millisecond * 20)
            waited += 20
        }
        @Assert(done[0] == 250)
        flow.closeFlow()
        proxy.Close()
    }

    @TestCase
    func peerAckNeverRunsAheadOfServerNext() {
        let h = MtuTestHarness()
        let proxy = TcpRouteProxy({ _, _, _, _, _ => () }, h.writer, mtu: 1200)
        let flow = RouteTcpFlow(proxy, mtuSynSeg(4), 5000)
        let bogusAck = TcpSegment(4, flow.srcIP, flow.dstIP, flow.srcPort, flow.dstPort,
            1001, 99999999, TcpFlagACK, 20, 0)
        flow.mux.lock()
        flow.handle(bogusAck)
        flow.mux.unlock()
        @Assert(flow.peerAck == flow.serverNext)
        flow.closeFlow()
        proxy.Close()
    }

    @TestCase
    func rstClosesFlowWithoutDeadlockViaOnSegment() {
        let h = MtuTestHarness()
        let handled = Array<Bool>(1, repeat: false)
        let proxy = TcpRouteProxy({ conn, _, _, _, _ =>
            let _ = conn
            handled[0] = true
        }, h.writer, mtu: 1200)
        let syn = mtuSynSeg(4)
        proxy.OnSegment(syn)
        var waited: Int64 = 0
        while (!handled[0] && waited < 2000) {
            sleep(Duration.millisecond * 10)
            waited += 10
        }
        @Assert(handled[0], true)
        let rst = TcpSegment(4, syn.SrcIP, syn.DstIP, syn.SrcPort, syn.DstPort,
            1001, 0, TcpFlagRST, 20, 0)
        spawn {
            proxy.OnSegment(rst)
        }
        waited = 0
        while (proxy.FlowCount() != 0 && waited < 2000) {
            sleep(Duration.millisecond * 10)
            waited += 10
        }
        @Assert(proxy.FlowCount() == 0)
        proxy.Close()
    }

    @TestCase
    func writeBufAfterCloseFailsFast() {
        let h = MtuTestHarness()
        let proxy = TcpRouteProxy({ _, _, _, _, _ => () }, h.writer, mtu: 1200)
        let flow = RouteTcpFlow(proxy, mtuSynSeg(4), 5000)
        flow.closeFlow()
        let (w, werr2) = flow.writeBuf(Array<Byte>(100, repeat: 1), 0, 100)
        @Assert(w == 0 && werr2.isSome())
        proxy.Close()
    }
}
