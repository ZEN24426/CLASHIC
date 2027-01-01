package mutsumi_outbound.adapter.outbound_close_test

import std.sync.AtomicInt64
import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.{Test, TestCase, Expect}

import mutsumi_outbound.adapter.outbound.{Hysteria2Option, NewHysteria2, TuicOption, NewTuic}
import mutsumi_proto.transport.hysteria2 as hy
import mutsumi_proto.transport.tuic as tuic

@Test
class QuicSessionResetTests {
    @TestCase
    func protoQuicClientsConcurrentCloseIsIdempotent() {
        let ho = hy.Hysteria2Options()
        ho.server = "127.0.0.1"
        ho.port = UInt16(1)
        let hc = hy.Hysteria2Client(ho)

        let to = tuic.TuicClientOptions()
        to.server = "127.0.0.1"
        to.port = UInt16(1)
        let tc = tuic.TuicClient(to)

        let done = AtomicInt64(0)
        for (_ in 0..8) {
            spawn {
                for (_ in 0..50) {
                    hc.Close()
                    tc.Close()
                }
                let _ = done.fetchAdd(1)
            }
        }
        let start = DateTime.now()
        while (done.load() < 8 && (DateTime.now() - start).toMilliseconds() < 10000) {
            sleep(Duration.millisecond * 2)
        }
        @Expect(done.load(), 8)
        @Expect(hc.IsAlive(), false)
        @Expect(tc.IsAlive(), false)
    }

    @TestCase
    func adapterResetSessionKeepsAdapterOpenAndCloseStaysClosed() {
        let opt = Hysteria2Option()
        opt.Server = "127.0.0.1"
        opt.Port = 1
        opt.Password = "p"
        let (h, err) = NewHysteria2(opt)
        @Expect(err.isNone(), true)
        for (_ in 0..20) {
            h.ResetSession()
        }
        @Expect(h.IsClosed(), false)
        h.Close()
        h.ResetSession()
        @Expect(h.IsClosed(), true)

        let topt = TuicOption()
        topt.Server = "127.0.0.1"
        topt.Port = 1
        let (t, terr) = NewTuic(topt)
        @Expect(terr.isNone(), true)
        for (_ in 0..20) {
            t.ResetSession()
        }
        @Expect(t.IsClosed(), false)
        t.Close()
        t.ResetSession()
        @Expect(t.IsClosed(), true)
    }
}
