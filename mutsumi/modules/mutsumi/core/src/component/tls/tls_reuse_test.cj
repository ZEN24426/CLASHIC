package mutsumi_core.component.tls

import std.collection.ArrayList
import std.time.{DateTime, MonoTime}
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.net.{NativeTcp, NativeTcpConn, NativeTcpListener, UDPAddr}
import mutsumi_base.common.netip
import mutsumi_base.common.pool.{LargeSlabPool, RelaySlabPool, SmallSlabPool, TinySlabPool}

func reuseTestDeadline(): Int64 {
    return DateTime.now().toUnixTimeStamp().toMilliseconds() + 20000
}

func reuseEchoServerLoop(ln: NativeTcpListener, certPem: String, keyPem: String,
    count: Int64, maxVersion: Int64, disableTickets: Bool, withAlpn: Bool): Bool {
    let scfg = TLSConfig()
    scfg.CertificatePem = certPem
    scfg.KeyPem = keyPem
    scfg.MaxVersion = maxVersion
    scfg.DisableSessionTickets = disableTickets
    if (withAlpn) {
        scfg.NextProtos = ArrayList<String>(["h2", "http/1.1"])
    }
    var i: Int64 = 0
    while (i < count) {
        i += 1
        let accepted = try {
            ln.Accept()
        } catch (_: Exception) {
            return false
        }
        let raw = match (accepted) {
            case x: NativeTcpConn => x
            case _ => return false
        }
        raw.SetDeadline(reuseTestDeadline())
        let (tcOpt, terr) = Server(raw, scfg)
        if (terr.isSome()) {
            raw.Close()
            return false
        }
        let tc = tcOpt.getOrThrow()
        try {
            let req = Array<Byte>(4, repeat: 0)
            let (rn, rerr) = tc.Read(req, 0, 4)
            if (rerr.isSome() || rn <= 0) {
                return false
            }
            let resp = "pong".toArray()
            let (wn, werr) = tc.Write(resp, 0, resp.size)
            if (werr.isSome() || wn != resp.size) {
                return false
            }
        } finally {
            tc.Close()
        }
    }
    return true
}

func runSingleShortTlsClient(port: UInt16, cfg: TLSConfig): (Bool, Bool, String, UIntNative, Int64) {
    let (opt, derr) = NativeTcp.Dial(netip.MustParseAddr("127.0.0.1"), port, 5000, "", 0)
    if (derr.isSome()) {
        return (false, false, "", UIntNative(0), 0)
    }
    let raw = opt.getOrThrow()
    raw.SetDeadline(reuseTestDeadline())
    let t0 = MonoTime.now()
    let (tcOpt, terr) = Client(raw, cfg)
    let hsUs = (MonoTime.now() - t0).toMicroseconds()
    if (terr.isSome()) {
        raw.Close()
        return (false, false, "", UIntNative(0), hsUs)
    }
    let tc = tcOpt.getOrThrow()
    try {
        let reused = tc.SessionReused()
        let ver = tc.Version()
        let ctxAddr = tc.ContextId()
        let req = "ping".toArray()
        let (wn, werr) = tc.Write(req, 0, req.size)
        if (werr.isSome() || wn != req.size) {
            return (false, reused, ver, ctxAddr, hsUs)
        }
        // 首轮 Read 消费服务端响应并触发 TLS 1.3 NewSessionTicket 捕获
        let resp = Array<Byte>(16, repeat: 0)
        let (rn, rerr) = tc.Read(resp, 0, resp.size)
        if (rerr.isSome() || rn != 4) {
            return (false, reused, ver, ctxAddr, hsUs)
        }
        return (true, reused, ver, ctxAddr, hsUs)
    } finally {
        tc.Close()
    }
}

