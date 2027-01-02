package mutsumi_inbound.listener.http

import std.collection.ArrayList
import std.convert.*
import std.sync.{AtomicBool, Mutex}
import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.buf
import mutsumi_base.common.net
import mutsumi_base.common.netip
import mutsumi_base.common.pool.RawSlab
import mutsumi_contract.constant
import mutsumi_core.component.nat
import mutsumi_core.tunnel.statistic
import mutsumi_inbound.adapter.inbound

func testDeadlineMs(): Int64 {
    return DateTime.now().toUnixTimeStamp().toMilliseconds() + 10000
}

func testWriteAll(conn: net.Conn, data: Array<Byte>, len: Int64): Bool {
    var off: Int64 = 0
    while (off < len) {
        let (wn, e) = conn.Write(data, off, len - off)
        if (e.isSome() || wn <= 0) {
            return false
        }
        off += wn
    }
    return true
}

func testReadExact(conn: net.Conn, want: Int64): Array<Byte> {
    let out = Array<Byte>(want, repeat: 0)
    var got: Int64 = 0
    while (got < want) {
        let (rn, e) = conn.Read(out, got, want - got)
        if (e.isSome() || rn <= 0) {
            throw Exception("http test: short read ${got}/${want}")
        }
        got += rn
    }
    return out
}

func testBytesEqual(a: Array<Byte>, b: Array<Byte>): Bool {
    if (a.size != b.size) {
        return false
    }
    for (i in 0..a.size) {
        if (a[i] != b[i]) {
            return false
        }
    }
    return true
}

func testFindSeqFrom(b: Array<Byte>, pat: Array<Byte>, from: Int64): Int64 {
    if (pat.size == 0 || b.size < pat.size) {
        return -1
    }
    var i = if (from < 0) { 0 } else { from }
    while (i + pat.size <= b.size) {
        var ok = true
        for (j in 0..pat.size) {
            if (b[i + j] != pat[j]) {
                ok = false
                break
            }
        }
        if (ok) {
            return i
        }
        i += 1
    }
    return -1
}

func testFindSeq(b: Array<Byte>, pat: Array<Byte>): Int64 {
    return testFindSeqFrom(b, pat, 0)
}

func testAppendRead(c: net.Conn, buf: ArrayList<Byte>, tmp: Array<Byte>): Bool {
    let (n, e) = c.Read(tmp, 0, tmp.size)
    if (n > 0) {
        for (i in 0..n) {
            buf.add(tmp[i])
        }
    }
    if (e.isSome()) {
        return false
    }
    return n > 0
}

// testReadBackendRequest：读到完整 HTTP 请求（头 + Content-Length/chunked body）。
func testReadBackendRequest(c: net.Conn): Array<Byte> {
    let buf = ArrayList<Byte>()
    let tmp = Array<Byte>(4096, repeat: 0)
    let delim = "\r\n\r\n".toArray()
    var headerEnd: Int64 = -1
    while (true) {
        let pos = testFindSeq(buf.toArray(), delim)
        if (pos >= 0) {
            headerEnd = pos + 4
            break
        }
        if (!testAppendRead(c, buf, tmp)) {
            throw Exception("http test: bad request header")
        }
    }
    let headText = String.fromUtf8(buf.toArray()[0..headerEnd])
    var contentLen: Int64 = -1
    var chunked = false
    for (line in headText.split("\r\n")) {
        let ciOpt = line.indexOf(":")
        if (let Some(ci) <- ciOpt) {
            let name = line[0..ci].trimAscii().toAsciiLower()
            let value = line[(ci + 1)..line.size].trimAscii()
            if (name == "content-length") {
                contentLen = try {
                    Int64.parse(value)
                } catch (_: Exception) {
                    -1
                }
            } else if (name == "transfer-encoding" && value.toAsciiLower().contains("chunked")) {
                chunked = true
            }
        }
    }
    if (chunked) {
        let term = "\r\n0\r\n\r\n".toArray()
        while (true) {
            let arr = buf.toArray()
            let from = if (headerEnd >= 2) { headerEnd - 2 } else { 0 }
            let pos = testFindSeqFrom(arr, term, from)
            if (pos >= 0) {
                return arr[0..(pos + term.size)]
            }
            if (!testAppendRead(c, buf, tmp)) {
                throw Exception("http test: bad chunked request")
            }
        }
    }
    let need = headerEnd + (if (contentLen > 0) { contentLen } else { 0 })
    while (buf.size < need) {
        if (!testAppendRead(c, buf, tmp)) {
            throw Exception("http test: short request body")
        }
    }
    return buf.toArray()[0..need]
}

