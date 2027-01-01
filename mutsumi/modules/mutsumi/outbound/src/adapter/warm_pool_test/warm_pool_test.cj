package mutsumi_outbound.adapter.warm_pool_test

import std.collection.ArrayList
import std.sync.{Mutex, AtomicInt64}
import std.unittest.*
import std.unittest.testmacro.*
import std.time.DateTime
import std.convert.Parsable

import mutsumi_base.common.context
import mutsumi_base.common.net
import mutsumi_base.common.net.{NativeTcp, NativeTcpListener, UDPAddr}
import mutsumi_base.common.netip
import mutsumi_contract.constant
import mutsumi_core.component.tls
import mutsumi_proto.transport.trojan
import mutsumi_outbound.adapter.outbound.{WarmConnPool, WarmFirstWriteRetryConn,
    Trojan, TrojanOption, NewTrojan}

func warmTestNowMs(): Int64 {
    return DateTime.now().toUnixTimeStamp().toMilliseconds()
}

class StubWarmConn <: net.Conn {
    let tag: Int64
    var closed: Bool = false
    var writeCalls: Int64 = 0
    var failNextWrite: Bool = false
    let written: ArrayList<Byte> = ArrayList<Byte>()
    let port: UInt16

    init(tag: Int64, port!: UInt16 = 23456) {
        this.tag = tag
        this.port = port
    }

    public func Read(_: Array<Byte>, _: Int64, _: Int64): (Int64, Option<Exception>) {
        return (0, Some(Exception("stub eof")))
    }

    public func Write(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        writeCalls += 1
        if (failNextWrite) {
            failNextWrite = false
            return (0, Some(Exception("simulated broken pipe")))
        }
        for (i in offset..(offset + length)) {
            written.add(buffer[i])
        }
        return (length, None)
    }

    public func Close(): Unit {
        closed = true
    }

    public func LocalAddr(): net.Addr {
        return net.UDPAddr(netip.MustParseAddr("127.0.0.1"), port)
    }

    public func RemoteAddr(): net.Addr {
        return net.UDPAddr(netip.MustParseAddr("127.0.0.1"), port)
    }

    public func SetDeadline(_: Int64): Unit {}
    public func SetReadDeadline(_: Int64): Unit {}
    public func SetWriteDeadline(_: Int64): Unit {}
}

func warmTestCertPem(): String {
    let lines = [
        "-----BEGIN CERTIFICATE-----",
        "MIIC6DCCAdCgAwIBAgIUdem8n4VoviOikpKxTYWLubhtCMwwDQYJKoZIhvcNAQEL",
        "BQAwFDESMBAGA1UEAwwJbG9jYWxob3N0MB4XDTI2MTIyNDA2NDUyOFoXDTM2MTIy",
        "MTA2NDUyOFowFDESMBAGA1UEAwwJbG9jYWxob3N0MIIBIjANBgkqhkiG9w0BAQEF",
        "AAOCAQ8AMIIBCgKCAQEAiKfX/ZmQY+DeJBZfZjB6Vkc3z6u06UwoD3avhbduW7Au",
        "lxC5DnyxuyPfGOfzbowDVPlmnYXAmEWlnAItlD3pIHiNOEK6IzmavbyaCfQVjrmQ",
        "c4ZYOZnY/DYTQfdrodq8NzukBT01DwiLx0UpxBgoBe6HRL/u1Ui1lgsTe797moVJ",
        "pzTinUALMPKyqDckm5y6G5BA4ue2Dlx/4cdUTXod6Eygqe2+7SM1I5NvjBxacvyk",
        "no+ASKwpW4GWgzMVxaOJUVvItL8bWZZuyAEuFiSQM/ihxGQFbIB9AY/l5PBrNoiw",
        "Pya6lWY/Ia1deVjKExTkbyy/9Rox9D971QPtQaaP/QIDAQABozIwMDAdBgNVHQ4E",
        "FgQUO141WK2N/P/VDHDHzjm8sLviOxMwDwYDVR0TAQH/BAUwAwEB/zANBgkqhkiG",
        "9w0BAQsFAAOCAQEALNwOkPJvGSVaiopHePR7+D3jPEoiFr4IYokF+RMg9FmwyQEM",
        "4MkZn7/KRU34WQBG2g6kDU+fmctmve1QOHSGgMVvNgrNmdk/PNS6enehXXp1kqoY",
        "MrrRanJff5CozyQztVvFysRb1rv1I+1gZ9XYsBxDI8HoqR+XVFIwNSl6ua7aqikt",
        "Sk6YfkelvKqvjSeqA/Vs/l+oIy3oFjApBUYzgKD+tWxTqbE4ZO66l0ThaoXMDvHt",
        "5qQSI4e2Ck7ig2a984LLiAlcsspe1s0EBVP3+Qo/9o6Vilv1KynmNHfprozPWV1I",
        "k6/f696rFxXuVDJMiVJy8enBCJiDTLRoCZiJbA==",
        "-----END CERTIFICATE-----",
    ]
    var out = ""
    for (l in lines) { out += l + "\n" }
    return out
}

