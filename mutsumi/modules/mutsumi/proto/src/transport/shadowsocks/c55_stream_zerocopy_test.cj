package mutsumi_proto.transport.shadowsocks

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.net
import mutsumi_base.common.netip
import mutsumi_base.common.pool.{RawSlab, CopyArrayToRaw, CopyRawToArray}

// 内存 net.Conn：读侧按指定碎片尺寸序列吐出预装数据（模拟分片/粘包），写侧累积进 outBuf。
class C55MemNetConn <: net.Conn {
    let inBuf: ArrayList<Byte> = ArrayList<Byte>()
    let outBuf: ArrayList<Byte> = ArrayList<Byte>()
    private let fragments: Array<Int64>
    private var fragIdx: Int64 = 0
    private var pos: Int64 = 0

    init(inBytes: Array<Byte>, fragments!: Array<Int64> = [16384]) {
        for (b in inBytes) {
            inBuf.add(b)
        }
        this.fragments = if (fragments.size == 0) { [16384] } else { fragments }
    }

    public func Read(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        let avail = inBuf.size - pos
        if (avail <= 0 || length == 0) {
            return (0, Some(Exception("EOF")))
        }
        let cap = fragments[fragIdx % fragments.size]
        fragIdx += 1
        var n = if (length < avail) { length } else { avail }
        if (n > cap) {
            n = cap
        }
        for (i in 0..n) {
            buffer[offset + i] = inBuf[pos + i]
        }
        pos += n
        return (n, None)
    }

    public func Write(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        for (i in offset..(offset + length)) {
            outBuf.add(buffer[i])
        }
        return (length, None)
    }

    public func Close(): Unit {}
    public func LocalAddr(): net.Addr { return net.UDPAddr(netip.MustParseAddr("127.0.0.1"), UInt16(1)) }
    public func RemoteAddr(): net.Addr { return net.UDPAddr(netip.MustParseAddr("127.0.0.1"), UInt16(2)) }
    public func SetDeadline(_: Int64): Unit {}
    public func SetReadDeadline(_: Int64): Unit {}
    public func SetWriteDeadline(_: Int64): Unit {}
}

class C55SlabMemConn <: net.Conn & net.SlabConn & net.WithUpstream {
    let inner: C55MemNetConn

    init(inBytes: Array<Byte>) {
        inner = C55MemNetConn(inBytes)
    }

    public func ReadSlab(slab: RawSlab): (Int64, Option<Exception>) {
        if (slab.size == 0) {
            return (0, None)
        }
        let tmp = Array<Byte>(slab.size, repeat: 0)
        let (n, err) = inner.Read(tmp, 0, slab.size)
        if (n > 0) {
            CopyArrayToRaw(tmp, 0, slab.ptr, n)
        }
        return (n, err)
    }

    public func WriteSlab(slab: RawSlab, length: Int64): Option<Exception> {
        let tmp = Array<Byte>(length, repeat: 0)
        if (length > 0) {
            CopyRawToArray(slab.ptr, tmp, 0, length)
        }
        let (_, werr) = inner.Write(tmp, 0, length)
        return werr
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
        return inner.Read(buffer, offset, length)
    }

    public func Write(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        return inner.Write(buffer, offset, length)
    }

    public func Close(): Unit {}
    public func LocalAddr(): net.Addr { return inner.LocalAddr() }
    public func RemoteAddr(): net.Addr { return inner.RemoteAddr() }
    public func SetDeadline(t: Int64): Unit { inner.SetDeadline(t) }
    public func SetReadDeadline(t: Int64): Unit { inner.SetReadDeadline(t) }
    public func SetWriteDeadline(t: Int64): Unit { inner.SetWriteDeadline(t) }
    public func Upstream(): Any { return inner }
}

@Test
class C55ZeroCopyBoundaryTests {
    private func makePattern(size: Int64): Array<Byte> {
        return Array<Byte>(size, { i => UInt8(((i * 131) + 17) % 251) })
    }