class HttpTestConn <: constant.Conn & net.SlabConn {
    private let inner: net.NativeTcpConn
    private let chainV: constant.Chain = constant.Chain()
    private let pdChainV: constant.Chain = constant.Chain()

    init(inner: net.NativeTcpConn) {
        this.inner = inner
    }

    public func Read(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        return inner.Read(buffer, offset, length)
    }

    public func Write(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        return inner.Write(buffer, offset, length)
    }

    public func Close(): Unit {
        inner.Close()
    }

    public func LocalAddr(): net.Addr {
        return inner.LocalAddr()
    }

    public func RemoteAddr(): net.Addr {
        return inner.RemoteAddr()
    }

    public func SetDeadline(t: Int64): Unit {
        inner.SetDeadline(t)
    }

    public func SetReadDeadline(t: Int64): Unit {
        inner.SetReadDeadline(t)
    }

    public func SetWriteDeadline(t: Int64): Unit {
        inner.SetWriteDeadline(t)
    }

    public func Chains(): constant.Chain {
        return chainV
    }

    public func ProviderChains(): constant.Chain {
        return pdChainV
    }

    public func AppendToChains(_: constant.ProxyAdapter): Unit {}

    public func RemoteDestination(): String {
        return inner.RemoteAddr().toString()
    }

    public func ReaderReplaceable(): Bool {
        return true
    }

    public func WriterReplaceable(): Bool {
        return true
    }

    public func ReadBuffer(buffer: buf.Buffer): Option<Exception> {
        let (_, err) = buffer.ReadOnceFrom(inner)
        return err
    }

    public func WriteBuffer(buffer: buf.Buffer): Option<Exception> {
        let (_, err) = buffer.WriteTo(inner)
        return err
    }

    public func Upstream(): Any {
        return inner
    }

    public func ReadSlab(slab: RawSlab): (Int64, Option<Exception>) {
        return inner.ReadSlab(slab)
    }

    public func WriteSlab(slab: RawSlab, length: Int64): Option<Exception> {
        return inner.WriteSlab(slab, length)
    }

    public func PendingSlab(_: RawSlab): (Int64, Option<Exception>) {
        return (0, None)
    }

    public func OnSpliced(_: Int64, _: Bool): Unit {}

    public func NativePeer(): Option<net.NativeTcpConn> {
        return Some(inner)
    }
}

class HttpTestDialer <: constant.Tunnel & constant.PlainHTTPDialer {
    private let backendPort: UInt16
    private let manager: statistic.Manager = statistic.Manager()
    private let mu: Mutex = Mutex()
    private let trackers: ArrayList<statistic.TCPTracker> = ArrayList<statistic.TCPTracker>()
    private var dialCount: Int64 = 0

    init(backendPort: UInt16) {
        this.backendPort = backendPort
    }

    public func HandleTCPConn(_: net.Conn, _: constant.Metadata): Unit {
        throw Exception("http test: HandleTCPConn unused")
    }

    public func HandleUDPPacket(_: constant.UDPPacket, _: constant.Metadata): Unit {
        throw Exception("http test: HandleUDPPacket unused")
    }

    public func NatTable(): constant.NatTableT {
        return nat.Table()
    }

