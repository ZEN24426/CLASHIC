package mutsumi_core.dns

import mutsumi_base.common.context
import mutsumi_base.common.dnsmsg
import mutsumi_base.common.net
import mutsumi_base.common.net.NativeTcp
import mutsumi_base.common.netip
import mutsumi_core.component.tls
import std.collection.{ArrayList, HashMap}
import std.env
import std.fs
import std.sync.{AtomicBool, AtomicInt64, Mutex}
import std.time.MonoTime
import std.unittest.*
import std.unittest.testmacro.*

let encTestIp = "203.0.113.66"

func encTestCertPem(): String {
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
    for (l in lines) {
        out += l + "\n"
    }
    return out
}

func encTestKeyPem(): String {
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
    for (l in lines) {
        out += l + "\n"
    }
    return out
}

class EncPoolStats {
    let accepted = AtomicInt64(0)
    let closedCount = AtomicInt64(0)
    let stop = AtomicBool(false)
    let slowMode = AtomicBool(false)
    let openLock = Mutex()
    let openTcp = HashMap<Int64, net.Conn>()
    var nextKey: Int64 = 0

    func addTcp(c: net.Conn): Int64 {
        openLock.lock()
        nextKey += 1
        let k = nextKey
        openTcp[k] = c
        openLock.unlock()
        return k
    }

    func removeTcp(k: Int64): Unit {
        openLock.lock()
        openTcp.remove(k)
        openLock.unlock()
    }

    func openTcpCount(): Int64 {
        openLock.lock()
        let n = openTcp.size
        openLock.unlock()
        return n
    }

    func killOpenTcp(): Unit {
        openLock.lock()
        let list = ArrayList<net.Conn>()
        for ((_, c) in openTcp) {
            list.add(c)
        }
        openLock.unlock()
        for (c in list) {
            closeConnQuietly(c)
        }
    }

}

func encAnswerBytes(id: UInt16): Array<Byte> {
    let m = dnsmsg.Msg()
    m.SetQuestion("pool.example.", dnsmsg.TypeA)
    m.Id = id
    m.SetRcode(m, dnsmsg.RcodeSuccess)
    let rr = dnsmsg.A()
    rr.Hdr = dnsmsg.RR_Header(m.Question[0].Name, dnsmsg.TypeA, dnsmsg.ClassINET, 60)
    rr.A = netip.MustParseAddr(encTestIp).AsSlice()
    m.Answer.add(rr)
    return m.Pack()
}

func encTcpFrame(body: Array<Byte>): Array<Byte> {
    let l = UInt16(body.size)
    return Array<Byte>(body.size + 2, { i =>
        if (i == 0) {
            UInt8((l >> 8) & 0xFF)
        } else if (i == 1) {
            UInt8(l & 0xFF)
        } else {
            body[i - 2]
        }
    })
}

func encSlowGate(st: EncPoolStats): Bool {
    if (st.slowMode.load()) {
        for (_ in 0..100) {
            if (st.stop.load()) {
                return false
            }
            sleep(Duration.millisecond * 20)
        }
    }
    return !st.stop.load()
}

