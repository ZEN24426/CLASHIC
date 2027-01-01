package mutsumi_core.component.tun

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*

// 独立参考实现：逐字节拼 16 位大端字求和（与 sum16 的展开写法不同源）。
func c55RefSum16(data: Array<Byte>, start: Int64, end: Int64): Int64 {
    var s: Int64 = 0
    var i = start
    while (i + 1 < end) {
        s += Int64(data[i]) * 256 + Int64(data[i + 1])
        i += 2
    }
    if (i < end) {
        s += Int64(data[i]) * 256
    }
    return s
}

func c55CsumPattern(size: Int64): Array<Byte> {
    let out = Array<Byte>(size, repeat: 0)
    for (i in 0..size) {
        out[i] = UInt8(((i * 37) ^ (i >> 3) ^ 0x5b) & 0xff)
    }
    return out
}

class C55TunMemIO <: TunIO {
    private let packets: ArrayList<Array<Byte>>
    private var idx: Int64 = 0
    let writes: ArrayList<Array<Byte>> = ArrayList<Array<Byte>>()

    init(packets: ArrayList<Array<Byte>>) {
        this.packets = packets
    }

    public func Read(b: Array<Byte>, offset: Int64, _: Int64): (Int64, Option<Exception>) {
        if (idx >= packets.size) {
            return (0, Some(Exception("tun test eof")))
        }
        let p = packets[idx]
        idx += 1
        b[offset..(offset + p.size)] = p[0..p.size]
        return (p.size, None)
    }

    public func Write(b: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        let out = Array<Byte>(length, repeat: 0)
        out[0..length] = b[offset..(offset + length)]
        writes.add(out)
        return (length, None)
    }

    public func Close(): Unit {}
}

@Test
class C55TunChecksumTests {
    @TestCase
    func sum16Rfc1071VectorsOddLengthsAndOffsetsMatchReference() {
        // RFC 1071 经典 8 字节向量与追加奇数字节向量（外部独立 1's complement 核对值）
        let v1: Array<Byte> = [0x00, 0x01, 0xf2, 0x03, 0xf4, 0xf5, 0xf6, 0xf7]
        @Assert(checksum16(v1, 0, v1.size) == 0x220d)
        @Assert(foldChecksum(c55RefSum16(v1, 0, v1.size)) == 0xddf2)
        let v2: Array<Byte> = [0x00, 0x01, 0xf2, 0x03, 0xf4, 0xf5, 0xf6, 0xf7, 0x22]
        @Assert(checksum16(v2, 0, v2.size) == 0x000d)
        @Assert(foldChecksum(sum16(v2, 0, v2.size)) == 0xfff2)

        // 偶数、奇数、空、跨 8 字节展开边界与非零/非偶对齐偏移逐项与参考实现对拍
        let data = c55CsumPattern(70000)
        for (start in [0, 1, 3, 7, 12, 13]) {
            var len: Int64 = 0
            while (len <= 80) {
                @Assert(sum16(data, start, start + len) == c55RefSum16(data, start, start + len))
                len += 1
            }
            for (n in [1400, 1401, 1407, 8191, 65535]) {
                @Assert(sum16(data, start, start + n) == c55RefSum16(data, start, start + n))
                @Assert(checksum16(data, start, start + n) == ((foldChecksum(c55RefSum16(data, start, start + n)) ^ 0xffff) & 0xffff))
            }
        }
        // 全 0xFF 进位回卷压力（连续 16 个 0xffff 产生进位链）
        let ff = Array<Byte>(8192, repeat: 0xff)
        @Assert(foldChecksum(sum16(ff, 0, ff.size)) == 0xffff)
        @Assert(checksum16(ff, 0, ff.size) == 0)
    }

