package mutsumi_proto.transport.vless

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.net
import mutsumi_base.common.netip
import mutsumi_base.common.pool.{RawSlab, DefaultRawSlabPool, CopyArrayToRaw, CopyRawToArray}

private class C55VlessSlabPipe <: net.Conn & net.SlabConn {
    let inBytes: ArrayList<Byte> = ArrayList<Byte>()
    let written: ArrayList<Byte> = ArrayList<Byte>()
    private var pos: Int64 = 0

    init(resp: Array<Byte>) {
        for (b in resp) {
            inBytes.add(b)
        }
    }

    public func ReadSlab(slab: RawSlab): (Int64, Option<Exception>) {
        let avail = inBytes.size - pos
        if (avail <= 0) {
            return (0, Some(Exception("eof")))
        }
        var n = if (slab.size < avail) { slab.size } else { avail }
        if (n > 7) {
            n = 7 // 强制碎块读
        }
        let src = inBytes.toArray()
        CopyArrayToRaw(src, pos, slab.ptr, n)
        pos += n
        return (n, None)
    }

    public func WriteSlab(slab: RawSlab, length: Int64): Option<Exception> {
        for (i in 0..length) {
            written.add(UInt8(unsafe { (slab.ptr + i).read() }))
        }
        return None
    }

    public func PendingSlab(slab: RawSlab): (Int64, Option<Exception>) {
        let _ = slab
        return (0, None)
    }

    public func OnSpliced(n: Int64, asRead: Bool): Unit {
        let _ = n
        let _ = asRead
    }

    public func NativePeer(): Option<net.NativeTcpConn> { return None }

    public func Read(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        let avail = inBytes.size - pos
        if (avail <= 0) {
            return (0, Some(Exception("eof")))
        }
        let n = if (length < avail) { length } else { avail }
        for (i in 0..n) {
            buffer[offset + i] = inBytes[pos + i]
        }
        pos += n
        return (n, None)
    }

    public func Write(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        for (i in offset..(offset + length)) {
            written.add(buffer[i])
        }
        return (length, None)
    }

    public func Close(): Unit {}
    public func LocalAddr(): net.Addr { return net.UDPAddr(netip.MustParseAddr("127.0.0.1"), UInt16(443)) }
    public func RemoteAddr(): net.Addr { return net.UDPAddr(netip.MustParseAddr("127.0.0.1"), UInt16(443)) }
    public func SetDeadline(_: Int64): Unit {}
    public func SetReadDeadline(_: Int64): Unit {}
    public func SetWriteDeadline(_: Int64): Unit {}
}

private class C55VlessPlainPipe <: net.Conn {
    let inBytes: ArrayList<Byte> = ArrayList<Byte>()
    let written: ArrayList<Byte> = ArrayList<Byte>()
    private var pos: Int64 = 0

    init(resp: Array<Byte>) {
        for (b in resp) {
            inBytes.add(b)
        }
    }

    public func Read(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        let avail = inBytes.size - pos
        if (avail <= 0) {
            return (0, Some(Exception("eof")))
        }
        var n = if (length < avail) { length } else { avail }
        if (n > 13) {
            n = 13
        }
        for (i in 0..n) {
            buffer[offset + i] = inBytes[pos + i]
        }
        pos += n
        return (n, None)
    }

    public func Write(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        for (i in offset..(offset + length)) {
            written.add(buffer[i])
        }
        return (length, None)
    }

    public func Close(): Unit {}
    public func LocalAddr(): net.Addr { return net.UDPAddr(netip.MustParseAddr("127.0.0.1"), UInt16(443)) }
    public func RemoteAddr(): net.Addr { return net.UDPAddr(netip.MustParseAddr("127.0.0.1"), UInt16(443)) }
    public func SetDeadline(_: Int64): Unit {}
    public func SetReadDeadline(_: Int64): Unit {}
    public func SetWriteDeadline(_: Int64): Unit {}
}

func c55Pattern(base: Int64, n: Int64): Array<Byte> {
    let out = Array<Byte>(n, repeat: 0)
    for (i in 0..n) {
        out[i] = UInt8(((base + i) * 7) % 251)
    }
    return out
}