func serveTcpEncConn(raw: net.Conn, useTls: Bool, st: EncPoolStats): Unit {
    var conn: net.Conn = raw
    var key: Int64 = -1
    try {
        if (useTls) {
            let cfg = tls.TLSConfig()
            cfg.CertificatePem = encTestCertPem()
            cfg.KeyPem = encTestKeyPem()
            cfg.DisableSessionTickets = true
            cfg.HandshakeTimeoutMs = 5000
            let (tOpt, tErr) = tls.Server(raw, cfg)
            if (tErr.isSome()) {
                closeConnQuietly(raw)
                return
            }
            conn = tOpt.getOrThrow()
        }
        key = st.addTcp(conn)
        while (!st.stop.load()) {
            if (useTls) {
                conn.SetReadDeadline(nowMs() + 10000)
                let (mOpt, rErr) = exchangeTcpStreamRead(conn, dnsmsg.Msg())
                if (rErr.isSome() || mOpt.isNone()) {
                    break
                }
                if (!encSlowGate(st)) {
                    break
                }
                let body = encAnswerBytes(mOpt.getOrThrow().Id)
                if (writeAllBytes(conn, encTcpFrame(body)).isSome()) {
                    break
                }
            } else {
                let hdr = ArrayList<Byte>()
                var okHdr = false
                let hdeadline = nowMs() + 10000
                while (hdr.size < 16384 && nowMs() < hdeadline && !st.stop.load()) {
                    conn.SetReadDeadline(nowMs() + 3000)
                    let one = Array<Byte>(1, repeat: 0)
                    let (n, rErr) = conn.Read(one, 0, 1)
                    if (rErr.isSome() || n <= 0) {
                        break
                    }
                    hdr.add(one[0])
                    let l = hdr.size
                    if (l >= 4 && hdr[l - 4] == 13 && hdr[l - 3] == 10 && hdr[l - 2] == 13 && hdr[l - 1] == 10) {
                        okHdr = true
                        break
                    }
                }
                if (!okHdr) {
                    break
                }
                if (!encSlowGate(st)) {
                    break
                }
                let body = encAnswerBytes(0)
                let head = "HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\nContent-Length: ${body.size}\r\n\r\n"
                    .toArray()
                let out = Array<Byte>(head.size + body.size, { i =>
                    if (i < head.size) { head[i] } else { body[i - head.size] }
                })
                if (writeAllBytes(conn, out).isSome()) {
                    break
                }
            }
        }
    } catch (_: Exception) {
    } finally {
        closeConnQuietly(conn)
        closeConnQuietly(raw)
        st.removeTcp(key)
        st.closedCount.fetchAdd(1)
    }
}

func serveTcpEncListener(ln: net.Listener, useTls: Bool, st: EncPoolStats): Unit {
    while (!st.stop.load()) {
        var cOpt: Option<net.Conn> = None
        try {
            cOpt = Some(ln.Accept())
        } catch (_: Exception) {
            cOpt = None
        }
        if (cOpt.isNone()) {
            break
        }
        let c = cOpt.getOrThrow()
        st.accepted.fetchAdd(1)
        spawn { serveTcpEncConn(c, useTls, st) }
    }
}

func bindTcpEncListener(): net.Listener {
    for (_ in 0..40) {
        let (lOpt, lErr) = NativeTcp.Listen(netip.MustParseAddr("127.0.0.1"), UInt16(27896), true, "", 0, 64)
        if (lErr.isNone()) {
            return lOpt.getOrThrow()
        }
        sleep(Duration.millisecond * 50)
    }
    throw Exception("c58: failed to bind 127.0.0.1:27896")
}

func closeTcpListener(ln: net.Listener): Unit {
    try {
        ln.Close()
    } catch (_: Exception) {}
}

func newEncQuery(id: UInt16): dnsmsg.Msg {
    let m = dnsmsg.Msg()
    m.SetQuestion("pool.example.", dnsmsg.TypeA)
    m.Id = id
    return m
}

func assertEncOk(resp: Option<dnsmsg.Msg>, err: Option<Exception>, wantId: UInt16): Unit {
    @Assert(err.isNone())
    @Assert(resp.isSome())
    let m = resp.getOrThrow()
    @Assert(m.Id == wantId)
    @Assert(m.Answer.size == 1)
    @Assert(firstARecordIp(m) == encTestIp)
}