    @TestCase
    func buildAndVerifyIpv4Ipv6UdpTcpAcrossMtuAndMaxBoundaries() {
        let src4: Array<Byte> = [UInt8(192), UInt8(168), UInt8(1), UInt8(100)]
        let dst4: Array<Byte> = [UInt8(203), UInt8(0), UInt8(113), UInt8(7)]
        let src6: Array<Byte> = [UInt8(0x20), UInt8(0x01), UInt8(0x0d), UInt8(0xb8), 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, UInt8(1)]
        let dst6: Array<Byte> = [UInt8(0x26), UInt8(0x07), 0xf0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0x02, 0x22]
        for (n in [0, 1, 2, 7, 8, 31, 1472, 1500, 4097]) {
            let pl = c55CsumPattern(n)
            let u4 = BuildIPv4Udp(src4, dst4, 12345, 443, pl)
            @Assert(VerifyIPPacketChecksums(u4))
            @Assert(u4[26] != 0 || u4[27] != 0)
            let (upOpt, uerr) = ParseIPPacket(u4)
            @Assert(uerr.isNone())
            let u = upOpt.getOrThrow().Udp.getOrThrow()
            @Assert(u.SrcIP.size == 4 && u.DstIP.size == 4 && u.Payload.size == n)
            @Assert(u.SrcPort == 12345 && u.DstPort == 443)
            for (i in 0..n) {
                @Assert(u.Payload[i] == pl[i])
            }

            let t4 = BuildIPv4Tcp(src4, dst4, 12345, 443, 0x12345678, 0x9abcdef0,
                TcpFlagPSH | TcpFlagACK, 65535, pl)
            @Assert(VerifyIPPacketChecksums(t4))
            let (tOpt, tErr) = ParseIPPacket(t4)
            @Assert(tErr.isNone())
            let t = tOpt.getOrThrow().Tcp.getOrThrow()
            @Assert(t.Seq == 0x12345678 && t.Ack == 0x9abcdef0 && t.Payload.size == n)

            let u6 = BuildIPv6Udp(src6, dst6, 12345, 443, pl)
            @Assert(VerifyIPPacketChecksums(u6))
            @Assert(u6[46] != 0 || u6[47] != 0)
            let (u6Opt, u6Err) = ParseIPPacket(u6)
            @Assert(u6Err.isNone())
            let u6d = u6Opt.getOrThrow().Udp.getOrThrow()
            @Assert(u6d.Payload.size == n && u6d.DstIP[15] == dst6[15])

            let t6 = BuildIPv6Tcp(src6, dst6, 12345, 443, 99, 101, TcpFlagSYN | TcpFlagACK, 4096, pl)
            @Assert(VerifyIPPacketChecksums(t6))
        }

        // IPv4/IPv6 满最大合法长度包（65535 总长度 / 65535 载荷长度）
        let maxU4 = BuildIPv4Udp(src4, dst4, 1, 2, c55CsumPattern(65535 - 28))
        @Assert(maxU4.size == 65535 && VerifyIPPacketChecksums(maxU4))
        let maxT4 = BuildIPv4Tcp(src4, dst4, 1, 2, 0, 0, TcpFlagACK, 1024, c55CsumPattern(65535 - 40))
        @Assert(maxT4.size == 65535 && VerifyIPPacketChecksums(maxT4))
        let maxU6 = BuildIPv6Udp(src6, dst6, 1, 2, c55CsumPattern(65535 - 8))
        @Assert(VerifyIPPacketChecksums(maxU6))
        let maxT6 = BuildIPv6Tcp(src6, dst6, 1, 2, 0, 0, TcpFlagACK, 1024, c55CsumPattern(65535 - 20))
        @Assert(VerifyIPPacketChecksums(maxT6))

        // 篡改载荷任一字节异或 1（和式必变 ±1 或 ±256）→ 校验必须失败
        let mutTcp = BuildIPv4Tcp(src4, dst4, 1, 2, 5, 6, TcpFlagPSH, 100, c55CsumPattern(300))
        mutTcp[41] = mutTcp[41] ^ UInt8(1)
        @Assert(!VerifyIPPacketChecksums(mutTcp))
        let mutU = BuildIPv4Udp(src4, dst4, 1, 2, c55CsumPattern(300))
        mutU[30] = mutU[30] ^ UInt8(1)
        @Assert(!VerifyIPPacketChecksums(mutU))
        // IPv4 UDP checksum=0 按 RFC 768 豁免（合法）
        let z = BuildIPv4Udp(src4, dst4, 1, 2, c55CsumPattern(10))
        z[26] = 0
        z[27] = 0
        @Assert(VerifyIPPacketChecksums(z))
        let z6 = BuildIPv6Udp(src6, dst6, 1, 2, c55CsumPattern(10))
        z6[46] = 0
        z6[47] = 0
        @Assert(!VerifyIPPacketChecksums(z6))
    }

