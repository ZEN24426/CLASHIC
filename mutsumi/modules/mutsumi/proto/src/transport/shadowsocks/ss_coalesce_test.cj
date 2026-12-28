package mutsumi_proto.transport.shadowsocks

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.io
import mutsumi_base.common.net

class SsMockAddr <: net.Addr {
    public func Network(): String { return "tcp" }
    public func toString(): String { return "127.0.0.1:8388" }
}

class SsRecordingConn <: net.Conn {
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
    public func LocalAddr(): net.Addr { return SsMockAddr() }
    public func RemoteAddr(): net.Addr { return SsMockAddr() }
    public func SetDeadline(t: Int64): Unit { let _ = t }
    public func SetReadDeadline(t: Int64): Unit { let _ = t }
    public func SetWriteDeadline(t: Int64): Unit { let _ = t }
}

@Test
class ShadowsocksFirstPacketCoalescingTests {
    @TestCase
    func aeadStreamConnWithHeaderCoalescesSaltHeaderAndPayload() {
        let names = ["AEAD_AES_128_GCM", "AEAD_AES_256_GCM", "AEAD_CHACHA20_POLY1305"]
        let sizes = [16, 32, 32]
        let socksHeader = WriteSocksTarget(SocksAtypDomain, "example.com".toArray(), UInt16(443))
        let payload = "GET / HTTP/1.1\r\nHost: example.com\r\n\r\n".toArray()

        for (i in 0..names.size) {
            let key = ssTestMakeKey(sizes[i], Int64(i + 51))
            let (cipher, perr) = PickCipher(names[i], key, "")
            @Assert(perr.isNone())

            let mock = SsRecordingConn()
            let (cc, cerr) = StreamConnWithHeader(cipher, mock, socksHeader)
            @Assert(cerr.isNone())
            // 构造期不发送 salt 或地址头
            @Assert(mock.writes.size == 0)

            let (n1, werr1) = cc.Write(payload, 0, payload.size)
            @Assert(werr1.isNone())
            @Assert(n1 == payload.size)
            // salt + 加密地址头 + 加密首帧载荷 合并为单次底层 Write
            @Assert(mock.writes.size == 1)

            // 用服务端视角解密验证明文与原 header + payload 逐字节一致
            let wire = mock.writes[0]
            let reader = cipher.StreamConn(SsRecordingConn(readData: wire))
            let decrypted = ssTestReadAll(reader, socksHeader.size + payload.size)
            let expected = Array<Byte>(socksHeader.size + payload.size, repeat: 0)
            expected[0..socksHeader.size] = socksHeader[0..socksHeader.size]
            expected[socksHeader.size..expected.size] = payload[0..payload.size]
            @Assert(ssTestToHex(decrypted) == ssTestToHex(expected))
        }
    }

    @TestCase
    func streamCipherConnWithHeaderCoalescesIvHeaderAndPayload() {
        let names = ["AES-128-CTR", "CHACHA20-IETF"]
        let sizes = [16, 32]
        let socksHeader = WriteSocksTarget(SocksAtypIPv4, [93, 184, 216, 34], UInt16(80))
        let payload = "hello-stream-coalesce".toArray()

        for (i in 0..names.size) {
            let key = ssTestMakeKey(sizes[i], Int64(i + 81))
            let (cipher, perr) = PickCipher(names[i], key, "")
            @Assert(perr.isNone())

            let mock = SsRecordingConn()
            let (cc, cerr) = StreamConnWithHeader(cipher, mock, socksHeader)
            @Assert(cerr.isNone())
            @Assert(mock.writes.size == 0)

            let (n1, werr1) = cc.Write(payload, 0, payload.size)
            @Assert(werr1.isNone())
            @Assert(n1 == payload.size)
            @Assert(mock.writes.size == 1)

            let reader = cipher.StreamConn(SsRecordingConn(readData: mock.writes[0]))
            let decrypted = ssTestReadAll(reader, socksHeader.size + payload.size)
            let expected = Array<Byte>(socksHeader.size + payload.size, repeat: 0)
            expected[0..socksHeader.size] = socksHeader[0..socksHeader.size]
            expected[socksHeader.size..expected.size] = payload[0..payload.size]
            @Assert(ssTestToHex(decrypted) == ssTestToHex(expected))
        }
    }

    @TestCase
    func aeadReadBeforeWriteAutoFlushesSaltAndHeader() {
        let key = ssTestMakeKey(32, 99)
        let (aead, aerr) = NewAesGcmCipher(key)
        @Assert(aerr.isNone())
        let socksHeader = WriteSocksTarget(SocksAtypIPv4, [127, 0, 0, 1], UInt16(22))
        let mock = SsRecordingConn()
        let cc = AeadConn(mock, aead, initialHeader: Some(socksHeader), readFlushWaitMs: 5)

        let buf = Array<Byte>(32, repeat: 0)
        // mock 读侧直接 EOF，但 Read 之前必须已自动将 salt+header 刷出 1 次
        let (_, rerr) = cc.Read(buf, 0, buf.size)
        @Assert(rerr.isSome())
        @Assert(mock.writes.size == 1)

        let reader = AeadConn(SsRecordingConn(readData: mock.writes[0]), aead)
        let decrypted = ssTestReadAll(reader, socksHeader.size)
        @Assert(ssTestToHex(decrypted) == ssTestToHex(socksHeader))
    }
}