func checkDohPoolReuse(): Unit {
    let st = EncPoolStats()
    let ln = bindTcpEncListener()
    let t = spawn { serveTcpEncListener(ln, false, st) }
    let params = HashMap<String, String>()
    let client = NewDoHClient("http://127.0.0.1:27896/dns-query", None, false, params, None, "")
    try {
        // 1. 连续 5 次查询仅 1 次底层建连
        let baseAcc = st.accepted.load()
        for (i in 0..5) {
            let id = UInt16(100 + i)
            let q = newEncQuery(id)
            let (r, e) = client.ExchangeContext(context.Background(), q)
            assertEncOk(r, e, id)
            @Assert(q.Id == id)
        }
        @Assert(st.accepted.load() - baseAcc == 1)

        // 2. 服务端掐断空闲连接后下一次透明重连成功
        st.killOpenTcp()
        sleep(Duration.millisecond * 60)
        let (r2, e2) = client.ExchangeContext(context.Background(), newEncQuery(201))
        assertEncOk(r2, e2, 201)
        @Assert(st.accepted.load() - baseAcc == 2)

        // 3. ResetConnection 立即关闭底层连接，下次查询新建连接
        client.ResetConnection()
        for (_ in 0..100) {
            if (st.openTcpCount() == 0) {
                break
            }
            sleep(Duration.millisecond * 10)
        }
        @Assert(st.openTcpCount() == 0)
        let (r3, e3) = client.ExchangeContext(context.Background(), newEncQuery(301))
        assertEncOk(r3, e3, 301)
        @Assert(st.accepted.load() - baseAcc == 3)

        // 4. ctx 取消及时打断慢查询
        st.slowMode.store(true)
        let (cctx, ccancel) = context.WithTimeout(context.Background(), Duration.millisecond * 200)
        let t0 = MonoTime.now()
        let (rs, es) = client.ExchangeContext(cctx, newEncQuery(401))
        let costMs = (MonoTime.now() - t0).toMilliseconds()
        ccancel()
        st.slowMode.store(false)
        @Assert(rs.isNone())
        @Assert(es.isSome())
        @Assert(costMs < 1000)
    } finally {
        client.Close()
        st.stop.store(true)
        st.killOpenTcp()
        closeTcpListener(ln)
        t.get()
    }
}

func checkDotPoolReuse(): Unit {
    let st = EncPoolStats()
    let ln = bindTcpEncListener()
    let t = spawn { serveTcpEncListener(ln, true, st) }
    let params = HashMap<String, String>()
    params["skip-cert-verify"] = "true"
    let client = NewDoTClient("127.0.0.1:27896", None, params, None, "")
    try {
        let baseAcc = st.accepted.load()
        for (i in 0..5) {
            let id = UInt16(500 + i)
            let q = newEncQuery(id)
            let (r, e) = client.ExchangeContext(context.Background(), q)
            assertEncOk(r, e, id)
        }
        @Assert(st.accepted.load() - baseAcc == 1)

        st.killOpenTcp()
        sleep(Duration.millisecond * 60)
        let (r2, e2) = client.ExchangeContext(context.Background(), newEncQuery(601))
        assertEncOk(r2, e2, 601)
        @Assert(st.accepted.load() - baseAcc == 2)

        client.ResetConnection()
        for (_ in 0..100) {
            if (st.openTcpCount() == 0) {
                break
            }
            sleep(Duration.millisecond * 10)
        }
        @Assert(st.openTcpCount() == 0)
        let (r3, e3) = client.ExchangeContext(context.Background(), newEncQuery(701))
        assertEncOk(r3, e3, 701)
        @Assert(st.accepted.load() - baseAcc == 3)

        st.slowMode.store(true)
        let (cctx, ccancel) = context.WithTimeout(context.Background(), Duration.millisecond * 200)
        let t0 = MonoTime.now()
        let (rs, es) = client.ExchangeContext(cctx, newEncQuery(801))
        let costMs = (MonoTime.now() - t0).toMilliseconds()
        ccancel()
        st.slowMode.store(false)
        @Assert(rs.isNone())
        @Assert(es.isSome())
        @Assert(costMs < 1000)
    } finally {
        client.Close()
        st.stop.store(true)
        st.killOpenTcp()
        closeTcpListener(ln)
        t.get()
    }
}

func doqEventsLogPath(): String {
    if (let Some(p) <- env.getVariable("MUTSUMI_DOQ_EVENTS_LOG")) {
        return p
    }
    return ""
}

func hasDoqLoopbackHarness(): Bool {
    let p = doqEventsLogPath()
    if (p.size == 0 || !fs.exists(p)) {
        return false
    }
    try {
        return String.fromUtf8(fs.File.readFrom(p)).contains("READY")
    } catch (_: Exception) {
        return false
    }
}

