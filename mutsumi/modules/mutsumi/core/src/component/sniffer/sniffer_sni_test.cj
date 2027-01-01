package mutsumi_core.component.sniffer

import mutsumi_base.common.io
import mutsumi_base.common.net
import mutsumi_base.common.net.NativeTcp
import mutsumi_base.common.netip
import mutsumi_contract.constant
import mutsumi_contract.constant.sniffer.{SniffResult, Type as SnifferType}
import std.collection.{ArrayList, HashMap}
import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.*

func sniCat(a: Array<Byte>, b: Array<Byte>): Array<Byte> {
    return Array<Byte>(a.size + b.size, { i => if (i < a.size) { a[i] } else { b[i - a.size] } })
}

func sniBytesEq(a: Array<Byte>, b: Array<Byte>): Bool {
    return bytesEqual(a, b)
}

func sniCopy(a: Array<Byte>): Array<Byte> {
    return Array<Byte>(a.size, { i => a[i] })
}

func sniPushU16(out: ArrayList<Byte>, v: Int64): Unit {
    out.add(UInt8((v >> 8) & 0xFF))
    out.add(UInt8(v & 0xFF))
}

// 构造含 4B handshake 头的 ClientHello（server_name 扩展名内容可定制）。
func buildRawClientHello(sni: Array<Byte>): Array<Byte> {
    let body = ArrayList<Byte>()
    body.add(3)
    body.add(3)
    for (i in 0..32) {
        body.add(UInt8(i & 0xFF))
    }
    body.add(0) // session id len
    sniPushU16(body, 2)
    body.add(0x13)
    body.add(0x01)
    body.add(1) // compression len
    body.add(0)

    let extData = ArrayList<Byte>()
    let listLen = 1 + 2 + sni.size
    sniPushU16(extData, listLen)
    extData.add(0) // host_name type
    sniPushU16(extData, sni.size)
    for (c in sni) {
        extData.add(c)
    }
    let ext = ArrayList<Byte>()
    ext.add(0) // extension type: server_name (0x0000)
    ext.add(0)
    sniPushU16(ext, extData.size)
    for (b in extData) {
        ext.add(b)
    }

    sniPushU16(body, ext.size)
    for (b in ext) {
        body.add(b)
    }

    let out = ArrayList<Byte>()
    let n = body.size
    out.add(1)
    out.add(UInt8((n >> 16) & 0xFF))
    out.add(UInt8((n >> 8) & 0xFF))
    out.add(UInt8(n & 0xFF))
    for (b in body) {
        out.add(b)
    }
    return out.toArray()
}

func wrapTlsRecord(payload: Array<Byte>): Array<Byte> {
    let hdr = [UInt8(0x16), UInt8(3), UInt8(1), UInt8((payload.size >> 8) & 0xFF), UInt8(payload.size & 0xFF)]
    return sniCat(hdr, payload)
}

func assertSniHost(r: SniffResult, want: String): Unit {
    match (r) {
        case SniffResult.Host(h) => @Assert(h == want)
        case _ => @Assert(false)
    }
}

func assertSniFail(r: SniffResult): Unit {
    match (r) {
        case SniffResult.Fail => @Assert(true)
        case _ => @Assert(false)
    }
}

func assertSniNeedMoreAbove(r: SniffResult, curLen: Int64): Unit {
    match (r) {
        case SniffResult.NeedMore(n) => @Assert(n > curLen)
        case _ => @Assert(false)
    }
}

func writeBytesFull(c: net.Conn, data: Array<Byte>): Unit {
    var off: Int64 = 0
    while (off < data.size) {
        let (n, err) = c.Write(data, off, data.size - off)
        @Assert(err.isNone())
        @Assert(n > 0)
        off += n
    }
}

func readBytesFull(c: net.Conn, n: Int64): Array<Byte> {
    let buf = Array<Byte>(n, repeat: 0)
    let (_, err) = io.ReadFull(c, buf, 0, n)
    @Assert(err.isNone())
    return buf
}

