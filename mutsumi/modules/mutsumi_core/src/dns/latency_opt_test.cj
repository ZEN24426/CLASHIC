package mutsumi_core.dns

import mutsumi_base.common.context
import mutsumi_base.common.dnsmsg
import mutsumi_base.common.io
import mutsumi_base.common.net
import mutsumi_base.common.netip
import mutsumi_core.component.resolver
import std.sync.AtomicInt64
import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.*

// 模拟按预设分片返回的 net.Conn，用于精确覆盖 DoH HTTP/1.1 块读边界。
class ChunkedMockConn <: net.Conn {
    private let chunks: Array<Array<Byte>>
    private var chunkIdx: Int64 = 0
    private var chunkOff: Int64 = 0
    public var readCalls: Int64 = 0

    init(chunks: Array<Array<Byte>>) {
        this.chunks = chunks
    }

    public func Read(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        readCalls += 1
        while (chunkIdx < chunks.size) {
            let cur = chunks[chunkIdx]
            if (chunkOff >= cur.size) {
                chunkIdx += 1
                chunkOff = 0
                continue
            }
            let avail = cur.size - chunkOff
            let n = if (length < avail) { length } else { avail }
            for (i in 0..n) {
                buffer[offset + i] = cur[chunkOff + i]
            }
            chunkOff += n
            if (chunkOff >= cur.size) {
                chunkIdx += 1
                chunkOff = 0
            }
            return (n, None)
        }
        return (0, Some(io.EOFException()))
    }

    public func Write(_: Array<Byte>, _: Int64, length: Int64): (Int64, Option<Exception>) {
        return (length, None)
    }

    public func Close(): Unit {}

    public func LocalAddr(): net.Addr {
        return net.UDPAddr(netip.IPv4Unspecified(), UInt16(0))
    }

    public func RemoteAddr(): net.Addr {
        return net.UDPAddr(netip.IPv4Unspecified(), UInt16(443))
    }

    public func SetDeadline(_: Int64): Unit {}
    public func SetReadDeadline(_: Int64): Unit {}
    public func SetWriteDeadline(_: Int64): Unit {}
}

// 模拟慢 AAAA / 秒回 A 的上游 DnsClient，用于验证 ipv6=false 与 ResolveIPWithResolver 跳过 AAAA 等待。
class SlowAAAAMockClient <: DnsClient {
    public let aCalls: AtomicInt64 = AtomicInt64(0)
    public let aaaaCalls: AtomicInt64 = AtomicInt64(0)
    private let aaaaDelayMs: Int64

    init(aaaaDelayMs: Int64) {
        this.aaaaDelayMs = aaaaDelayMs
    }

    public func Address(): String {
        return "mock://slow-aaaa"
    }

    public func ResetConnection(): Unit {}

    public func ExchangeContext(_: context.Context, m: dnsmsg.Msg): (Option<dnsmsg.Msg>, Option<Exception>) {
        let q = m.Question[0]
        if (q.Qtype == dnsmsg.TypeAAAA) {
            let _ = aaaaCalls.fetchAdd(1)
            sleep(Duration.millisecond * aaaaDelayMs)
            let resp = dnsmsg.Msg()
            resp.SetRcode(m, dnsmsg.RcodeSuccess)
            let rr = dnsmsg.AAAA()
            rr.Hdr = dnsmsg.RR_Header(q.Name, dnsmsg.TypeAAAA, dnsmsg.ClassINET, 60)
            rr.AAAA = netip.MustParseAddr("2001:db8::1").AsSlice()
            resp.Answer.add(rr)
            return (Some(resp), None)
        }
        let _ = aCalls.fetchAdd(1)
        let resp = dnsmsg.Msg()
        resp.SetRcode(m, dnsmsg.RcodeSuccess)
        let rr = dnsmsg.A()
        rr.Hdr = dnsmsg.RR_Header(q.Name, dnsmsg.TypeA, dnsmsg.ClassINET, 60)
        rr.A = netip.MustParseAddr("93.184.216.34").AsSlice()
        resp.Answer.add(rr)
        return (Some(resp), None)
    }
}

func makeSampleDnsWire(id: UInt16): Array<Byte> {
    let msg = dnsmsg.Msg()
    msg.Id = id
    msg.SetQuestion("example.com.", dnsmsg.TypeA)
    let rr = dnsmsg.A()
    rr.Hdr = dnsmsg.RR_Header("example.com.", dnsmsg.TypeA, dnsmsg.ClassINET, 120)
    rr.A = netip.MustParseAddr("1.2.3.4").AsSlice()
    msg.Answer.add(rr)
    return msg.Pack()
}

func concatBytes(a: Array<Byte>, b: Array<Byte>): Array<Byte> {
    let out = Array<Byte>(a.size + b.size, repeat: 0)
    for (i in 0..a.size) {
        out[i] = a[i]
    }
    for (i in 0..b.size) {
        out[a.size + i] = b[i]
    }
    return out
}