    public func DialPlainHTTP(_: net.Conn, _: constant.Metadata): (Option<net.Conn>, Option<Exception>) {
        let (opt, err) = net.NativeTcp.Dial(netip.MustParseAddr("127.0.0.1"), backendPort, 5000, "", 0)
        if (err.isSome() || opt.isNone()) {
            return (None, if (err.isSome()) { err } else { Some(Exception("http test: dial failed")) })
        }
        let wrap = HttpTestConn(opt.getOrThrow())
        let tr = statistic.NewTCPTracker(wrap, manager, constant.Metadata(), None, 0, 0, false)
        mu.lock()
        dialCount += 1
        trackers.add(tr)
        mu.unlock()
        return (Some(tr), None)
    }

    public func Dials(): Int64 {
        mu.lock()
        let n = dialCount
        mu.unlock()
        return n
    }

    public func SnapshotAndClose(): (Int64, Int64, Int64) {
        let arr = ArrayList<statistic.TCPTracker>()
        mu.lock()
        for (t in trackers) {
            arr.add(t)
        }
        mu.unlock()
        var up: Int64 = 0
        var down: Int64 = 0
        for (t in arr) {
            t.Close()
            up += t.Info().UploadTotal.load()
            down += t.Info().DownloadTotal.load()
        }
        return (Int64(arr.size), up, down)
    }
}

func testListenerPort(ln: net.NativeTcpListener): UInt16 {
    match (ln.Addr()) {
        case ua: net.UDPAddr => return ua.Port
        case _ => throw Exception("http test: unexpected listener addr")
    }
}

class HttpTestRig {
    let responses: Array<Array<Byte>>
    let backendLn: net.NativeTcpListener
    let backendPort: UInt16
    let proxyLn: net.NativeTcpListener
    let proxyPort: UInt16
    let dialer: HttpTestDialer
    let mu: Mutex = Mutex()
    let reqLens: ArrayList<Int64> = ArrayList<Int64>()
    let respLens: ArrayList<Int64> = ArrayList<Int64>()
    let rawReqs: ArrayList<Array<Byte>> = ArrayList<Array<Byte>>()
    var responseIdx: Int64 = 0

    init(responses: Array<Array<Byte>>) {
        this.responses = responses
        let (blnOpt, be) = net.NativeTcp.Listen(netip.MustParseAddr("127.0.0.1"), UInt16(0), true, "", 0, 16)
        if (be.isSome() || blnOpt.isNone()) {
            throw Exception("http test: backend listen failed")
        }
        this.backendLn = blnOpt.getOrThrow()
        this.backendPort = testListenerPort(this.backendLn)
        this.dialer = HttpTestDialer(this.backendPort)
        let (plnOpt, pe) = net.NativeTcp.Listen(netip.MustParseAddr("127.0.0.1"), UInt16(0), true, "", 0, 16)
        if (pe.isSome() || plnOpt.isNone()) {
            this.backendLn.Close()
            throw Exception("http test: proxy listen failed")
        }
        this.proxyLn = plnOpt.getOrThrow()
        this.proxyPort = testListenerPort(this.proxyLn)
    }

    func TakeResponse(): Array<Byte> {
        mu.lock()
        let idx = responseIdx
        responseIdx += 1
        mu.unlock()
        if (idx >= 0 && idx < responses.size) {
            return responses[idx]
        }
        return "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n".toArray()
    }

    func HandleBackendConn(c: net.Conn): Unit {
        try {
            try {
                c.SetDeadline(testDeadlineMs())
                let req = testReadBackendRequest(c)
                let resp = TakeResponse()
                mu.lock()
                rawReqs.add(req)
                reqLens.add(Int64(req.size))
                respLens.add(Int64(resp.size))
                mu.unlock()
                let _ = testWriteAll(c, resp, Int64(resp.size))
            } catch (_: Exception) {
                let _ = 1
            }
        } finally {
            c.Close()
        }
    }