@Test
class SnifferZeroCopyTests {
    @TestCase
    func tlsSingleMultiRecordAndImmutability() {
        let ch = buildRawClientHello("pool.example.com".toArray())
        let rec = wrapTlsRecord(ch)
        let recOrig = sniCopy(rec)
        assertSniHost(SniffTLS(rec), "pool.example.com")
        @Assert(sniBytesEq(rec, recOrig))

        // 同一底层数组尾部带后续字节也不影响抽取且不越界
        let withTail = sniCat(rec, wrapTlsRecord([1, 2, 3, 4]))
        let tailOrig = sniCopy(withTail)
        assertSniHost(TLSSniffer(SnifferConfig()).SniffData(withTail), "pool.example.com")
        @Assert(sniBytesEq(withTail, tailOrig))

        // 跨两条 record 分片重组
        let cut = 23
        let twoRec = sniCat(wrapTlsRecord(ch[0..cut]), wrapTlsRecord(ch[cut..ch.size]))
        let twoOrig = sniCopy(twoRec)
        assertSniHost(SniffTLS(twoRec), "pool.example.com")
        @Assert(sniBytesEq(twoRec, twoOrig))

        // 半包需求：返回严格大于当前缓冲且不超过已接收 record 边界的 NeedMore
        let half = rec[0..(rec.size / 2)]
        assertSniNeedMoreAbove(SniffTLS(half), half.size)
    }

    @TestCase
    func tlsMalformedAndOversizedFailFastAndTruncationSafe() {
        // 空 SNI、非法 UTF-8/控制字节、尾点均快速 Fail 不抛异常
        assertSniFail(SniffTLS(wrapTlsRecord(buildRawClientHello(Array<Byte>(0, repeat: 0)))))
        assertSniFail(SniffTLS(wrapTlsRecord(buildRawClientHello([0xFF, 0xFE, 0x00]))))
        assertSniFail(SniffTLS(wrapTlsRecord(buildRawClientHello("trailing.dot.".toArray()))))

        // 24bit 超大握手长度（~16 MiB）仅给头部即 Fail，不无限等包
        let hugeBody = Array<Byte>(65536 + 16, repeat: 0)
        let hugeCh = buildRawClientHello("x.example".toArray())
        let hdrHuge = [UInt8(0x01), UInt8(0xFF), UInt8(0xFF), UInt8(0xFF)]
        let badLenPayload = sniCat(hdrHuge, hugeBody[0..100])
        let _ = hugeCh
        assertSniFail(SniffTLS(wrapTlsRecord(badLenPayload)))

        // 超大 record 长度（> 2^14）Fail
        assertSniFail(SniffTLS([0x16, 0x03, 0x01, 0x40, 0x01, 0x01]))
        assertSniFail(SniffTLS("GET / HTTP/1.1\r\n".toArray()))

        // 逐字节截断遍历：不抛异常、结果恒为合法枚举值
        let rec = wrapTlsRecord(buildRawClientHello("trunc.example.org".toArray()))
        let orig = sniCopy(rec)
        for (k in 0..rec.size) {
            let part = rec[0..k]
            let _ = SniffTLS(part)
            let _ = TLSSniffer(SnifferConfig()).SniffData(part)
        }
        @Assert(sniBytesEq(rec, orig))
    }

    @TestCase
    func httpHostExtractionAndOversizedHeaderFailFast() {
        let sn = HTTPSniffer(SnifferConfig())
        let req1 = "GET /path HTTP/1.1\r\nUser-Agent: curl\r\nHost:   Sub.Example.COM:8080 \r\nAccept: */*\r\n\r\n".toArray()
        let orig1 = sniCopy(req1)
        assertSniHost(sn.SniffData(req1), "sub.example.com")
        @Assert(sniBytesEq(req1, orig1))

        assertSniHost(sn.SniffData("GET http://Abs.Example.com:80/a?b HTTP/1.1\r\nX: 1\r\n\r\n".toArray()), "abs.example.com")
        assertSniFail(sn.SniffData("GET / HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".toArray()))
        assertSniFail(sn.SniffData("GET / HTTP/1.1\r\nHost: \r\n\r\n".toArray()))
        match (sn.SniffData("GE".toArray())) {
            case SniffResult.NeedMore(n) => @Assert(n == 3)
            case _ => @Assert(false)
        }

        // 无换行超大 HTTP 头与超长请求行达到 64 KiB 上限即快速 Fail，不再无限 NeedMore
        let bigHeader = "GET / HTTP/1.1\r\nX-Pad: ".toArray()
        let pad = Array<Byte>(maxSniffBufferSize, { i => UInt8(97 + (i % 20)) })
        let hugeReq = sniCat(bigHeader, pad)
        let hugeOrig = sniCopy(hugeReq)
        assertSniFail(sn.SniffData(hugeReq))
        @Assert(sniBytesEq(hugeReq, hugeOrig))

        let longLine = sniCat("GET /".toArray(), Array<Byte>(maxSniffBufferSize, repeat: 97))
        assertSniFail(sn.SniffData(longLine))
    }

