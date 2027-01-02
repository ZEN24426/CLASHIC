package mutsumi_core.component.tun

import std.unittest.*
import std.unittest.testmacro.*

// 解析结果已改为值类型 struct：字段全 let、构造后零写入。
// 关键边界是「读缓冲来自 SlabPool、解析后立即归还」——解析出的 Payload/SrcIP/DstIP
// 必须是独立拷贝，归还后被下一包覆盖也不得影响在飞的处理。
@Test
class PacketValueSemanticsTests {
    @TestCase
    func udpParseResultSurvivesBufferReuse() {
        let src: Array<Byte> = [10, 0, 0, 1]
        let dst: Array<Byte> = [10, 0, 0, 2]
        let payload: Array<Byte> = [1, 2, 3, 4, 5]
        let pkt = BuildIPv4Udp(src, dst, 5300, 53, payload)
        @Assert(VerifyIPPacketChecksums(pkt))

        // 模拟池化读缓冲：拷进一块更大的缓冲，解析后整块覆盖成垃圾再“归还”。
        let pooled = Array<Byte>(pkt.size + 64, repeat: 0)
        pooled[0..pkt.size] = pkt[0..pkt.size]
        let (pOpt, perr) = ParseIPPacket(pooled)
        @Assert(perr.isNone() && pOpt.isSome())
        let parsed = pOpt.getOrThrow()
        var i: Int64 = 0
        while (i < pooled.size) {
            pooled[i] = 0xEE
            i += 1
        }

        @Assert(parsed.Version == 4)
        @Assert(parsed.Tcp.isNone())
        let udp = parsed.Udp.getOrThrow()
        @Assert(udp.SrcPort == 5300 && udp.DstPort == 53)
        @Assert(udp.Payload.size == payload.size)
        for (k in 0..payload.size) {
            @Assert(udp.Payload[k] == payload[k])
        }
        for (k in 0..4) {
            @Assert(udp.SrcIP[k] == src[k])
            @Assert(udp.DstIP[k] == dst[k])
        }
    }

    @TestCase
    func tcpParseResultIsIndependentOfSecondParse() {
        let src: Array<Byte> = [192, 168, 1, 10]
        let dst: Array<Byte> = [192, 168, 1, 20]
        let payload: Array<Byte> = [9, 8, 7]
        let pkt = BuildIPv4Tcp(src, dst, 1234, 443, 100, 200, 0x18, 65535, payload)
        @Assert(VerifyIPPacketChecksums(pkt))

        let (p1Opt, e1) = ParseIPPacket(pkt)
        @Assert(e1.isNone() && p1Opt.isSome())
        let seg1 = p1Opt.getOrThrow().Tcp.getOrThrow()
        @Assert(seg1.Seq == 100 && seg1.Ack == 200 && seg1.Flags == 0x18)
        @Assert(seg1.HeaderLen == 20 && seg1.PayloadLen == payload.size)

        // 第二包与第一包互不影响（值语义：两份解析结果各自持有自己的拷贝）。
        let pkt2 = BuildIPv4Tcp(src, dst, 1234, 443, 300, 400, 0x10, 65535, Array<Byte>(0, repeat: 0))
        let (p2Opt, e2) = ParseIPPacket(pkt2)
        @Assert(e2.isNone() && p2Opt.isSome())
        let seg2 = p2Opt.getOrThrow().Tcp.getOrThrow()
        @Assert(seg2.Seq == 300 && seg2.Ack == 400 && seg2.PayloadLen == 0)
        @Assert(seg1.Seq == 100 && seg1.Ack == 200 && seg1.PayloadLen == payload.size)
        @Assert(seg1.Payload.size == payload.size && seg1.Payload[0] == 9)
    }

    @TestCase
    func parseBoundariesRejectMalformedPackets() {
        let (e0Opt, e0) = ParseIPPacket(Array<Byte>(0, repeat: 0))
        @Assert(e0Opt.isNone() && e0.isSome())

        let short = Array<Byte>(20, repeat: 0)
        short[0] = 0x45
        let (sOpt, sErr) = ParseIPPacket(short)
        @Assert(sOpt.isNone() && sErr.isSome())

        let badVer = Array<Byte>(40, repeat: 0)
        badVer[0] = 0x75
        let (vOpt, vErr) = ParseIPPacket(badVer)
        @Assert(vOpt.isNone() && vErr.isSome())
    }
}