    func StartBackend(stop: AtomicBool): Unit {
        while (!stop.load()) {
            try {
                let c = backendLn.Accept()
                spawn {
                    HandleBackendConn(c)
                }
            } catch (_: Exception) {
                break
            }
        }
    }

    func StartProxy(stop: AtomicBool): Unit {
        while (!stop.load()) {
            try {
                let c = proxyLn.Accept()
                let dl = dialer
                spawn {
                    HandleConn(c, dl, None, Array<inbound.Addition>())
                }
            } catch (_: Exception) {
                break
            }
        }
    }

    func BackendLens(): (Int64, Int64) {
        mu.lock()
        var rq: Int64 = 0
        for (v in reqLens) {
            rq += v
        }
        var rs: Int64 = 0
        for (v in respLens) {
            rs += v
        }
        mu.unlock()
        return (rq, rs)
    }

    func RequestContains(idx: Int64, needle: String): Bool {
        mu.lock()
        let n = rawReqs.size
        var raw = Array<Byte>(0, repeat: 0)
        if (idx >= 0 && idx < n) {
            raw = rawReqs[idx]
        }
        mu.unlock()
        if (raw.size == 0) {
            return false
        }
        return String.fromUtf8(raw).contains(needle)
    }

    func DialClient(): net.NativeTcpConn {
        let (opt, err) = net.NativeTcp.Dial(netip.MustParseAddr("127.0.0.1"), proxyPort, 5000, "", 0)
        if (err.isSome() || opt.isNone()) {
            throw Exception("http test: dial proxy failed")
        }
        return opt.getOrThrow()
    }

    func Stop(): Unit {
        proxyLn.Close()
        backendLn.Close()
    }
}

@Test
class HttpPlainRelayTests {
    @TestCase
    func keepAliveConsecutiveRequestsReuseClientConnection() {
        let resp1 = "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello".toArray()
        let resp2 = "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nworld".toArray()
        let rig = HttpTestRig([resp1, resp2])
        let stop = AtomicBool(false)
        spawn { rig.StartBackend(stop) }
        spawn { rig.StartProxy(stop) }
        let client = rig.DialClient()
        try {
            client.SetDeadline(testDeadlineMs())
            let req1 = "GET http://example.test/one HTTP/1.1\r\nHost: example.test\r\nProxy-Connection: keep-alive\r\n\r\n".toArray()
            @Assert(testWriteAll(client, req1, Int64(req1.size)))
            let got1 = testReadExact(client, Int64(resp1.size))
            @Assert(testBytesEqual(got1, resp1))
            let req2 = "GET http://example.test/two HTTP/1.1\r\nHost: example.test\r\nProxy-Connection: keep-alive\r\n\r\n".toArray()
            @Assert(testWriteAll(client, req2, Int64(req2.size)))
            let got2 = testReadExact(client, Int64(resp2.size))
            @Assert(testBytesEqual(got2, resp2))
            sleep(Duration.millisecond * 30)
            @Assert(rig.dialer.Dials() == 2)
            let (reqSum, respSum) = rig.BackendLens()
            @Assert(reqSum > 0 && respSum == Int64(resp1.size + resp2.size))
            let (cnt, up, down) = rig.dialer.SnapshotAndClose()
            @Assert(cnt == 2)
            @Assert(up == reqSum)
            @Assert(down == respSum)
        } finally {
            client.Close()
            stop.store(true)
            rig.Stop()
        }
    }