@Test
class DnsLatencyOptimizationTests {
    @TestCase
    func dohHttp1SingleChunkGluedHeaderAndBody() {
        let wire = makeSampleDnsWire(0)
        let head = "HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\nContent-Length: ${wire.size}\r\n\r\n".toArray()
        let combined = concatBytes(head, wire)
        let conn = ChunkedMockConn([combined])

        let (code, body, err) = readDoHHttp1Response(conn, "https://mock/dns-query")
        @Expect(err.isNone(), true)
        @Expect(code, 200)
        // 头与 body 粘连在同一 4KB 块内，仅需 1 次 Read 即可完整解出
        @Expect(conn.readCalls, 1)
        @Expect(body.size, wire.size)
        for (i in 0..wire.size) {
            @Expect(body[i], wire[i])
        }
    }

    @TestCase
    func dohHttp1FragmentedDelimiterAndSplitBody() {
        let wire = makeSampleDnsWire(0)
        let splitAt = wire.size / 2
        let bodyPart1 = wire[0..splitAt].toArray()
        let bodyPart2 = wire[splitAt..wire.size].toArray()

        // \r\n\r\n 故意被切在两个分片边界，且紧跟 body 前半段
        let c1 = "HTTP/1.1 200 OK\r\nContent-Length: ${wire.size}\r\n\r".toArray()
        let c2 = concatBytes("\n".toArray(), bodyPart1)
        let conn = ChunkedMockConn([c1, c2, bodyPart2])

        let (code, body, err) = readDoHHttp1Response(conn, "https://mock/dns-query")
        @Expect(err.isNone(), true)
        @Expect(code, 200)
        @Expect(body.size, wire.size)
        for (i in 0..wire.size) {
            @Expect(body[i], wire[i])
        }
    }

    @TestCase
    func dohHttp1ExactContentLengthTruncatesTrailingBytes() {
        let wire = makeSampleDnsWire(0)
        let head = "HTTP/1.1 200 OK\r\nContent-Length: ${wire.size}\r\n\r\n".toArray()
        let trailing = "EXTRA_IGNORED_BYTES".toArray()
        let combined = concatBytes(concatBytes(head, wire), trailing)
        let conn = ChunkedMockConn([combined])

        let (code, body, err) = readDoHHttp1Response(conn, "https://mock/dns-query")
        @Expect(err.isNone(), true)
        @Expect(code, 200)
        @Expect(body.size, wire.size)
        for (i in 0..wire.size) {
            @Expect(body[i], wire[i])
        }
    }

    @TestCase
    func dohHttp1ShortBodyReturnsError() {
        let wire = makeSampleDnsWire(0)
        let head = "HTTP/1.1 200 OK\r\nContent-Length: ${wire.size + 10}\r\n\r\n".toArray()
        let conn = ChunkedMockConn([concatBytes(head, wire)])

        let (_, _, err) = readDoHHttp1Response(conn, "https://mock/dns-query")
        @Expect(err.isSome(), true)
    }

    @TestCase
    func lookupIPSkipsAAAAWhenIPv6Disabled() {
        let mock = SlowAAAAMockClient(300)
        let r = Resolver(
            mainClients: [mock],
            cache: Config().newCache(),
            ipv6: false,
            ipv6TimeoutMs: 300,
        )
        let t0 = DateTime.now().toUnixTimeStamp().toMilliseconds()
        let (ips, err) = r.LookupIP(context.Background(), "skip-aaaa.example.com")
        let elapsedMs = DateTime.now().toUnixTimeStamp().toMilliseconds() - t0

        @Expect(err.isNone(), true)
        @Expect(ips.size, 1)
        @Expect(ips[0].toString(), "93.184.216.34")
        @Expect(mock.aCalls.load(), 1)
        // ipv6=false 必须完全跳过 AAAA 请求与超时等待
        @Expect(mock.aaaaCalls.load(), 0)
        @Expect(elapsedMs < 100, true)
    }

    @TestCase
    func resolveIPWithResolverSkipsAAAAWaitWhenIPv4Ready() {
        let prevDisableIPv6 = resolver.DisableIPv6
        resolver.DisableIPv6 = false
        try {
            let mock = SlowAAAAMockClient(300)
            let r = Resolver(
                mainClients: [mock],
                cache: Config().newCache(),
                ipv6: true,
                ipv6TimeoutMs: 300,
            )
            let t0 = DateTime.now().toUnixTimeStamp().toMilliseconds()
            let (ip, err) = resolver.ResolveIPWithResolver(context.Background(), "primary-v4.example.com", Some(r))
            let elapsedMs = DateTime.now().toUnixTimeStamp().toMilliseconds() - t0

            @Expect(err.isNone(), true)
            @Expect(ip.toString(), "93.184.216.34")
            // A 记录已返回，应立即放行而不等待 300ms AAAA 超时
            @Expect(elapsedMs < 150, true)
        } finally {
            resolver.DisableIPv6 = prevDisableIPv6
        }
    }
}
