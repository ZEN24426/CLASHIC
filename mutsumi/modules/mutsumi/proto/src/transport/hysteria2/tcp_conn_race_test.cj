package mutsumi_proto.transport.hysteria2

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*

@Test
class Hysteria2TCPConnConcurrencyTests {
    @TestCase
    func concurrentReadWriteCloseWriteAndCloseAreSafe() {
        let client = Hysteria2Client(Hysteria2Options())
        let conn = Hysteria2TCPConn(client, 1)
        @Expect(conn.Write(Array<Byte>(16, repeat: 3)), false)

        var futures = ArrayList<Future<Unit>>()
        for (_ in 0..4) {
            futures.add(spawn {
                for (_ in 0..100) {
                    match (conn.Read()) {
                        case Some(data) => @Expect(data.size >= 0, true)
                        case None => @Expect(false, true)
                    }
                    let _ = conn.Write(Array<Byte>(32, repeat: 5))
                }
            })
        }
        for (_ in 0..4) {
            futures.add(spawn {
                for (_ in 0..50) {
                    conn.CloseWrite()
                    conn.CloseWrite()
                }
            })
        }
        sleep(Duration.millisecond * 20)
        for (_ in 0..4) {
            futures.add(spawn {
                conn.Close()
                conn.Close()
            })
        }
        for (f in futures) {
            f.get()
        }

        conn.CloseWrite()
        conn.Close()
        @Expect(conn.Write(Array<Byte>(8, repeat: 1)), false)
        match (conn.Read()) {
            case Some(data) => @Expect(data.size, 0)
            case None => @Expect(false, true)
        }
        client.Close()
    }

    @TestCase
    func closeWriteIsIdempotentAndDoesNotCloseClient() {
        let client = Hysteria2Client(Hysteria2Options())
        let conn = Hysteria2TCPConn(client, 5)
        conn.CloseWrite()
        conn.CloseWrite()
        @Expect(conn.Write(Array<Byte>(4, repeat: 9)), false)
        // 未连接真实 QUIC 时 Read 返回结束态空数组而非 None/异常。
        match (conn.Read()) {
            case Some(data) => @Expect(data.size, 0)
            case None => @Expect(false, true)
        }
        conn.Close()
        @Expect(conn.Write(Array<Byte>(4, repeat: 9)), false)
        client.Close()
    }
}
