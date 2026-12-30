package mutsumi_proto.transport.trojan

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.io
import mutsumi_base.common.net

class TrojanMockAddr <: net.Addr {
    public func Network(): String { return "tcp" }
    public func toString(): String { return "127.0.0.1:443" }
}

class TrojanRecordingConn <: net.Conn {
    public let writes: ArrayList<Array<Byte>> = ArrayList<Array<Byte>>()
    private let readData: Array<Byte>
    private var readOff: Int64 = 0

    init(readData!: Array<Byte> = Array<Byte>(0, repeat: 0)) {
        this.readData = readData
    }

    public func Read(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        if (readOff >= readData.size) {
            return (0, Some(io.EOFException()))
        }
        let avail = readData.size - readOff
        let n = if (length < avail) { length } else { avail }
        buffer[offset..(offset + n)] = readData[readOff..(readOff + n)]
        readOff += n
        return (n, None)
    }

    public func Write(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        let copy = Array<Byte>(length, repeat: 0)
        if (length > 0) {
            copy[0..length] = buffer[offset..(offset + length)]
        }
        writes.add(copy)
        return (length, None)
    }

    public func Close(): Unit {}
    public func LocalAddr(): net.Addr { return TrojanMockAddr() }
    public func RemoteAddr(): net.Addr { return TrojanMockAddr() }
    public func SetDeadline(t: Int64): Unit { let _ = t }
    public func SetReadDeadline(t: Int64): Unit { let _ = t }
    public func SetWriteDeadline(t: Int64): Unit { let _ = t }
}

func trojanBytesEq(a: Array<Byte>, b: Array<Byte>): Bool {
    if (a.size != b.size) {
        return false
    }
    for (i in 0..a.size) {
        if (a[i] != b[i]) {
            return false
        }
    }
    return true
}

@Test
class TrojanFirstPacketCoalescingTests {
    @TestCase
    func firstWriteCoalescesHeaderAndPayloadIntoSingleUnderlyingWrite() {
        let mock = TrojanRecordingConn()
        let key = Key("trojan-test-password")
        let socksAddr: Array<Byte> = [0x01, 1, 2, 3, 4, 0x01, 0xbb] // 1.2.3.4:443
        let sc = NewStreamConn(mock, key, CommandTCP, socksAddr)

        // 构造期不提前写头
        @Assert(mock.writes.size == 0)

        let payload1 = "GET / HTTP/1.1\r\nHost: example.com\r\n\r\n".toArray()
        let (n1, e1) = sc.Write(payload1, 0, payload1.size)
        @Assert(e1.isNone())
        @Assert(n1 == payload1.size)
        // 首次 Write 必须与协议头合并为单次底层 Write
        @Assert(mock.writes.size == 1)

        let expectedHeader = BuildHeader(key, CommandTCP, socksAddr)
        let expectedFirst = Array<Byte>(expectedHeader.size + payload1.size, repeat: 0)
        expectedFirst[0..expectedHeader.size] = expectedHeader[0..expectedHeader.size]
        expectedFirst[expectedHeader.size..expectedFirst.size] = payload1[0..payload1.size]
        @Assert(trojanBytesEq(mock.writes[0], expectedFirst))

        // 后续 Write 直接透传
        let payload2 = "second-frame".toArray()
        let (n2, e2) = sc.Write(payload2, 0, payload2.size)
        @Assert(e2.isNone())
        @Assert(n2 == payload2.size)
        @Assert(mock.writes.size == 2)
        @Assert(trojanBytesEq(mock.writes[1], payload2))
    }

    @TestCase
    func readBeforeWriteAutoFlushesHeaderWithoutDeadlock() {
        let banner = "SSH-2.0-OpenSSH_9.0\r\n".toArray()
        let mock = TrojanRecordingConn(readData: banner)
        let key = Key("trojan-banner-pass")
        let socksAddr: Array<Byte> = [0x01, 10, 0, 0, 1, 0x00, 0x16] // 10.0.0.1:22
        let expectedHeader = BuildHeader(key, CommandTCP, socksAddr)
        let sc = StreamConn(mock, expectedHeader, readFlushWaitMs: 5)

        let buf = Array<Byte>(64, repeat: 0)
        let (rn, rerr) = sc.Read(buf, 0, buf.size)
        @Assert(rerr.isNone())
        @Assert(rn == banner.size)
        @Assert(mock.writes.size == 1)
        @Assert(trojanBytesEq(mock.writes[0], expectedHeader))
        @Assert(trojanBytesEq(buf[0..rn].toArray(), banner))
    }
}
