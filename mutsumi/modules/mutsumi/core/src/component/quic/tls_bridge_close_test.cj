package mutsumi_core.component.quic

import std.unittest.*
import std.unittest.testmacro.*

class NullHandleTlsSession <: QuicTlsSession {
    init() {
        super()
    }
}

@Test
class QuicTlsSessionCloseTests {
    @TestCase
    func nullHandleSessionIsSafeAndCloseIsIdempotent() {
        let s = NullHandleTlsSession()
        @Expect(s.Valid(), false)
        s.Close()
        s.Close()
        @Expect(s.Valid(), false)
        @Expect(s.Feed(Array<Byte>(2, repeat: 1)), -1)
        @Expect(s.Handshake(), -1)
        @Expect(s.AlertCode(), 0)
        @Expect(s.IsDone(), false)
        @Expect(s.SetTransportParams(Array<Byte>(0, repeat: 0)), false)
        @Expect(s.ExportKeyingMaterial(Array<Byte>(1, repeat: 65), Array<Byte>(0, repeat: 0), 32).isNone(), true)
        @Expect(s.TakeCrypto().size, 0)
        @Expect(s.TakeSecrets().size, 0)
        @Expect(s.TakePeerTransportParams().isNone(), true)
    }

    @TestCase
    func closedRealSessionRejectsOperations() {
        let label = Array<Byte>(1, repeat: 65)
        let empty = Array<Byte>(0, repeat: 0)
        let c = QuicTlsClient("127.0.0.1", "h3", false)
        if (c.Valid()) {
            c.Close()
            c.Close()
            @Expect(c.Valid(), false)
            @Expect(c.Feed(Array<Byte>(2, repeat: 1)), -1)
            @Expect(c.Handshake(), -1)
            @Expect(c.AlertCode(), 0)
            @Expect(c.IsDone(), false)
            @Expect(c.SetTransportParams(empty), false)
            @Expect(c.ExportKeyingMaterial(label, empty, 32).isNone(), true)
            @Expect(c.TakeCrypto().size, 0)
            @Expect(c.TakeSecrets().size, 0)
            @Expect(c.TakePeerTransportParams().isNone(), true)
        } else {
            c.Close()
            c.Close()
            @Expect(c.Valid(), false)
            @Expect(c.ExportKeyingMaterial(label, empty, 32).isNone(), true)
            @Expect(c.TakeCrypto().size, 0)
        }
    }
}