    @TestCase
    func icmpEchoV4V6RepliesChecksumsAndSwappedAddressesExact() {
        // IPv4 ICMP Echo Request：20B IP + 8B ICMP + 奇数 33B payload
        let src4: Array<Byte> = [UInt8(10), UInt8(0), UInt8(0), UInt8(2)]
        let dst4: Array<Byte> = [UInt8(10), UInt8(0), UInt8(0), UInt8(1)]
        let req4 = Array<Byte>(20 + 8 + 33, repeat: 0)
        req4[0] = 0x45
        putBe16(req4, 2, req4.size)
        req4[8] = 64
        req4[9] = 1
        req4[12..16] = src4[0..4]
        req4[16..20] = dst4[0..4]
        putBe16(req4, 10, checksum16(req4, 0, 20))
        req4[20] = 8
        for (i in 0..25) {
            req4[28 + i] = UInt8(i * 3)
        }
        putBe16(req4, 22, checksum16(req4, 20, req4.size))
        @Assert(VerifyIPPacketChecksums(req4))
        let rep4Opt = TryIcmpEcho(req4)
        @Assert(rep4Opt.isSome())
        let rep4 = rep4Opt.getOrThrow()
        @Assert(rep4.size == req4.size && rep4[20] == 0)
        @Assert(rep4[12] == dst4[0] && rep4[15] == dst4[3] && rep4[16] == src4[0] && rep4[19] == src4[3])
        @Assert(VerifyIPPacketChecksums(rep4))
        @Assert(checksum16(rep4, 20, rep4.size) == 0)
        for (i in 0..25) {
            @Assert(rep4[28 + i] == UInt8(i * 3))
        }

        // IPv6 ICMPv6 Echo Request：40B IP + 8B ICMP + 奇数 21B payload
        let src6 = c55CsumPattern(16)
        let dst6 = c55CsumPattern(16)
        let req6 = Array<Byte>(40 + 8 + 21, repeat: 0)
        req6[0] = 0x60
        putBe16(req6, 4, req6.size - 40)
        req6[6] = 58
        req6[7] = 64
        req6[8..24] = src6[0..16]
        req6[24..40] = dst6[0..16]
        req6[40] = 128
        for (i in 0..13) {
            req6[48 + i] = UInt8(i * 11 + 1)
        }
        let pseudo6 = sum16(req6, 8, 40) + ((req6.size - 40) >> 16) + ((req6.size - 40) & 0xffff) + 58
        putBe16(req6, 42, (foldChecksum(pseudo6 + sum16(req6, 40, req6.size)) ^ 0xffff) & 0xffff)
        let rep6 = TryIcmpv6Echo(req6).getOrThrow()
        @Assert(rep6[40] == 129)
        @Assert(rep6[8] == dst6[0] && rep6[23] == dst6[15] && rep6[24] == src6[0] && rep6[39] == src6[15])
        let pseudoRep = sum16(rep6, 8, 40) + ((rep6.size - 40) >> 16) + ((rep6.size - 40) & 0xffff) + 58
        @Assert(foldChecksum(pseudoRep + sum16(rep6, 40, rep6.size)) == 0xffff)
        @Assert(VerifyIPPacketChecksums(rep6))
    }

    @TestCase
    func engineViewLoopRetainedPayloadAndSrcIPSurviveNextPacket() {
        let src1: Array<Byte> = [UInt8(10), UInt8(1), UInt8(1), UInt8(1)]
        let src2: Array<Byte> = [UInt8(10), UInt8(2), UInt8(2), UInt8(2)]
        let dst: Array<Byte> = [UInt8(8), UInt8(8), UInt8(8), UInt8(8)]
        let p1 = BuildIPv4Udp(src1, dst, 5001, 53, c55CsumPattern(1501))
        let p2 = BuildIPv4Udp(src2, dst, 5002, 53, Array<Byte>(77, repeat: 0xEE))
        let list = ArrayList<Array<Byte>>([p1, p2])
        let io = C55TunMemIO(list)
        let keptSrc: ArrayList<Array<Byte>> = ArrayList<Array<Byte>>()
        let keptPay: ArrayList<Array<Byte>> = ArrayList<Array<Byte>>()
        let engine = TunEngine(io, { u =>
            keptSrc.add(u.SrcIP)
            keptPay.add(u.Payload)
            return None
        })
        engine.Start()
        var waited = 0
        while (!engine.Exited() && waited < 200) {
            sleep(Duration.millisecond * 10)
            waited += 1
        }
        @Assert(engine.Exited())
        engine.Stop()
        @Assert(engine.UdpPackets() == 2)
        @Assert(keptPay.size == 2 && keptSrc.size == 2)
        @Assert(keptPay[0].size == 1501 && keptPay[1].size == 77)
        let exp1 = c55CsumPattern(1501)
        for (i in 0..1501) {
            @Assert(keptPay[0][i] == exp1[i])
        }
        for (i in 0..77) {
            @Assert(keptPay[1][i] == 0xEE)
        }
        @Assert(keptSrc[0][0] == 10 && keptSrc[0][2] == 1 && keptSrc[0][3] == 1)
        @Assert(keptSrc[1][0] == 10 && keptSrc[1][2] == 2 && keptSrc[1][3] == 2)
    }
}