@Test
class TlsCtxPoolAndSessionReuseTests {
    @TestCase
    func sharedSslCtxReusedForSamePolicyAndIsolatedForDifferentAlpn() {
        ResetTlsPools()
        let tiny0 = TinySlabPool.Live()
        let small0 = SmallSlabPool.Live()
        let large0 = LargeSlabPool.Live()
        let relay0 = RelaySlabPool.Live()

        let (lnOpt, lerr) = NativeTcp.Listen(netip.MustParseAddr("127.0.0.1"), UInt16(0), true, "", 0, 64)
        @Assert(lerr.isNone())
        let ln = lnOpt.getOrThrow()
        var port: UInt16 = 0
        match (ln.Addr()) {
            case ua: UDPAddr => port = ua.Port
            case _ => ()
        }
        @Assert(port != 0)
        let portVal = port
        let cert = tlsTestCertPem()
        let key = tlsTestKeyPem()

        let srv = spawn { reuseEchoServerLoop(ln, cert, key, 4, 0, false, true) }

        let c1 = TLSConfig()
        c1.ServerName = "alpha.test.local"
        c1.InsecureSkipVerify = true
        c1.NextProtos = ArrayList<String>(["h2", "http/1.1"])
        let (ok1, _, _, ptr1, _) = runSingleShortTlsClient(portVal, c1)
        @Assert(ok1)
        @Assert(ClientCtxPoolSize() == 1)

        // 相同策略配置复用同一 SSL_CTX
        let c2 = TLSConfig()
        c2.ServerName = "alpha.test.local"
        c2.InsecureSkipVerify = true
        c2.NextProtos = ArrayList<String>(["h2", "http/1.1"])
        let (ok2, reused2, _, ptr2, _) = runSingleShortTlsClient(portVal, c2)
        @Assert(ok2)
        @Assert(ptr2 == ptr1)
        @Assert(reused2)
        @Assert(ClientCtxPoolSize() == 1)

        // 不同 SNI 但相同校验策略/ALPN 仍共享同一 SSL_CTX（不重复加载 CA），但会话不串用
        let c3 = TLSConfig()
        c3.ServerName = "beta.test.local"
        c3.InsecureSkipVerify = true
        c3.NextProtos = ArrayList<String>(["h2", "http/1.1"])
        let (ok3, reused3, _, ptr3, _) = runSingleShortTlsClient(portVal, c3)
        @Assert(ok3)
        @Assert(ptr3 == ptr1)
        @Assert(!reused3)
        @Assert(ClientCtxPoolSize() == 1)

        // 不同 ALPN 分配独立 SSL_CTX
        let c4 = TLSConfig()
        c4.ServerName = "alpha.test.local"
        c4.InsecureSkipVerify = true
        c4.NextProtos = ArrayList<String>(["http/1.1"])
        let (ok4, reused4, _, ptr4, _) = runSingleShortTlsClient(portVal, c4)
        @Assert(ok4)
        @Assert(ptr4 != ptr1)
        @Assert(!reused4)
        @Assert(ClientCtxPoolSize() == 2)

        @Assert(srv.get())
        ln.Close()
        ResetTlsPools()
        @Assert(TinySlabPool.Live() == tiny0)
        @Assert(SmallSlabPool.Live() == small0)
        @Assert(LargeSlabPool.Live() == large0)
        @Assert(RelaySlabPool.Live() == relay0)
    }

