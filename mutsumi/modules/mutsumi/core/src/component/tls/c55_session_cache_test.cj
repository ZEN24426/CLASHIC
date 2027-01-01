package mutsumi_core.component.tls

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.net
import mutsumi_base.common.net.{NativeTcp, NativeTcpListener, UDPAddr}
import mutsumi_base.common.netip
import mutsumi_base.common.pool.{LargeSlabPool, RelaySlabPool, SmallSlabPool, TinySlabPool}
import mutsumi_core.component.ca

func startC55EchoServer(count: Int64, maxVersion: Int64): (UInt16, NativeTcpListener) {
    let (lnOpt, lerr) = NativeTcp.Listen(netip.MustParseAddr("127.0.0.1"), UInt16(0), true, "", 0, 128)
    if (lerr.isSome()) {
        throw Exception("listen failed")
    }
    let ln = lnOpt.getOrThrow()
    var port: UInt16 = 0
    match (ln.Addr()) {
        case ua: UDPAddr => port = ua.Port
        case _ => ()
    }
    let cert = tlsTestCertPem()
    let key = tlsTestKeyPem()
    spawn { let _ = reuseEchoServerLoop(ln, cert, key, count, maxVersion, false, true) }
    return (port, ln)
}

@Test
class C55TlsSessionCacheTests {
    @TestCase
    func tls13TicketAfterReadReusedAndExplicitClearDropsIt() {
        ResetTlsPools()
        ca.ResetCertificate()
        let tiny0 = TinySlabPool.Live()
        let small0 = SmallSlabPool.Live()
        let large0 = LargeSlabPool.Live()
        let relay0 = RelaySlabPool.Live()

        let (port, ln) = startC55EchoServer(4, 0)
        let cfg = TLSConfig()
        cfg.ServerName = "c55-a.test.local"
        cfg.InsecureSkipVerify = true
        cfg.NextProtos = ArrayList<String>(["http/1.1"])

        let (ok1, reused1, _, _, _) = runSingleShortTlsClient(port, cfg)
        @Assert(ok1)
        @Assert(!reused1)
        @Assert(ClientSessionPoolSize() >= 1)

        let (ok2, reused2, _, _, _) = runSingleShortTlsClient(port, cfg)
        @Assert(ok2)
        @Assert(reused2)

        ClearTlsSessionCache()
        @Assert(ClientSessionPoolSize() == 0)
        let (ok3, reused3, _, _, _) = runSingleShortTlsClient(port, cfg)
        @Assert(ok3)
        @Assert(!reused3)

        ca.ResetCertificate()
        let (ok4, reused4, _, _, _) = runSingleShortTlsClient(port, cfg)
        @Assert(ok4)
        @Assert(!reused4)

        ln.Close()
        ResetTlsPools()
        @Assert(TinySlabPool.Live() == tiny0)
        @Assert(SmallSlabPool.Live() == small0)
        @Assert(LargeSlabPool.Live() == large0)
        @Assert(RelaySlabPool.Live() == relay0)
    }

    @TestCase
    func sessionKeyIsolatesHostPortSniAlpnSkipVerifyAndCaGeneration() {
        let conn = StubKeyConn(443)
        let baseCfg = TLSConfig()
        baseCfg.ServerName = "sni-a.local"
        baseCfg.InsecureSkipVerify = true
        baseCfg.NextProtos = ArrayList<String>(["h2"])
        let k0 = buildClientSessionKey(baseCfg, conn, "ctx")

        let sniCfg = TLSConfig()
        sniCfg.ServerName = "sni-b.local"
        sniCfg.InsecureSkipVerify = true
        sniCfg.NextProtos = ArrayList<String>(["h2"])
        @Assert(k0 != buildClientSessionKey(sniCfg, conn, "ctx"))

        let alpnCfg = TLSConfig()
        alpnCfg.ServerName = "sni-a.local"
        alpnCfg.InsecureSkipVerify = true
        alpnCfg.NextProtos = ArrayList<String>(["http/1.1"])
        @Assert(k0 != buildClientSessionKey(alpnCfg, conn, "ctx"))

        let skipCfg = TLSConfig()
        skipCfg.ServerName = "sni-a.local"
        skipCfg.InsecureSkipVerify = false
        skipCfg.NextProtos = ArrayList<String>(["h2"])
        @Assert(k0 != buildClientSessionKey(skipCfg, conn, "ctx"))
        @Assert(k0 != buildClientSessionKey(baseCfg, StubKeyConn(8443), "ctx"))

        let g0 = ca.CaPoolGeneration()
        ca.ResetCertificate()
        @Assert(ca.CaPoolGeneration() == g0 + 1)
        @Assert(k0 != buildClientSessionKey(baseCfg, conn, "ctx"))
    }