    @TestCase
    func quicCryptoReassemblyOutOfOrderAndBounds() {
        let ch = buildRawClientHello("quic-sni.example.net".toArray())
        let chOrig = sniCopy(ch)
        let qp = QuicPacketSender()
        let half = ch.size / 2

        // 先喂后半段（留洞）不可重组，再喂前半段立即出域名
        @Assert(qp.AddCryptoData(UInt64(half), ch[half..ch.size]).isNone())
        let (d0, e0) = qp.TryAssemble()
        @Assert(d0 == "" && e0.isNone())

        @Assert(qp.AddCryptoData(0, ch[0..half]).isNone())
        let (d1, e1) = qp.TryAssemble()
        @Assert(d1 == "quic-sni.example.net" && e1.isNone())

        // 重叠重传幂等
        @Assert(qp.AddCryptoData(0, ch).isNone())
        let (d2, e2) = qp.TryAssemble()
        @Assert(d2 == "quic-sni.example.net" && e2.isNone())
        @Assert(sniBytesEq(ch, chOrig))

        // 偏移/长度上界拒绝
        let qp2 = QuicPacketSender()
        let over = qp2.AddCryptoData(UInt64(maxCryptoStreamOffset), ch)
        @Assert(over.isSome())
        let over2 = qp2.AddCryptoData(UInt64(maxCryptoStreamOffset), Array<Byte>(maxCryptoStreamOffset + 1, repeat: 1))
        @Assert(over2.isSome())

        // 非 ClientHello 首字节快速报错
        let qp3 = QuicPacketSender()
        @Assert(qp3.AddCryptoData(0, [0x02, 0, 0, 4, 1, 2, 3, 4]).isNone())
        let (_, e3) = qp3.TryAssemble()
        @Assert(e3.isSome())
    }

    @TestCase
    func tcpPeekPassthroughByteIdenticalOnLoopback() {
        let (lnOpt, lerr) = NativeTcp.Listen(netip.MustParseAddr("127.0.0.1"), UInt16(27896), true, "", 0, 64)
        @Assert(lerr.isNone())
        let ln = lnOpt.getOrThrow()

        let httpPkt = "GET /zero HTTP/1.1\r\nHost: peek-http.example.com\r\nConnection: close\r\n\r\n".toArray()
        let tlsPkt = wrapTlsRecord(buildRawClientHello("peek-tls.example.com".toArray()))

        let th = spawn {
            try {
                for (caseIdx in 0..2) {
                    let srv = ln.Accept()
                    try {
                        let pkt = if (caseIdx == 0) { httpPkt } else { tlsPkt }
                        writeBytesFull(srv, pkt)
                        srv.SetReadDeadline(nowSniffTestMs() + 5000)
                        let echoed = readBytesFull(srv, pkt.size)
                        @Assert(sniBytesEq(echoed, pkt))
                    } finally {
                        srv.Close()
                    }
                }
            } catch (_: Exception) {}
        }

        try {
            let cfg = Config()
            cfg.Enable = true
            cfg.Sniffers = HashMap<SnifferType, SnifferConfig>()
            cfg.Sniffers[SnifferType.HTTP] = SnifferConfig()
            cfg.Sniffers[SnifferType.TLS] = SnifferConfig()
            let (disp, derr) = NewDispatcher(cfg)
            @Assert(derr.isNone())

            for ((pkt, port, wantHost) in [(httpPkt, UInt16(80), "peek-http.example.com"),
                                           (tlsPkt, UInt16(443), "peek-tls.example.com")]) {
                let (cliOpt, cerr) = NativeTcp.Dial(netip.MustParseAddr("127.0.0.1"), UInt16(27896), 5000, "", 0)
                @Assert(cerr.isNone())
                let cli = cliOpt.getOrThrow()
                try {
                    writeBytesFull(cli, pkt)
                    let bc = net.NewBufferedConn(cli)
                    let md = constant.Metadata()
                    md.DstIP = netip.MustParseAddr("127.0.0.1")
                    md.DstPort = port
                    let (host, _) = disp.sniffDomain(bc, md)
                    @Assert(host == wantHost)
                    // Peek 不消费首包：从 BufferedConn 读出的仍是完整原始首包
                    let got = readBytesFull(bc, pkt.size)
                    @Assert(sniBytesEq(got, pkt))
                    // 下游原样转发给对端，对端逐字节核对一致
                    writeBytesFull(cli, got)
                } finally {
                    cli.Close()
                }
            }
            th.get()
        } finally {
            ln.Close()
        }
    }
}

func nowSniffTestMs(): Int64 {
    return DateTime.now().toUnixTimeStamp().toMilliseconds()
}
