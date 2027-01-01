package mutsumi_proto.transport.hysteria2

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*

@Test
class Hysteria2ReadIntoTests {
    @TestCase
    func readIntoWritesOffsetAndLeavesRemainderInQueue() {
        let client = Hysteria2Client(Hysteria2Options())
        let conn = Hysteria2TCPConn(client, 1)
        conn.responseParsed = true
        conn.buffer.Add(Array<Byte>(10, { i => UInt8(i + 1) }))

        let dst = Array<Byte>(24, repeat: 0xEE)
        @Expect(conn.ReadInto(dst, 4, 4), 4)
        for (i in 0..24) {
            let want: UInt8 = if (i >= 4 && i < 8) { UInt8(i - 3) } else { 0xEE }
            @Expect(dst[i], want)
        }
        @Expect(conn.buffer.Size(), 6)

        @Expect(conn.ReadInto(dst, 0, 20), 6)
        for (i in 0..6) {
            @Expect(dst[i], UInt8(i + 5))
        }
        @Expect(conn.ReadInto(dst, 0, 20), 0)
        @Expect(conn.ReadInto(dst, -1, 5) >= 0, true)
        conn.Close()
        client.Close()
    }

    @TestCase
    func concurrentReadIntoIsZeroLossAndReadReturnsIndependentArrays() {
        let client = Hysteria2Client(Hysteria2Options())
        let conn = Hysteria2TCPConn(client, 3)
        conn.responseParsed = true
        var expectedSum: Int64 = 0
        for (c in 0..200) {
            let buf = Array<Byte>(512, { i => UInt8((i + c) % 250 + 1) })
            for (b in buf) {
                expectedSum += Int64(b)
            }
            conn.buffer.Add(buf)
        }
        let futures = ArrayList<Future<Int64>>()
        for (_ in 0..4) {
            futures.add(spawn {
                let localDst = Array<Byte>(1024, repeat: 0)
                var sum: Int64 = 0
                for (_ in 0..200) {
                    let n = conn.ReadInto(localDst, 7, 800)
                    if (n <= 0) {
                        break
                    }
                    for (i in 0..n) {
                        sum += Int64(localDst[7 + i])
                    }
                    for (i in 0..1024) {
                        localDst[i] = 0xFF
                    }
                }
                sum
            })
        }
        var totalGot: Int64 = 0
        for (f in futures) {
            totalGot += f.get()
        }
        @Expect(conn.buffer.Size(), 0)
        @Expect(totalGot, expectedSum)

        conn.buffer.Add(Array<Byte>(16, repeat: 7))
        let r1 = conn.Read().getOrThrow()
        r1[0] = 0
        conn.buffer.Add(Array<Byte>(16, repeat: 9))
        let r2 = conn.Read().getOrThrow()
        @Expect(r2[0], UInt8(9))
        @Expect(r1[0], UInt8(0))
        conn.Close()
        client.Close()
    }

}