    @TestCase
    func contentLengthRequestAndResponseExactRelay() {
        let respBody = "response-12B"
        let resp = ("HTTP/1.1 200 OK\r\nContent-Length: 12\r\n\r\n" + respBody).toArray()
        let reqText = "POST http://example.test/post HTTP/1.1\r\nHost: example.test\r\nProxy-Connection: keep-alive\r\nContent-Length: 11\r\n\r\nhello=world"
        let req = reqText.toArray()
        let rig = HttpTestRig([resp])
        let stop = AtomicBool(false)
        spawn { rig.StartBackend(stop) }
        spawn { rig.StartProxy(stop) }
        let client = rig.DialClient()
        try {
            client.SetDeadline(testDeadlineMs())
            @Assert(testWriteAll(client, req, Int64(req.size)))
            let got = testReadExact(client, Int64(resp.size))
            @Assert(testBytesEqual(got, resp))
            sleep(Duration.millisecond * 30)
            @Assert(rig.RequestContains(0, "hello=world"))
            let (reqSum, respSum) = rig.BackendLens()
            @Assert(reqSum > 0 && respSum == Int64(resp.size))
            let (cnt, up, down) = rig.dialer.SnapshotAndClose()
            @Assert(cnt == 1)
            @Assert(up == reqSum)
            @Assert(down == respSum)
        } finally {
            client.Close()
            stop.store(true)
            rig.Stop()
        }
    }

    @TestCase
    func chunkedRequestAndResponseRelay() {
        let resp = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n4\r\ndefg\r\n0\r\n\r\n".toArray()
        let reqText = "POST http://example.test/chunk HTTP/1.1\r\nHost: example.test\r\nProxy-Connection: keep-alive\r\nTransfer-Encoding: chunked\r\n\r\n4\r\nWiki\r\n5\r\npedia\r\n0\r\n\r\n"
        let req = reqText.toArray()
        let rig = HttpTestRig([resp])
        let stop = AtomicBool(false)
        spawn { rig.StartBackend(stop) }
        spawn { rig.StartProxy(stop) }
        let client = rig.DialClient()
        try {
            client.SetDeadline(testDeadlineMs())
            @Assert(testWriteAll(client, req, Int64(req.size)))
            let got = testReadExact(client, Int64(resp.size))
            @Assert(testBytesEqual(got, resp))
            sleep(Duration.millisecond * 30)
            @Assert(rig.RequestContains(0, "Wiki"))
            @Assert(rig.RequestContains(0, "pedia"))
            let (reqSum, respSum) = rig.BackendLens()
            @Assert(reqSum > 0 && respSum == Int64(resp.size))
            let (cnt, up, down) = rig.dialer.SnapshotAndClose()
            @Assert(cnt == 1)
            @Assert(up == reqSum)
            @Assert(down == respSum)
        } finally {
            client.Close()
            stop.store(true)
            rig.Stop()
        }
    }

    @TestCase
    func largeFlowRelayAndStatisticAccounting() {
        let bodySize: Int64 = 1024 * 1024
        let head = "HTTP/1.1 200 OK\r\nContent-Length: 1048576\r\nConnection: close\r\n\r\n".toArray()
        let resp = Array<Byte>(Int64(head.size) + bodySize, repeat: 0)
        for (i in 0..head.size) {
            resp[i] = head[i]
        }
        for (i in 0..bodySize) {
            resp[Int64(head.size) + i] = UInt8((i * 13 + 7) % 251)
        }
        let reqText = "GET http://example.test/large HTTP/1.1\r\nHost: example.test\r\nProxy-Connection: keep-alive\r\n\r\n"
        let req = reqText.toArray()
        let rig = HttpTestRig([resp])
        let stop = AtomicBool(false)
        spawn { rig.StartBackend(stop) }
        spawn { rig.StartProxy(stop) }
        let client = rig.DialClient()
        try {
            client.SetDeadline(testDeadlineMs())
            @Assert(testWriteAll(client, req, Int64(req.size)))
            let got = testReadExact(client, Int64(resp.size))
            @Assert(testBytesEqual(got, resp))
            sleep(Duration.millisecond * 50)
            let (reqSum, respSum) = rig.BackendLens()
            @Assert(reqSum > 0 && respSum == Int64(resp.size))
            let (cnt, up, down) = rig.dialer.SnapshotAndClose()
            @Assert(cnt == 1)
            @Assert(up == reqSum)
            @Assert(down == respSum)
        } finally {
            client.Close()
            stop.store(true)
            rig.Stop()
        }
    }
}