func warmTestKeyPem(): String {
    let lines = [
        "-----BEGIN PRIVATE KEY-----",
        "MIIEvAIBADANBgkqhkiG9w0BAQEFAASCBKYwggSiAgEAAoIBAQCIp9f9mZBj4N4k",
        "Fl9mMHpWRzfPq7TpTCgPdq+Ft25bsC6XELkOfLG7I98Y5/NujANU+WadhcCYRaWc",
        "Ai2UPekgeI04QrojOZq9vJoJ9BWOuZBzhlg5mdj8NhNB92uh2rw3O6QFPTUPCIvH",
        "RSnEGCgF7odEv+7VSLWWCxN7v3uahUmnNOKdQAsw8rKoNySbnLobkEDi57YOXH/h",
        "x1RNeh3oTKCp7b7tIzUjk2+MHFpy/KSej4BIrClbgZaDMxXFo4lRW8i0vxtZlm7I",
        "AS4WJJAz+KHEZAVsgH0Bj+Xk8Gs2iLA/JrqVZj8hrV15WMoTFORvLL/1GjH0P3vV",
        "A+1Bpo/9AgMBAAECggEACFjbkNjnMK6c1a6h06EHlqBhg0IX+hMbNFHvJ+IGhTu2",
        "UNG7mAFbrX8OrXEHlcZKyCSMFSLvxW1QT76d+vAq0/9WaEFtKLcn9vR09+wslUFL",
        "lpQ2FzNI8CORGruqm6I70meGcy/OqfUp7TlR3dw4NPU3ASb0cfCFGkiMFLLjcX1M",
        "CzbVO64Sc9tCqnwvnzwAx4si25YDt1qgtQuCeFrflMk5kNjeSFBhQirrvEbvOLSH",
        "WT5fSoAnrUsN3bYH1Tdr2EczuDm4/ZrxtGKeXKWztr0OrKmTB0ou5kxoB/eexoWL",
        "Sb8WKJLjKVeukawN0YCOYNT+ME84qBHdg8HVbyhxSQKBgQDAi01X5dxuNm/FK15L",
        "YhkQ1CmCHW7TSir09pNRBNatpubq/zugTYdxzdl3Gdh1Ocd8ZdT4hByHPqCFCvpP",
        "7KgLXh0D5SiZ8RtK63jawXep8yU58L2BXjsiejcl34aD+H7U7W7hyIBSwzmx3fjv",
        "Oxy48D8peN0vPSDDVh2B9xfTuQKBgQC1sU0asfn2pxW0KrTekdPaw1v0WmqOuOUX",
        "S6X2G58vPUeQ/Ie+dkEBy7GA0xYcs9KMCVvoYPovYhtlp4fUP1G5wK2yXv7oPcAI",
        "UKAA4Z0C3/4PmRksLiBK8R92DeNctJPMxe4P1JMaTuPNisgyRXSpta2ZN0HbZ4Fb",
        "95nJ4VRIZQKBgE7bfqTGPp5g6yvslCT5m1x6GDnzBgXBNZC4QCOJgMcEOUT7nZcM",
        "ybFBZpRR4IY6UMpRBoV1zh1R9/olQdlkCnsFY4rJ2vQZfF0VzZyCahkPvSpav7Jx",
        "PnTjaxy2zGfWaVOZnrUYIf5DeKixSZfpNN1FgAjjOGt1dKqr5U/qPDb5AoGAamod",
        "rrTuoffaTlt086aVXlttUABkyJKiGrLD0RD8er55XAGLv5GjIVob7Ee1e7oWZs5U",
        "dhXWckoTocYtV7J+Oz0OfpoE0iDYiAYwsFNzkmt+ccRJagbaAwqWUp5vu6xHpHeI",
        "ptzqC06JPak697aWTY+KzWH/wHEu4p5yBDtlEcECgYAViQXVZBJol40oMyAF02Xw",
        "8MXQefN2MGXqULbtCIepRTYK9K8h1ZaaznHXBlPSmqALxEk/BIKgkSK9G8pc7MFD",
        "uvcafanu1NGlF8ODLiKQlCaplmPpxQeZeRcH4g1owcsrlZPE7ScCxA/lQO5QM3Fj",
        "oX7GZeYS6uk7MN6a8o1dLQ==",
        "-----END PRIVATE KEY-----",
    ]
    var out = ""
    for (l in lines) { out += l + "\n" }
    return out
}

