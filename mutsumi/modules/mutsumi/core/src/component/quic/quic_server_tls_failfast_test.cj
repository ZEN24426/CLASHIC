package mutsumi_core.component.quic

import std.net.{IPAddress, IPSocketAddress}
import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.{Test, TestCase, Expect}

@Test
class QuicServerTlsFailFastTests {
    @TestCase
    func serverTlsRequireValidRejectsNullHandleWithClearError() {
        let t0 = DateTime.now()
        let s1 = QuicTlsServer("", "", "h3", "", false)
        var thrown1 = false
        try {
            s1.RequireValid()
        } catch (e: Exception) {
            thrown1 = true
            @Expect(e.message.contains("quic tls server unavailable"), true)
        } finally {
            s1.Close()
        }
        @Expect(thrown1, true)
        @Expect(s1.Valid(), false)
        // 重复 Close 幂等，不 panic。
        s1.Close()

        let s2 = QuicTlsServer.FromPem("not-a-cert", "not-a-key", "h3", "", false)
        var thrown2 = false
        try {
            s2.RequireValid()
        } catch (e: Exception) {
            thrown2 = true
            @Expect(e.message.contains("quic tls server unavailable"), true)
        } finally {
            s2.Close()
        }
        @Expect(thrown2, true)
        @Expect((DateTime.now() - t0).toMilliseconds() < 2000, true)
    }

    @TestCase
    func listenerStartFailsFastBeforeBindingSocketOrSpawningThreads() {
        let optsFile = QuicServerOptions()
        let bind = IPSocketAddress(IPAddress.parse("127.0.0.1"), UInt16(0))
        let l1 = QuicServerListener(bind, optsFile, QuicTestServerHandler())
        let t0 = DateTime.now()
        let e1 = l1.Start()
        let dt1 = (DateTime.now() - t0).toMilliseconds()
        @Expect(e1.isSome(), true)
        @Expect(e1.getOrThrow().message.contains("quic tls server unavailable"), true)
        @Expect(l1.Port(), UInt16(0))
        @Expect(dt1 < 2000, true)
        l1.Close()

        let optsPem = QuicServerOptions()
        optsPem.certPem = "bad-cert-pem"
        optsPem.keyPem = "bad-key-pem"
        let l2 = QuicServerListener(bind, optsPem, QuicTestServerHandler())
        let e2 = l2.Start()
        @Expect(e2.isSome(), true)
        @Expect(e2.getOrThrow().message.contains("quic tls server unavailable"), true)
        @Expect(l2.Port(), UInt16(0))
        l2.Close()
    }
}