@Test
class C55VlessSlabTests {
    @TestCase
    func vlessConnSlabChainAndRoundtripOneMiBWithHeaderBoundaries() {
        // 服务端响应 [VERSION, 0] 预置在底层读流中
        let resp: Array<Byte> = [VERSION, UInt8(0)]
        let inner = C55VlessSlabPipe(resp)
        let dst = DstAddr(UDP: false, AddrType: ATYP_IPV4, Addr: [UInt8(10), UInt8(1), UInt8(2), UInt8(3)],
            Port: UInt16(8443), Mux: false)
        let vc = VlessConn(inner, Array<Byte>(16, { i => UInt8(i) }), None, dst)
        @Assert(net.SlabChain(vc).isSome())

        // 首包经 WriteSlab（触发请求头合并），随后多尺寸 WriteSlab（走零拷贝内层路径）
        let slab = DefaultRawSlabPool.Borrow()
        let total: Int64 = 1024 * 1024
        let first = 37
        let src1 = Array<Byte>(first, { i => UInt8((i * 11 + 3) % 256) })
        CopyArrayToRaw(src1, 0, slab.ptr, first)
        @Assert(vc.WriteSlab(slab, first).isNone())

        var off: Int64 = 0
        while (off < total) {
            var n = 16381
            if (n > total - off) {
                n = total - off
            }
            let chunk = c55Pattern(off, n)
            CopyArrayToRaw(chunk, 0, slab.ptr, n)
            @Assert(vc.WriteSlab(slab, n).isNone())
            off += n
        }
        @Assert(vc.WriteSlab(slab, slab.size + 1).isSome())
        // 请求头长度 = 1 + 16 + 1 + 1(cmd) + 2(port) + 1(atyp) + 4(ipv4) = 26
        let hdrLen: Int64 = 26
        @Assert(inner.written.size == hdrLen + first + total)
        for (i in 0..first) {
            @Assert(inner.written[hdrLen + i] == src1[i])
        }
        var checkOff: Int64 = 0
        while (checkOff < total) {
            @Assert(inner.written[hdrLen + first + checkOff] == UInt8(((checkOff * 7) % 251)))
            checkOff += 1
        }
        DefaultRawSlabPool.Release(slab)

        // ReadSlab 读取响应（精确消费 2 字节响应头，无预读丢失）
        let rslab = DefaultRawSlabPool.Borrow()
        let (rn, rerr) = vc.ReadSlab(rslab)
        @Assert(rn == 0 && rerr.isSome())
        DefaultRawSlabPool.Release(rslab)
    }

    @TestCase
    func vlessConnNonSlabInnerFallbackRoundtrip() {
        let resp: Array<Byte> = [VERSION, UInt8(0)]
        let inner = C55VlessPlainPipe(resp)
        let dst = DstAddr(UDP: false, AddrType: ATYP_IPV4, Addr: [UInt8(10), UInt8(1), UInt8(2), UInt8(3)],
            Port: UInt16(8443), Mux: false)
        let vc = VlessConn(inner, Array<Byte>(16, { i => UInt8(i) }), None, dst)
        @Assert(net.SlabChain(vc).isNone())

        let slab = DefaultRawSlabPool.Borrow()
        let first = 123
        let src1 = c55Pattern(0, first)
        CopyArrayToRaw(src1, 0, slab.ptr, first)
        @Assert(vc.WriteSlab(slab, first).isNone())

        let total: Int64 = 1024 * 1024 + 5
        var off: Int64 = 0
        while (off < total) {
            var n = 32768
            if (n > total - off) {
                n = total - off
            }
            let chunk = c55Pattern(first + off, n)
            CopyArrayToRaw(chunk, 0, slab.ptr, n)
            @Assert(vc.WriteSlab(slab, n).isNone())
            off += n
        }
        @Assert(inner.written.size == 26 + first + total)
        for (i in 0..first) {
            @Assert(inner.written[26 + i] == src1[i])
        }

        // 底层只有 2 字节响应头，随后追加业务数据再验证 ReadSlab 精确消费响应头且不吞业务字节
        for (i in 0..4096) {
            inner.inBytes.add(UInt8((i * 5) % 256))
        }
        var got = 0
        let out = Array<Byte>(4096, repeat: 0)
        while (got < 4096) {
            let (rn, rerr) = vc.ReadSlab(slab)
            if (rerr.isSome()) {
                @Assert(rn > 0)
            }
            if (rn > 0) {
                // 首次 ReadSlab 返回的数据紧跟在响应头后；可能跨多次调用拼满 4096
                CopyRawToArray(slab.ptr, out, got, rn)
                got += rn
            }
        }
        for (i in 0..4096) {
            @Assert(out[i] == UInt8((i * 5) % 256))
        }
        DefaultRawSlabPool.Release(slab)
    }
}