    @TestCase
    func sessionPoolBoundedLruExpiryAndCaGeneration() {
        ResetTlsPools()
        let (port, ln) = startC55EchoServer(2, 0)
        let cfg = TLSConfig()
        cfg.ServerName = "c55-lru.local"
        cfg.InsecureSkipVerify = true
        cfg.NextProtos = ArrayList<String>(["http/1.1"])
        var captured = 0
        var k: Int64 = 0
        while (k < 2) {
            let (rawOpt, derr) = net.NativeTcp.Dial(netip.MustParseAddr("127.0.0.1"), port, 5000, "", 0)
            @Assert(derr.isNone())
            let raw = rawOpt.getOrThrow()
            raw.SetDeadline(reuseTestDeadline())
            let (tcOpt, terr) = Client(raw, cfg)
            if (terr.isSome()) {
                raw.Close()
                throw terr.getOrThrow()
            }
            let tc = tcOpt.getOrThrow()
            let (wn, werr) = tc.Write("ping".toArray(), 0, 4)
            @Assert(werr.isNone() && wn == 4)
            let resp = Array<Byte>(16, repeat: 0)
            let (rn, rerr) = tc.Read(resp, 0, 16)
            @Assert(rerr.isNone() && rn == 4)
            tc.Close()
            if (ClientSessionPoolSize() > 0) {
                captured += 1
            }
            k += 1
        }
        @Assert(captured >= 1)
        ln.Close()

        let ctxKey = buildClientCtxKey(cfg, false)
        let key = buildClientSessionKey(cfg, StubKeyConn(port), ctxKey)
        let seed = clientSessionPool.getUpRef(key)
        @Assert(!seed.isNull())

        let pool = SslSessionPool(256)
        var i: Int64 = 0
        while (i < 400) {
            @Assert(unsafe { SSL_SESSION_up_ref(seed) } == 1)
            pool.putOwned("k${i}", seed, -1)
            i += 1
        }
        @Assert(pool.size() == 256)

        let evictedGot = pool.getUpRef("k0")
        @Assert(evictedGot.isNull())
        let borrowed = pool.getUpRef("k200")
        @Assert(!borrowed.isNull())
        unsafe { SSL_SESSION_free(borrowed) }

        pool.checkCaGeneration(10)
        @Assert(pool.size() == 256)
        pool.checkCaGeneration(10)
        @Assert(pool.size() == 256)
        pool.checkCaGeneration(11)
        @Assert(pool.size() == 0)

        let pool2 = SslSessionPool(8)
        @Assert(unsafe { SSL_SESSION_up_ref(seed) } == 1)
        pool2.putOwned("exp", seed, 1)
        sleep(Duration.millisecond * 30)
        let expGot = pool2.getUpRef("exp")
        @Assert(expGot.isNull())
        @Assert(pool2.size() == 0)

        unsafe { SSL_SESSION_free(seed) }
        pool.clear()
        pool2.clear()
        ResetTlsPools()
    }

    @TestCase
    func concurrentTls13SessionReuseNoCrashAndNoSlabLeak() {
        ResetTlsPools()
        ca.ResetCertificate()
        let tiny0 = TinySlabPool.Live()
        let small0 = SmallSlabPool.Live()
        let large0 = LargeSlabPool.Live()
        let relay0 = RelaySlabPool.Live()

        let total: Int64 = 16 * 8
        let (port, ln) = startC55EchoServer(total, 0)
        let futures = ArrayList<Future<Int64>>()
        var t: Int64 = 0
        while (t < 16) {
            futures.add(spawn {
                var okCount: Int64 = 0
                var j: Int64 = 0
                while (j < 8) {
                    let c = TLSConfig()
                    c.ServerName = if (j % 3 == 0) { "s1.local" } else { "s2.local" }
                    c.InsecureSkipVerify = true
                    c.NextProtos = ArrayList<String>(["http/1.1"])
                    let (ok, _, _, _, _) = runSingleShortTlsClient(port, c)
                    if (ok) {
                        okCount += 1
                    }
                    j += 1
                }
                return okCount
            })
            t += 1
        }
        var sum: Int64 = 0
        for (f in futures) {
            sum += f.get()
        }
        @Assert(sum == total)
        @Assert(ClientSessionPoolSize() <= 256)
        ln.Close()
        ResetTlsPools()
        @Assert(TinySlabPool.Live() == tiny0)
        @Assert(SmallSlabPool.Live() == small0)
        @Assert(LargeSlabPool.Live() == large0)
        @Assert(RelaySlabPool.Live() == relay0)
    }
}

class StubKeyConn <: net.Conn {
    private let port: UInt16
    init(port: UInt16) {
        this.port = port
    }
    public func Read(_: Array<Byte>, _: Int64, _: Int64): (Int64, Option<Exception>) {
        return (0, None)
    }
    public func Write(_: Array<Byte>, _: Int64, length: Int64): (Int64, Option<Exception>) {
        return (length, None)
    }
    public func Close(): Unit {}
    public func LocalAddr(): net.Addr {
        return net.UDPAddr(netip.MustParseAddr("127.0.0.1"), this.port)
    }
    public func RemoteAddr(): net.Addr {
        return net.UDPAddr(netip.MustParseAddr("127.0.0.1"), this.port)
    }
    public func SetDeadline(_: Int64): Unit {}
    public func SetReadDeadline(_: Int64): Unit {}
    public func SetWriteDeadline(_: Int64): Unit {}
}