class CountingTcpDialer <: constant.Dialer {
    let dials = AtomicInt64(0)

    public func DialContext(_: context.Context, _: String, address: String): net.Conn {
        dials.fetchAdd(1)
        let hp = net.SplitHostPort(address)
        let port = UInt16.parse(hp.Port)
        let (opt, err) = NativeTcp.Dial(netip.MustParseAddr(hp.Host), port, 5000, "", 0)
        if (err.isSome()) {
            throw err.getOrThrow()
        }
        return opt.getOrThrow()
    }

    public func ListenPacket(_: context.Context, _: String, _: String, _: netip.AddrPort): net.PacketConn {
        throw Exception("not supported")
    }
}

func readExactWarm(c: net.Conn, n: Int64): Option<Array<Byte>> {
    let out = Array<Byte>(n, repeat: 0)
    var got: Int64 = 0
    while (got < n) {
        let (rn, rerr) = c.Read(out, got, n - got)
        if (rerr.isSome() || rn <= 0) {
            return None
        }
        got += rn
    }
    return Some(out)
}

class WarmTrojanTestServer {
    let ln: NativeTcpListener
    let port: UInt16
    private let mu: Mutex = Mutex()
    private let raws: ArrayList<net.Conn> = ArrayList<net.Conn>()
    private let expectedHeader: Array<Byte>
    private let scfg: tls.TLSConfig

    init() {
        let (lnOpt, lerr) = NativeTcp.Listen(netip.MustParseAddr("127.0.0.1"), UInt16(0), true, "", 0, 64)
        if (lerr.isSome()) {
            throw lerr.getOrThrow()
        }
        ln = lnOpt.getOrThrow()
        match (ln.Addr()) {
            case ua: UDPAddr => port = ua.Port
            case _ => throw Exception("no port")
        }
        let socks: Array<Byte> = [UInt8(1), UInt8(127), UInt8(0), UInt8(0), UInt8(1), UInt8(1), UInt8(187)]
        expectedHeader = trojan.BuildHeader(trojan.Key("c55-warm-pass"), trojan.CommandTCP, socks)
        scfg = tls.TLSConfig()
        scfg.CertificatePem = warmTestCertPem()
        scfg.KeyPem = warmTestKeyPem()
        scfg.NextProtos = ArrayList<String>(["http/1.1"])
        spawn { this.acceptLoop() }
    }

    private func acceptLoop(): Unit {
        while (true) {
            let accepted = try {
                ln.Accept()
            } catch (_: Exception) {
                break
            }
            mu.lock()
            raws.add(accepted)
            mu.unlock()
            spawn { this.serveOne(accepted) }
        }
    }