func countServerEvents(prefix: String): Int64 {
    var text = ""
    try {
        text = String.fromUtf8(fs.File.readFrom(doqEventsLogPath()))
    } catch (_: Exception) {
        return 0
    }
    var n: Int64 = 0
    for (line in text.split("\n")) {
        if (line.startsWith(prefix)) {
            n += 1
        }
    }
    return n
}

func newEncQueryNamed(name: String, id: UInt16): dnsmsg.Msg {
    let m = dnsmsg.Msg()
    m.SetQuestion(name, dnsmsg.TypeA)
    m.Id = id
    return m
}

// 无外部 DoQ 台架时的自包含客户端生命周期断言：零后台协程、取消即时返回、Reset/Close 幂等。
func checkDoqClientStandalone(): Unit {
    let params = HashMap<String, String>()
    params["skip-cert-verify"] = "true"
    let client = NewDoQClient("127.0.0.1:29098", None, params, None, "")
    @Assert(client.Address() == "quic://127.0.0.1:29098")
    client.ResetConnection()
    @Assert(client.qSession.isNone())
    client.ResetConnection()
    let (cctx, ccancel) = context.WithCancel(context.Background())
    ccancel()
    let (r, e) = client.ExchangeContext(cctx, newEncQuery(990))
    @Assert(r.isNone())
    @Assert(e.isSome())
    @Assert(client.qSession.isNone())
    client.Close()
    @Assert(client.qSession.isNone())
    client.Close()
}

func checkDoqPoolReuse(): Unit {
    if (!hasDoqLoopbackHarness()) {
        checkDoqClientStandalone()
        return
    }
    let params = HashMap<String, String>()
    params["skip-cert-verify"] = "true"
    let client = NewDoQClient("127.0.0.1:29098", None, params, None, "")
    @Assert(client.Address() == "quic://127.0.0.1:29098")
    try {
        // 1. 连续 5 次查询仅 1 次底层 QUIC 会话
        let acc0 = countServerEvents("ACCEPT ")
        for (i in 0..5) {
            let id = UInt16(900 + i)
            let q = newEncQuery(id)
            let (r, e) = client.ExchangeContext(context.Background(), q)
            assertEncOk(r, e, id)
        }
        let acc1 = countServerEvents("ACCEPT ")
        @Assert(acc1 - acc0 == 1)

        // 2. 服务端关闭连接后下一次查询自动驱逐并透明重连成功
        let (rc, ec) = client.ExchangeContext(context.Background(), newEncQueryNamed("closeafter.pool.example.", 950))
        assertEncOk(rc, ec, 950)
        sleep(Duration.millisecond * 300)
        let (r2, e2) = client.ExchangeContext(context.Background(), newEncQuery(951))
        assertEncOk(r2, e2, 951)
        let acc2 = countServerEvents("ACCEPT ")
        @Assert(acc2 > acc1)
        @Assert(acc2 - acc1 <= 2)

        // 3. ResetConnection 立即关闭会话并在下次查询新建底层会话
        let oldSession = client.qSession.getOrThrow()
        client.ResetConnection()
        @Assert(oldSession.IsClosed())
        @Assert(client.qSession.isNone())
        let accBefore3 = countServerEvents("ACCEPT ")
        let (r3, e3) = client.ExchangeContext(context.Background(), newEncQuery(952))
        assertEncOk(r3, e3, 952)
        @Assert(countServerEvents("ACCEPT ") == accBefore3 + 1)

        // 4. ctx 取消及时打断慢查询
        let (cctx, ccancel) = context.WithTimeout(context.Background(), Duration.millisecond * 200)
        let t0 = MonoTime.now()
        let (rs, es) = client.ExchangeContext(cctx, newEncQueryNamed("slow.pool.example.", 953))
        let costMs = (MonoTime.now() - t0).toMilliseconds()
        ccancel()
        @Assert(rs.isNone())
        @Assert(es.isSome())
        @Assert(costMs < 1000)
    } finally {
        client.Close()
    }
}

@Test
class EncDnsPoolTests {
    @TestCase
    func dohAndDotPoolLifecycleOnLoopback() {
        checkDohPoolReuse()
        checkDotPoolReuse()
    }

    @TestCase
    func doqSessionReuseLifecycleOnLoopback() {
        checkDoqPoolReuse()
    }
}
