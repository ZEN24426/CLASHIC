package mutsumi_outbound.adapter.outbound_close_test

import std.unittest.*
import std.unittest.testmacro.{Test, TestCase, Expect}

import mutsumi_base.common.context
import mutsumi_contract.constant
import mutsumi_outbound.adapter.outbound.{TuicOption, NewTuic, Hysteria2Option, NewHysteria2}

@Test
class OutboundCloseTests {
    @TestCase
    func tuicCloseIsIdempotentAndRejectsNewConnections() {
        let opt = TuicOption()
        opt.Name = "test-tuic"
        opt.Server = "127.0.0.1"
        opt.Port = 443
        let (p, err) = NewTuic(opt)
        @Expect(err.isNone(), true)
        var closeThrew = false
        try {
            p.Close()
            p.Close()
        } catch (_: Exception) {
            closeThrew = true
        }
        @Expect(closeThrew, false)
        var dialThrew = false
        try {
            let _ = p.DialContext(context.Background(), constant.Metadata())
        } catch (_: Exception) {
            dialThrew = true
        }
        @Expect(dialThrew, true)
        var udpThrew = false
        try {
            let _ = p.ListenPacketContext(context.Background(), constant.Metadata())
        } catch (_: Exception) {
            udpThrew = true
        }
        @Expect(udpThrew, true)
    }

    @TestCase
    func hysteria2CloseIsIdempotentAndRejectsNewConnections() {
        let opt = Hysteria2Option()
        opt.Name = "test-hy2"
        opt.Server = "127.0.0.1"
        opt.Port = 443
        let (p, err) = NewHysteria2(opt)
        @Expect(err.isNone(), true)
        var closeThrew = false
        try {
            p.Close()
            p.Close()
        } catch (_: Exception) {
            closeThrew = true
        }
        @Expect(closeThrew, false)
        var dialThrew = false
        try {
            let _ = p.DialContext(context.Background(), constant.Metadata())
        } catch (_: Exception) {
            dialThrew = true
        }
        @Expect(dialThrew, true)
        var udpThrew = false
        try {
            let _ = p.ListenPacketContext(context.Background(), constant.Metadata())
        } catch (_: Exception) {
            udpThrew = true
        }
        @Expect(udpThrew, true)
    }
}