    private func serveOne(raw: net.Conn): Unit {
        raw.SetDeadline(warmTestNowMs() + 20000)
        let (tcOpt, terr) = tls.Server(raw, scfg)
        if (terr.isSome()) {
            raw.Close()
            return
        }
        let tc = tcOpt.getOrThrow()
        let hdrOpt = readExactWarm(tc, Int64(expectedHeader.size))
        if (hdrOpt.isNone()) {
            tc.Close()
            return
        }
        let hdr = hdrOpt.getOrThrow()
        for (i in 0..expectedHeader.size) {
            if (hdr[i] != expectedHeader[i]) {
                tc.Close()
                return
            }
        }
        let buf = Array<Byte>(16384, repeat: 0)
        while (true) {
            let (rn, rerr) = tc.Read(buf, 0, buf.size)
            if (rerr.isSome() || rn <= 0) {
                break
            }
            let (wn, werr) = tc.Write(buf, 0, rn)
            if (werr.isSome() || wn != rn) {
                break
            }
        }
        tc.Close()
    }

    // 直接关闭底层 TCP（不走 TLS close_notify），模拟对端断空闲连接/宕机。
    public func closeOpenRaw(): Unit {
        mu.lock()
        for (c in raws) {
            c.Close()
        }
        raws.clear()
        mu.unlock()
    }

    public func stop(): Unit {
        closeOpenRaw()
        ln.Close()
    }
}

func makeWarmMetadata(): constant.Metadata {
    let m = constant.Metadata()
    m.NetWork = constant.NetWork.TCP
    m.DstIP = netip.MustParseAddr("127.0.0.1")
    m.DstPort = UInt16(443)
    return m
}

func newWarmTrojan(port: UInt16, cd: CountingTcpDialer): Trojan {
    let opt = TrojanOption()
    opt.Name = "c55-trojan-warm"
    opt.Server = "127.0.0.1"
    opt.Port = Int64(port)
    opt.Password = "c55-warm-pass"
    opt.SNI = "localhost"
    opt.SkipCertVerify = true
    opt.Network = "tcp"
    opt.Basic.DialerForAPI = Some(cd)
    let (p, err) = NewTrojan(opt)
    if (err.isSome()) {
        throw err.getOrThrow()
    }
    return p
}

@Test
class C55WarmPoolTests {
    @TestCase
    func poolReusesCleanConnTwiceWithOneBuildAndEvictsAndCloses() {
        let pool = WarmConnPool(maxIdle: 2, idleTtlMs: 20000)
        let built = ArrayList<StubWarmConn>()
        let c1 = StubWarmConn(1)
        built.add(c1)
        pool.put(c1)
        @Assert(pool.size() == 1)
        let t1 = pool.take()
        @Assert(t1.isSome())
        @Assert((t1.getOrThrow() as StubWarmConn).getOrThrow().tag == 1)
        @Assert(pool.size() == 0)
        pool.put(t1.getOrThrow())
        let t2 = pool.take()
        @Assert(t2.isSome())
        @Assert((t2.getOrThrow() as StubWarmConn).getOrThrow().tag == 1)
        @Assert(built.size == 1)
        pool.put(t2.getOrThrow())

        let c2 = StubWarmConn(2)
        let c3 = StubWarmConn(3)
        pool.put(c2)
        pool.put(c3)
        // 容量 2 挤掉最老（c1），c1 被关闭
        @Assert(c1.closed)
        @Assert(pool.size() == 2)
        pool.clear()
        @Assert(pool.size() == 0)
        @Assert(c2.closed && c3.closed)
        // clear 后仍可继续 put
        pool.put(c1)
        @Assert(pool.size() == 1)
        pool.closePool()
        @Assert(pool.isClosed() && pool.size() == 0 && c1.closed)
        let c4 = StubWarmConn(4)
        pool.put(c4)
        @Assert(c4.closed)
        @Assert(pool.take().isNone())
    }

    @TestCase
    func poolExpiresIdleByTtlLazily() {
        let pool = WarmConnPool(maxIdle: 2, idleTtlMs: 60)
        let a = StubWarmConn(10)
        pool.put(a)
        sleep(Duration.millisecond * 140)
        @Assert(pool.size() == 0)
        @Assert(a.closed)
        let b = StubWarmConn(11)
        pool.put(b)
        sleep(Duration.millisecond * 140)
        @Assert(pool.take().isNone())
        @Assert(b.closed)
    }

