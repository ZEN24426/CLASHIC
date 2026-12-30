package mutsumi_proto.transport.xhttp

import std.collection.ArrayList
import std.convert.*
import std.sync.{AtomicBool, Condition, Mutex}
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.net.{Conn, NativeTcp, NativeTcpListener, UDPAddr}
import mutsumi_base.common.netip
import mutsumi_core.component.http2
import mutsumi_core.component.tls

func loopbackTestCertPem(): String {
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

func loopbackTestKeyPem(): String {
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

func listenLoopbackTcp(): (NativeTcpListener, UInt16) {
    let (lnOpt, lerr) = NativeTcp.Listen(netip.MustParseAddr("127.0.0.1"), UInt16(0), true, "", 0, 32)
    if (lerr.isSome()) {
        throw lerr.getOrThrow()
    }
    let ln = lnOpt.getOrThrow()
    let port = match (ln.Addr()) {
        case ua: UDPAddr => ua.Port
        case _ => throw Exception("xhttp loopback: listener returned unexpected Addr type")
    }
    return (ln, port)
}

func dialLoopbackTcp(port: UInt16): Conn {
    let (cOpt, derr) = NativeTcp.Dial(netip.MustParseAddr("127.0.0.1"), port, 5000, "", 0)
    if (derr.isSome()) {
        throw derr.getOrThrow()
    }
    return cOpt.getOrThrow()
}

func readAllAvailable(st: Conn): Array<Byte> {
    let out = ArrayList<Byte>()
    let buf = Array<Byte>(1024, repeat: 0)
    while (true) {
        let (n, err) = st.Read(buf, 0, buf.size)
        if (n > 0) {
            var i: Int64 = 0
            while (i < n) {
                out.add(buf[i])
                i += 1
            }
        }
        if (err.isSome()) { break }
    }
    return out.toArray()
}

func readExactBytes(c: Conn, count: Int64): (Array<Byte>, Option<Exception>) {
    let out = Array<Byte>(count, repeat: 0)
    var off: Int64 = 0
    while (off < count) {
        let (n, err) = c.Read(out, off, count - off)
        if (n > 0) { off += n }
        if (err.isSome()) {
            if (off == count) { return (out, None) }
            return (out, err)
        }
    }
    return (out, None)
}

class PacketUpCapture {
    let mu = Mutex()
    let cid: Condition
    var sawGet = false
    var getPath = ""
    var getHeaderVal = ""
    var getPadLen: Int64 = 0
    var postSeqs = ArrayList<Int64>()
    var postSizes = ArrayList<Int64>()
    var reassembled = ArrayList<Byte>()

    init() {
        mu.lock()
        cid = mu.condition()
        mu.unlock()
    }
}

@Test
public class XhttpLoopbackTests {
    @TestCase
    public func testXhttpStreamOnePlainAndTlsH2AlpnEcho() {
        // 1. Plaintext HTTP/2 stream-one echo + custom headers + x-padding
        let (ln1, port1) = listenLoopbackTcp()
        let authMu = Mutex()
        let capAuthority = ArrayList<String>()
        let capCustom = ArrayList<String>()
        let capPadLen = ArrayList<Int64>()

        spawn {
            let conn = ln1.Accept()
            let (srvOpt, _) = http2.NewH2ServerEx(conn, { info, st =>
                let s = (st as http2.ServerStream).getOrThrow()
                authMu.lock()
                capAuthority.add(info.authority)
                capCustom.add(info.headers.get("x-test-token") ?? "")
                capPadLen.add((info.headers.get("x-padding") ?? "").size)
                authMu.unlock()
                s.SendStatus(200)
                let buf = Array<Byte>(1024, repeat: 0)
                while (true) {
                    let (n, err) = s.Read(buf, 0, buf.size)
                    if (n > 0) { let _ = s.Write(buf, 0, n) }
                    if (err.isSome()) { break }
                }
                s.Close()
            })
            let _ = srvOpt
        }

        let c1 = dialLoopbackTcp(port1)
        let cfg1 = XhttpConfig()
        cfg1.Host = "cdn.loopback.test"
        cfg1.Path = "/xhttp/echo"
        cfg1.Mode = "stream-one"
        cfg1.Scheme = "http"
        cfg1.XPaddingBytes = "24-48"
        cfg1.Headers.add(("X-Test-Token", "tok-123"))
        let (xc1Opt, xe1) = StreamXhttpConn(c1, cfg1)
        @Assert(xe1.isNone(), true)
        let xc1 = xc1Opt.getOrThrow()
        let msg = "hello-xhttp-stream-one-full-duplex".toArray()
        let (wn1, we1) = xc1.Write(msg, 0, msg.size)
        @Assert(we1.isNone(), true)
        @Assert(wn1, msg.size)
        let (got1, re1) = readExactBytes(xc1, msg.size)
        @Assert(re1.isNone(), true)
        @Assert(String.fromUtf8(got1), "hello-xhttp-stream-one-full-duplex")
        xc1.Close()
        ln1.Close()

        authMu.lock()
        @Assert(capAuthority[0], "cdn.loopback.test")
        @Assert(capCustom[0], "tok-123")
        @Assert(capPadLen[0] >= 24 && capPadLen[0] <= 48, true)
        authMu.unlock()

        // 2. Self-signed TLS + ALPN h2 stream-one echo
        let (ln2, port2) = listenLoopbackTcp()
        let serverNegAlpn = ArrayList<String>()
        spawn {
            let raw = ln2.Accept()
            let tcfg = tls.TLSConfig()
            tcfg.CertificatePem = loopbackTestCertPem()
            tcfg.KeyPem = loopbackTestKeyPem()
            tcfg.NextProtos.add("h2")
            tcfg.DisableSessionTickets = true
            let (tsOpt, tse) = tls.Server(raw, tcfg)
            if (tse.isSome()) { raw.Close(); return }
            let ts = tsOpt.getOrThrow()
            authMu.lock()
            serverNegAlpn.add(ts.NegotiatedProtocol())
            authMu.unlock()
            let (srvOpt, _) = http2.NewH2ServerEx(ts, { _, st =>
                let s = (st as http2.ServerStream).getOrThrow()
                s.SendStatus(200)
                let buf = Array<Byte>(1024, repeat: 0)
                while (true) {
                    let (n, err) = s.Read(buf, 0, buf.size)
                    if (n > 0) { let _ = s.Write(buf, 0, n) }
                    if (err.isSome()) { break }
                }
                s.Close()
            })
            let _ = srvOpt
        }

        let rawC2 = dialLoopbackTcp(port2)
        let cTlsCfg = tls.TLSConfig()
        cTlsCfg.ServerName = "localhost"
        cTlsCfg.InsecureSkipVerify = true
        cTlsCfg.NextProtos.add("h2")
        let (tc2Opt, tce2) = tls.Client(rawC2, cTlsCfg)
        @Assert(tce2.isNone(), true)
        let tc2 = tc2Opt.getOrThrow()
        @Assert(tc2.NegotiatedProtocol(), "h2")

        let cfg2 = XhttpConfig()
        cfg2.Host = "localhost"
        cfg2.Path = "/xhttp/tls-h2"
        cfg2.Mode = "stream-one"
        cfg2.Scheme = "https"
        let (xc2Opt, xe2) = StreamXhttpConn(tc2, cfg2)
        @Assert(xe2.isNone(), true)
        let xc2 = xc2Opt.getOrThrow()
        let msg2 = "hello-xhttp-tls-h2-alpn".toArray()
        let (wn2, we2) = xc2.Write(msg2, 0, msg2.size)
        @Assert(we2.isNone(), true)
        @Assert(wn2, msg2.size)
        let (got2, re2) = readExactBytes(xc2, msg2.size)
        @Assert(re2.isNone(), true)
        @Assert(String.fromUtf8(got2), "hello-xhttp-tls-h2-alpn")
        xc2.Close()
        ln2.Close()

        authMu.lock()
        @Assert(serverNegAlpn[0], "h2")
        authMu.unlock()
    }

    @TestCase
    public func testXhttpPacketUpMultiChunkSeqAndEarlyDownlink() {
        let (ln, port) = listenLoopbackTcp()
        let cap = PacketUpCapture()

        spawn {
            let conn = ln.Accept()
            let (srvOpt, _) = http2.NewH2ServerEx(conn, { info, st =>
                let s = (st as http2.ServerStream).getOrThrow()
                if (info.method == "GET") {
                    cap.mu.lock()
                    cap.sawGet = true
                    cap.getPath = info.path
                    cap.getHeaderVal = info.headers.get("x-up-tag") ?? ""
                    cap.getPadLen = (info.headers.get("x-padding") ?? "").size
                    cap.cid.notifyAll()
                    cap.mu.unlock()
                    s.SendStatus(200)
                    let banner = "EARLY-DOWNLINK!".toArray()
                    let _ = s.Write(banner, 0, banner.size)
                    let tmp = Array<Byte>(16, repeat: 0)
                    let _ = s.Read(tmp, 0, tmp.size)
                    s.Close()
                } else if (info.method == "POST") {
                    let body = readAllAvailable(s)
                    let parts = info.path.split("/")
                    let seq = Int64.parse(parts[parts.size - 1])
                    cap.mu.lock()
                    cap.postSeqs.add(seq)
                    cap.postSizes.add(body.size)
                    for (b in body) { cap.reassembled.add(b) }
                    cap.cid.notifyAll()
                    cap.mu.unlock()
                    s.SendStatus(200)
                    s.Finish()
                    s.Close()
                }
            })
            let _ = srvOpt
        }

        let c = dialLoopbackTcp(port)
        let cfg = XhttpConfig()
        cfg.Host = "cdn.loopback.test"
        cfg.Path = "/base/xhttp/"
        cfg.Mode = "packet-up"
        cfg.Scheme = "http"
        cfg.SessionId = "sess-test-001"
        cfg.ScMaxEachPostBytes = 32
        cfg.ScMinPostsIntervalMs = 5
        cfg.ScMaxBufferedPosts = 16
        cfg.XPaddingBytes = "16-32"
        cfg.Headers.add(("X-Up-Tag", "pkt-ok"))

        let (xcOpt, xe) = StreamXhttpConn(c, cfg)
        @Assert(xe.isNone(), true)
        let xc = xcOpt.getOrThrow()

        // 1. Read early downlink banner before any uplink POST is sent
        let (bannerGot, bre) = readExactBytes(xc, "EARLY-DOWNLINK!".size)
        @Assert(bre.isNone(), true)
        @Assert(String.fromUtf8(bannerGot), "EARLY-DOWNLINK!")

        // 2. Write 100 bytes -> must split into 4 sequential POSTs (32, 32, 32, 4)
        let payload = Array<Byte>(100, { i => UInt8(65 + (i % 26)) })
        let (wn, we) = xc.Write(payload, 0, payload.size)
        @Assert(we.isNone(), true)
        @Assert(wn, 100)

        var tries: Int64 = 0
        while (tries < 100) {
            cap.mu.lock()
            let cnt = cap.postSeqs.size
            cap.mu.unlock()
            if (cnt >= 4) { break }
            sleep(Duration.millisecond * 15)
            tries += 1
        }

        cap.mu.lock()
        @Assert(cap.sawGet, true)
        @Assert(cap.getPath, "/base/xhttp/sess-test-001")
        @Assert(cap.getHeaderVal, "pkt-ok")
        @Assert(cap.getPadLen >= 16 && cap.getPadLen <= 32, true)
        @Assert(cap.postSeqs.size, 4)
        @Assert(cap.postSeqs[0], 0)
        @Assert(cap.postSeqs[1], 1)
        @Assert(cap.postSeqs[2], 2)
        @Assert(cap.postSeqs[3], 3)
        for (sz in cap.postSizes) {
            @Assert(sz <= 32, true)
        }
        @Assert(cap.reassembled.size, 100)
        for (i in 0..100) {
            @Assert(cap.reassembled[i], payload[i])
        }
        cap.mu.unlock()

        xc.Close()
        ln.Close()
    }

    @TestCase
    public func testXhttpErrorPathsAndModeResolution() {
        let buf = Array<Byte>(64, repeat: 0)

        // 1. stream-one non-200 (503)
        let (ln1, port1) = listenLoopbackTcp()
        spawn {
            let conn = ln1.Accept()
            let (srvOpt, _) = http2.NewH2ServerEx(conn, { _, st =>
                let s = (st as http2.ServerStream).getOrThrow()
                s.SendStatus(503)
                s.Finish()
                s.Close()
            })
            let _ = srvOpt
        }
        let c1 = dialLoopbackTcp(port1)
        let cfg1 = XhttpConfig()
        cfg1.Host = "localhost"
        cfg1.Path = "/err"
        cfg1.Mode = "stream-one"
        cfg1.Scheme = "http"
        let (xc1Opt, xe1) = StreamXhttpConn(c1, cfg1)
        @Assert(xe1.isNone(), true)
        let xc1 = xc1Opt.getOrThrow()
        let (_, rerr1) = xc1.Read(buf, 0, buf.size)
        @Assert(rerr1.isSome(), true)
        @Assert(rerr1.getOrThrow().message.contains("503"), true)
        xc1.Close()
        ln1.Close()

        // 2. packet-up GET non-200 (404)
        let (ln2, port2) = listenLoopbackTcp()
        spawn {
            let conn = ln2.Accept()
            let (srvOpt, _) = http2.NewH2ServerEx(conn, { _, st =>
                let s = (st as http2.ServerStream).getOrThrow()
                s.SendStatus(404)
                s.Finish()
                s.Close()
            })
            let _ = srvOpt
        }
        let c2 = dialLoopbackTcp(port2)
        let cfg2 = XhttpConfig()
        cfg2.Host = "localhost"
        cfg2.Path = "/err"
        cfg2.Mode = "packet-up"
        cfg2.Scheme = "http"
        let (xc2Opt, xe2) = StreamXhttpConn(c2, cfg2)
        @Assert(xe2.isNone(), true)
        let xc2 = xc2Opt.getOrThrow()
        let (_, rerr2) = xc2.Read(buf, 0, buf.size)
        @Assert(rerr2.isSome(), true)
        @Assert(rerr2.getOrThrow().message.contains("404"), true)
        xc2.Close()
        ln2.Close()

        // 3. packet-up POST non-200 (500) fails session cleanly
        let (ln3, port3) = listenLoopbackTcp()
        let postSent500 = AtomicBool(false)
        spawn {
            let conn = ln3.Accept()
            let (srvOpt, _) = http2.NewH2ServerEx(conn, { info, st =>
                let s = (st as http2.ServerStream).getOrThrow()
                if (info.method == "GET") {
                    s.SendStatus(200)
                    let tmp = Array<Byte>(16, repeat: 0)
                    let _ = s.Read(tmp, 0, tmp.size)
                    // Keep downlink open until POST 500 is sent (matches real xhttp server
                    // and avoids racing GET EOF against POST status propagation).
                    var waits: Int64 = 0
                    while (!postSent500.load() && waits < 200) {
                        sleep(Duration.millisecond * 5)
                        waits += 1
                    }
                    s.Close()
                } else {
                    let _ = readAllAvailable(s)
                    s.SendStatus(500)
                    s.Finish()
                    postSent500.store(true)
                    s.Close()
                }
            })
            let _ = srvOpt
        }
        let c3 = dialLoopbackTcp(port3)
        let cfg3 = XhttpConfig()
        cfg3.Host = "localhost"
        cfg3.Path = "/err-post"
        cfg3.Mode = "packet-up"
        cfg3.Scheme = "http"
        cfg3.ScMinPostsIntervalMs = -1
        let (xc3Opt, xe3) = StreamXhttpConn(c3, cfg3)
        @Assert(xe3.isNone(), true)
        let xc3 = xc3Opt.getOrThrow()
        let pkt = "trigger-500".toArray()
        let _ = xc3.Write(pkt, 0, pkt.size)
        let (_, rerr3) = xc3.Read(buf, 0, buf.size)
        @Assert(rerr3.isSome(), true)
        @Assert(rerr3.getOrThrow().message.contains("500"), true)
        xc3.Close()
        ln3.Close()

        // 4. Early server disconnect on stream-one (never hangs)
        let (ln4, port4) = listenLoopbackTcp()
        spawn {
            let conn = ln4.Accept()
            conn.Close()
        }
        let c4 = dialLoopbackTcp(port4)
        let cfg4 = XhttpConfig()
        cfg4.Host = "localhost"
        cfg4.Path = "/drop"
        cfg4.Mode = "stream-one"
        cfg4.Scheme = "http"
        cfg4.StatusTimeoutMs = 500
        let (xc4Opt, xe4) = StreamXhttpConn(c4, cfg4)
        if (xe4.isNone()) {
            let xc4 = xc4Opt.getOrThrow()
            let (_, rerr4) = xc4.Read(buf, 0, buf.size)
            @Assert(rerr4.isSome(), true)
            xc4.Close()
        } else {
            @Assert(xe4.isSome(), true)
            c4.Close()
        }
        ln4.Close()

        // 5. ResolveXhttpMode auto semantics & unsupported mode
        let (mReal, eReal) = ResolveXhttpMode("auto", isReality: true)
        @Assert(eReal.isNone(), true)
        @Assert(mReal, "stream-one")
        let (mTls, eTls) = ResolveXhttpMode("auto", isReality: false)
        @Assert(eTls.isNone(), true)
        @Assert(mTls, "packet-up")
        let (_, eUp) = ResolveXhttpMode("stream-up")
        @Assert(eUp.isSome(), true)
    }
}
