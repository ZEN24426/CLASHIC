package mutsumi_core.component.quic

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*

@Test
class QuicTlsSessionRaceTests {
    @TestCase
    func concurrentCloseAndOperationsStaySerialized() {
        let c = QuicTlsClient("127.0.0.1", "h3", false)
        var ops = ArrayList<Future<Unit>>()
        for (_ in 0..6) {
            ops.add(spawn {
                for (_ in 0..200) {
                    let _ = c.Handshake()
                    let _ = c.Feed(Array<Byte>(4, repeat: 7))
                    let _ = c.IsDone()
                    let _ = c.AlertCode()
                    let _ = c.TakeCrypto()
                    let _ = c.TakeSecrets()
                    let _ = c.TakePeerTransportParams()
                    let _ = c.ExportKeyingMaterial(Array<Byte>(1, repeat: 65), Array<Byte>(0, repeat: 0), 32)
                    let _ = c.SetTransportParams(Array<Byte>(0, repeat: 0))
                    sleep(Duration.microsecond * 200)
                }
            })
        }
        for (_ in 0..4) {
            ops.add(spawn {
                for (_ in 0..50) {
                    c.Close()
                    sleep(Duration.microsecond * 500)
                }
            })
        }
        for (f in ops) {
            f.get()
        }
        c.Close()
        @Expect(c.Valid(), false)
        @Expect(c.Handshake(), -1)
        @Expect(c.Feed(Array<Byte>(1, repeat: 1)), -1)
        @Expect(c.LastError().size >= 0, true)
    }

    @TestCase
    func lastErrorConcurrentWithCloseDoesNotCrash() {
        let c = QuicTlsClient("127.0.0.1", "h3", false)
        var ops = ArrayList<Future<Unit>>()
        for (_ in 0..8) {
            ops.add(spawn {
                for (_ in 0..500) {
                    let msg = c.LastError()
                    @Expect(msg.size >= 0, true)
                }
            })
        }
        for (_ in 0..4) {
            ops.add(spawn {
                c.Close()
            })
        }
        for (f in ops) {
            f.get()
        }
        @Expect(c.Valid(), false)
    }
}