    @TestCase
    func trojanAdapterPrewarmHitSkipsTcpConnectAndCloseResetClearPool() {
        let srv = WarmTrojanTestServer()
        let cd = CountingTcpDialer()
        let p = newWarmTrojan(srv.port, cd)
        try {
            p.Prewarm()
            @Assert(p.WarmPoolIdleSize() == 1)
            @Assert(cd.dials.load() == 1)

            let c1 = p.DialContext(context.Background(), makeWarmMetadata())
            @Assert(p.WarmPoolIdleSize() == 0)
            c1.SetDeadline(warmTestNowMs() + 8000)
            let msg1 = "hello-c55-warm-hit".toArray()
            let (wn1, we1) = c1.Write(msg1, 0, msg1.size)
            @Assert(we1.isNone() && wn1 == msg1.size)
            let echo1 = readExactWarm(c1, msg1.size)
            @Assert(echo1.isSome())
            for (i in 0..msg1.size) {
                @Assert(echo1.getOrThrow()[i] == msg1[i])
            }
            // 池命中没有触发新的 TCP 建连（复用了预热的那条 TLS）
            @Assert(cd.dials.load() == 1)
            c1.Close()

            p.Prewarm()
            p.Prewarm()
            @Assert(p.WarmPoolIdleSize() <= 2)
            p.ResetSession()
            @Assert(p.WarmPoolIdleSize() == 0)
            // ResetSession 后池未关闭，仍可使用节点
            let c2 = p.DialContext(context.Background(), makeWarmMetadata())
            c2.SetDeadline(warmTestNowMs() + 8000)
            let msg2 = "after-reset".toArray()
            let (wn2, we2) = c2.Write(msg2, 0, msg2.size)
            @Assert(we2.isNone() && wn2 == msg2.size)
            @Assert(readExactWarm(c2, msg2.size).isSome())
            c2.Close()

            p.Prewarm()
            @Assert(p.WarmPoolIdleSize() >= 1)
            p.Close()
            @Assert(p.WarmPoolIdleSize() == 0)
            p.Prewarm()
            @Assert(p.WarmPoolIdleSize() == 0)
        } finally {
            p.Close()
            srv.stop()
        }
    }

    @TestCase
    func trojanAdapterDropsServerClosedIdleConnAndFallsBackToFreshDial() {
        let srv = WarmTrojanTestServer()
        let cd = CountingTcpDialer()
        let p = newWarmTrojan(srv.port, cd)
        try {
            p.Prewarm()
            @Assert(p.WarmPoolIdleSize() == 1)
            srv.closeOpenRaw()
            sleep(Duration.millisecond * 200)
            let c = p.DialContext(context.Background(), makeWarmMetadata())
            c.SetDeadline(warmTestNowMs() + 8000)
            let msg = "fallback-after-server-drop".toArray()
            let (wn, werr) = c.Write(msg, 0, msg.size)
            @Assert(werr.isNone() && wn == msg.size)
            let echo = readExactWarm(c, msg.size)
            @Assert(echo.isSome())
            for (i in 0..msg.size) {
                @Assert(echo.getOrThrow()[i] == msg[i])
            }
            @Assert(cd.dials.load() >= 2)
            c.Close()
        } finally {
            p.Close()
            srv.stop()
        }
    }

    @TestCase
    func firstWriteRetryRebuildsOnceAndReplaysExactPayload() {
        let bad = StubWarmConn(20)
        bad.failNextWrite = true
        let fresh = StubWarmConn(21)
        let rebuilds = AtomicInt64(0)
        let w = WarmFirstWriteRetryConn(bad, {
            => rebuilds.fetchAdd(1)
                return (Some(fresh), None)
        })
        let payload = Array<Byte>(4096, { i => UInt8(i % 251) })
        let (n1, e1) = w.Write(payload, 0, payload.size)
        @Assert(e1.isNone() && n1 == payload.size)
        @Assert(rebuilds.load() == 1)
        @Assert(bad.closed)
        @Assert(fresh.written.size == payload.size)
        for (i in 0..payload.size) {
            @Assert(fresh.written[i] == payload[i])
        }
        // 第二次写直接走新连接，不再重建
        let (n2, e2) = w.Write(payload, 0, 128)
        @Assert(e2.isNone() && n2 == 128)
        @Assert(rebuilds.load() == 1)
        w.Close()
        w.Close()
        @Assert(fresh.closed)
    }
}