    @TestCase
    func tls13SessionResumption100ShortConnectionsBenchmark() {
        ResetTlsPools()
        let tiny0 = TinySlabPool.Live()
        let small0 = SmallSlabPool.Live()
        let large0 = LargeSlabPool.Live()
        let relay0 = RelaySlabPool.Live()

        let totalConns: Int64 = 100
        let cert = tlsTestCertPem()
        let key = tlsTestKeyPem()

        // 1) 开启会话复用：100 条连续 TLS 1.3 短连接
        let (lnOpt, lerr) = NativeTcp.Listen(netip.MustParseAddr("127.0.0.1"), UInt16(0), true, "", 0, 128)
        @Assert(lerr.isNone())
        let ln = lnOpt.getOrThrow()
        var port: UInt16 = 0
        match (ln.Addr()) {
            case ua: UDPAddr => port = ua.Port
            case _ => ()
        }
        @Assert(port != 0)
        let portVal = port
        let srv = spawn { reuseEchoServerLoop(ln, cert, key, totalConns, 0, false, false) }

        let ccfg = TLSConfig()
        ccfg.ServerName = "bench.test.local"
        ccfg.InsecureSkipVerify = true

        var firstUs: Int64 = 0
        var reusedSumUs: Int64 = 0
        var reusedHits: Int64 = 0
        var firstCtxAddr: UIntNative = 0
        let wallStart = MonoTime.now()
        for (i in 0..totalConns) {
            let (ok, reused, ver, ctxAddr, hsUs) = runSingleShortTlsClient(portVal, ccfg)
            @Assert(ok)
            @Assert(ver == "TLSv1.3")
            if (i == 0) {
                @Assert(!reused)
                firstUs = hsUs
                firstCtxAddr = ctxAddr
            } else {
                @Assert(ctxAddr == firstCtxAddr)
                if (reused) {
                    reusedHits += 1
                    reusedSumUs += hsUs
                }
            }
        }
        let totalReuseMs = (MonoTime.now() - wallStart).toMilliseconds()
        @Assert(srv.get())
        ln.Close()

        @Assert(reusedHits == totalConns - 1)
        @Assert(ClientCtxPoolSize() == 1)
        let resumedAvgUs = if (reusedHits > 0) { reusedSumUs / reusedHits } else { 0 }

        // 2) 对照组：关闭会话票证（每次完整握手）跑 100 条短连接
        let (lnOpt2, lerr2) = NativeTcp.Listen(netip.MustParseAddr("127.0.0.1"), UInt16(0), true, "", 0, 128)
        @Assert(lerr2.isNone())
        let ln2 = lnOpt2.getOrThrow()
        var port2: UInt16 = 0
        match (ln2.Addr()) {
            case ua: UDPAddr => port2 = ua.Port
            case _ => ()
        }
        @Assert(port2 != 0)
        let portVal2 = port2
        let srv2 = spawn { reuseEchoServerLoop(ln2, cert, key, totalConns, 0, true, false) }

        let ccfgNoReuse = TLSConfig()
        ccfgNoReuse.ServerName = "bench-noreuse.test.local"
        ccfgNoReuse.InsecureSkipVerify = true
        ccfgNoReuse.DisableSessionTickets = true

        var fullSumUs: Int64 = 0
        let wallStart2 = MonoTime.now()
        for (_ in 0..totalConns) {
            let (ok, reused, _, _, hsUs) = runSingleShortTlsClient(portVal2, ccfgNoReuse)
            @Assert(ok)
            @Assert(!reused)
            fullSumUs += hsUs
        }
        let totalFullMs = (MonoTime.now() - wallStart2).toMilliseconds()
        @Assert(srv2.get())
        ln2.Close()

        let fullAvgUs = fullSumUs / totalConns
        println("[BENCH TLS1.3 100-conn] reused=${reusedHits}/${totalConns - 1} first_full=${firstUs}us resumed_avg=${resumedAvgUs}us total_resumed=${totalReuseMs}ms | no_reuse_avg=${fullAvgUs}us total_no_reuse=${totalFullMs}ms")

        ResetTlsPools()
        @Assert(TinySlabPool.Live() == tiny0)
        @Assert(SmallSlabPool.Live() == small0)
        @Assert(LargeSlabPool.Live() == large0)
        @Assert(RelaySlabPool.Live() == relay0)
    }

    @TestCase
    func tls12SessionResumptionVerified() {
        ResetTlsPools()
        let tiny0 = TinySlabPool.Live()
        let small0 = SmallSlabPool.Live()
        let large0 = LargeSlabPool.Live()
        let relay0 = RelaySlabPool.Live()

        let count: Int64 = 10
        let cert = tlsTestCertPem()
        let key = tlsTestKeyPem()
        let (lnOpt, lerr) = NativeTcp.Listen(netip.MustParseAddr("127.0.0.1"), UInt16(0), true, "", 0, 32)
        @Assert(lerr.isNone())
        let ln = lnOpt.getOrThrow()
        var port: UInt16 = 0
        match (ln.Addr()) {
            case ua: UDPAddr => port = ua.Port
            case _ => ()
        }
        @Assert(port != 0)
        let portVal = port
        let srv = spawn { reuseEchoServerLoop(ln, cert, key, count, 0x0303, false, false) }

        let ccfg = TLSConfig()
        ccfg.ServerName = "tls12.test.local"
        ccfg.InsecureSkipVerify = true
        ccfg.MaxVersion = 0x0303

        var reusedHits: Int64 = 0
        for (i in 0..count) {
            let (ok, reused, ver, _, _) = runSingleShortTlsClient(portVal, ccfg)
            @Assert(ok)
            @Assert(ver == "TLSv1.2")
            if (i == 0) {
                @Assert(!reused)
            } else {
                @Assert(reused)
                reusedHits += 1
            }
        }
        @Assert(reusedHits == count - 1)
        @Assert(srv.get())
        ln.Close()

        ResetTlsPools()
        @Assert(TinySlabPool.Live() == tiny0)
        @Assert(SmallSlabPool.Live() == small0)
        @Assert(LargeSlabPool.Live() == large0)
        @Assert(RelaySlabPool.Live() == relay0)
    }
}
