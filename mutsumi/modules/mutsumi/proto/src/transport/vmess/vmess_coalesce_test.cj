package mutsumi_proto.transport.vmess

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.crypto.{AES, ChaCha20Poly1305, GCM}
import mutsumi_base.common.io
import mutsumi_base.common.net
import mutsumi_base.common.utils.UUIDFromString

class VmessMockAddr <: net.Addr {
    public func Network(): String { return "tcp" }
    public func toString(): String { return "127.0.0.1:10086" }
}

class VmessRecordingConn <: net.Conn {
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
    public func LocalAddr(): net.Addr { return VmessMockAddr() }
    public func RemoteAddr(): net.Addr { return VmessMockAddr() }
    public func SetDeadline(t: Int64): Unit { let _ = t }
    public func SetReadDeadline(t: Int64): Unit { let _ = t }
    public func SetWriteDeadline(t: Int64): Unit { let _ = t }
}

func vmessBytesEq(a: Array<Byte>, b: Array<Byte>): Bool {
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

func vmessTestDst(): DstAddr {
    return DstAddr(udp: false, addrType: AtypIPv4, addr: [1, 1, 1, 1], port: UInt16(443))
}

func vmessTestRand33(): Array<Byte> {
    let r = Array<Byte>(33, repeat: 0)
    for (i in 0..33) {
        r[i] = UInt8((i * 13 + 7) & 0xff)
    }
    return r
}

@Test
class VmessFirstPacketCoalescingTests {
    @TestCase
    func aeadAndLegacyModesCoalesceHeaderAndFirstChunkIntoSingleWrite() {
        let uOpt = UUIDFromString("b831381d-6324-4d53-ad4f-8cda48b30811")
        @Assert(uOpt.isSome())
        let id = newID(uOpt.getOrThrow())
        let dst = vmessTestDst()
        let rand33 = vmessTestRand33()
        let reqIV = sliceOf(rand33, 0, 16)
        let reqKey = sliceOf(rand33, 16, 32)
        let payload = "GET / HTTP/1.1\r\nHost: example.com\r\n\r\n".toArray()
        let payload2 = "second-vmess-chunk".toArray()

        let modes: Array<(Byte, Bool)> = [
            (SecurityAES128GCM, true),
            (SecurityCHACHA20POLY1305, true),
            (SecurityNone, true),
            (SecurityAES128GCM, false),
            (SecurityNone, false)
        ]
        for ((sec, isAead) in modes) {
            let mock = VmessRecordingConn()
            let (vc, err) = newConnEx(mock, id, dst, sec, isAead,
                randSource: Some(rand33), timestamp: 1700000000)
            @Assert(err.isNone())
            // newConnEx 阶段不提前写头
            @Assert(mock.writes.size == 0)

            let (n1, werr1) = vc.Write(payload, 0, payload.size)
            @Assert(werr1.isNone())
            @Assert(n1 == payload.size)
            // 协议头 + 首帧数据合并为单次底层 conn.Write
            @Assert(mock.writes.size == 1)

            // 核验首帧尾部与独立编码的首分块完全一致（确认头+首块无截断/错位）
            let refMock = VmessRecordingConn()
            let refWriter: io.Writer = if (sec == SecurityNone) {
                ChunkWriter(refMock)
            } else if (sec == SecurityAES128GCM) {
                AeadWriter(refMock, GCM(AES(reqKey)), reqIV)
            } else {
                AeadWriter(refMock, ChaCha20Poly1305(chachaKeyFrom(reqKey)), reqIV)
            }
            let (rn, rerr) = refWriter.Write(payload, 0, payload.size)
            @Assert(rerr.isNone() && rn == payload.size && refMock.writes.size == 1)

            let wire = mock.writes[0]
            let expectedChunk = refMock.writes[0]
            @Assert(wire.size > expectedChunk.size)
            let tail = wire[(wire.size - expectedChunk.size)..wire.size].toArray()
            @Assert(vmessBytesEq(tail, expectedChunk))

            // 续写正常分块发送（第 2 次底层 Write）
            let (n2, werr2) = vc.Write(payload2, 0, payload2.size)
            @Assert(werr2.isNone() && n2 == payload2.size)
            @Assert(mock.writes.size == 2)
        }
    }

    @TestCase
    func readBeforeWriteAutoFlushesVmessHeaderWithoutDeadlock() {
        let uOpt = UUIDFromString("b831381d-6324-4d53-ad4f-8cda48b30811")
        @Assert(uOpt.isSome())
        let id = newID(uOpt.getOrThrow())
        let mock = VmessRecordingConn()
        let (vc, err) = newConnEx(mock, id, vmessTestDst(), SecurityAES128GCM, true,
            randSource: Some(vmessTestRand33()), timestamp: 1700000000)
        @Assert(err.isNone())
        @Assert(mock.writes.size == 0)

        let buf = Array<Byte>(32, repeat: 0)
        let (_, rerr) = vc.Read(buf, 0, buf.size)
        @Assert(rerr.isSome()) // mock 无服务端响应，读响应头返回 EOF
        // Read 之前必须已自动将 VMess 请求头刷出 1 次，避免服务端死等
        @Assert(mock.writes.size == 1)
        @Assert(mock.writes[0].size > 32)
    }
}