    @TestCase
    func streamCipherInPlaceReadAndScratchWriteBoundaries() {
        let total: Int64 = 1024 * 1024 + 37
        let plain = makePattern(total)
        let chunks: Array<Int64> = [1, 7, 2, 8192, 13, 4096, 65536, 3, 1048576, 1024]
        let ciph = AesCtrCipher(Array<Byte>(16, { i => UInt8(i * 3 + 1) }))
        let iv = Array<Byte>(16, { i => UInt8(i * 7 + 5) })
        let wconn = C55MemNetConn([])
        let sw = StreamWriter(wconn, ciph.Encrypter(iv))

        var off: Int64 = 0
        var idx: Int64 = 0
        while (off < total) {
            var n = chunks[idx % chunks.size]
            if (n > total - off) {
                n = total - off
            }
            // 非零 offset + 前后哨兵
            let src = Array<Byte>(n + 11, repeat: 0x5A)
            src[5..(5 + n)] = plain[off..(off + n)]
            let (wn, werr) = sw.Write(src, 5, n)
            @Assert(werr.isNone() && wn == n)
            // 调用方源缓冲不能被原地异或污染
            for (j in 0..n) {
                @Assert(src[5 + j] == plain[off + j])
            }
            for (s in src[0..5]) {
                @Assert(s == 0x5A)
            }
            off += n
            idx += 1
        }
        @Assert(wconn.outBuf.size == total)

        // StreamWriter 只写加密流（IV 由外层 StreamConnWrapper 负责）；碎片+粘包混合吐出
        let cipherOnly = wconn.outBuf.toArray()
        let rconn = C55MemNetConn(cipherOnly, fragments: [1, 3, 17, 4096, 2, 65535, 8191])
        let sr = StreamReader(rconn, ciph.Decrypter(iv))
        let dst = Array<Byte>(total + 23, repeat: 0xA5)
        var roff: Int64 = 0
        var ridx: Int64 = 0
        while (roff < total) {
            var want = chunks[(ridx * 3 + 1) % chunks.size]
            if (want > total - roff) {
                want = total - roff
            }
            let start = 7 + roff
            // 用较大缓冲读（允许粘包），再核对精确字节
            let (rn, rerr) = sr.Read(dst, start, want)
            if (rerr.isSome()) {
                // StreamReader 在 r.Read 返回 err 时返回 (0, err)，此处 rconn 只在读尽时返回 EOF
                @Assert(roff == total)
                break
            }
            @Assert(rn > 0)
            roff += rn
            ridx += 1
        }
        @Assert(roff == total)
        for (i in 0..total) {
            if (dst[7 + i] != plain[i]) {
                @Assert(false)
            }
        }
        for (i in 0..7) {
            @Assert(dst[i] == 0xA5)
        }
        @Assert(dst[7 + total] == 0xA5)
    }

    @TestCase
    func ss2022WriterReaderOffsetSlicesMatchOneMiB() {
        let psk = Array<Byte>(16, { i => UInt8(i + 1) })
        let (mOpt, merr) = NewSS2022WithPassword("2022-blake3-aes-128-gcm", "AQEBAQEBAQEBAQEBAQEBAQ==")
        @Assert(merr.isNone())
        let m = mOpt.getOrThrow()
        let key = SessionKey2022(psk, psk, 16)
        let wconn = C55MemNetConn([])
        let ww = Writer2022(wconn, m.Constructor(key), Array<Byte>(12, repeat: 0))

        let sizes: Array<Int64> = [1, 2, 16383, 16384, 16385, 65536, 1048576]
        var expected: ArrayList<Byte> = ArrayList<Byte>()
        for (n in sizes) {
            let raw = makePattern(n)
            let padded = Array<Byte>(n + 19, repeat: 0xEE)
            padded[9..(9 + n)] = raw
            let (wn, werr) = ww.Write(padded[9..(9 + n)])
            @Assert(werr.isNone() && wn == n)
            for (b in raw) {
                expected.add(b)
            }
        }

        let enc = wconn.outBuf.toArray()
        let rconn = C55MemNetConn(enc, fragments: [1, 5, 37, 8192, 40960])
        let rr = Reader2022(rconn, m.Constructor(key), Array<Byte>(12, repeat: 0))
        let total = expected.size
        let out = Array<Byte>(total, repeat: 0)
        var got: Int64 = 0
        while (got < total) {
            let want = if (total - got < 12345) { total - got } else { 12345 }
            let (rn, rerr) = rr.Read(out, got, want)
            if (rerr.isSome() && rn == 0) {
                break
            }
            got += rn
        }
        @Assert(got == total)
        for (i in 0..total) {
            if (out[i] != expected[i]) {
                @Assert(false)
            }
        }
    }
}
