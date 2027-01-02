package mutsumi_base.common.net

import std.net.{IPAddress, IPSocketAddress, OptionLevel, OptionName, SocketAddress, SocketTimeoutException, TcpServerSocket, TcpSocket}
import std.sync.Mutex
import std.time.DateTime
import mutsumi_base.common.netip
import mutsumi_base.common.pool.{CopyArrayToRaw, CopyRawToArray, RawSlab}

// 仅在非 Windows 目标引用 Windows 专用导入，避免未用导入告警且不影响包依赖扫描。
@When[os != "Windows"]
public func _winOnlyImportAnchor(_: IPAddress, _: IPSocketAddress, _: SocketAddress, _: SocketTimeoutException, _: TcpServerSocket, _: TcpSocket, _: Mutex, _: DateTime, _: netip.Addr, _: RawSlab): Unit {
    let _: (Array<Byte>, Int64, CPointer<UInt8>, Int64) -> Unit = CopyArrayToRaw
    let _: (CPointer<UInt8>, Array<Byte>, Int64, Int64) -> Unit = CopyRawToArray
    let _: Int32 = OptionLevel.SOCKET
    let _: Int32 = OptionName.SO_KEEPALIVE
}
@When[os == "Windows"]
public let NtcSolIp: Int32 = 0
@When[os == "Windows"]
public let NtcIpTransparent: Int32 = 0
@When[os == "Windows"]
public let NtcSolIpv6: Int32 = 41
@When[os == "Windows"]
public let NtcIpv6Transparent: Int32 = 0
@When[os == "Windows"]
public let NtcSoMark: Int32 = 0
@When[os == "Windows"]
let winIpprotoTcp: Int32 = 6
@When[os == "Windows"]
let winTcpNoDelay: Int32 = 1

@When[os == "Windows"]
func toWinIPAddr(ip: netip.Addr): IPAddress {
    return IPAddress.parse(ip.toString())
}

@When[os == "Windows"]
func fromWinSockAddr(sa: SocketAddress): UDPAddr {
    match (sa) {
        case ipsa: IPSocketAddress =>
            match (netip.ParseAddr(ipsa.address.toString())) {
                case Some(a) => return UDPAddr(a, ipsa.port)
                case None => return UDPAddr(netip.MustParseAddr("0.0.0.0"), ipsa.port)
            }
        case _ =>
            return UDPAddr(netip.MustParseAddr("0.0.0.0"), 0)
    }
}

@When[os == "Windows"]
func winDeadlineDuration(deadlineMs: Int64): Option<Duration> {
    if (deadlineMs <= 0) {
        return None
    }
    let nowMs = DateTime.now().toUnixTimeStamp().toMilliseconds()
    let rem = deadlineMs - nowMs
    if (rem <= 0) {
        return Some(Duration.millisecond)
    }
    return Some(Duration.millisecond * rem)
}

@When[os == "Windows"]
public func NtcCreateSocket(_: netip.Addr): (Int32, Option<Exception>) {
    return (-1, Some(Exception("raw POSIX fd socket not used on Windows; use NativeTcp.Dial/Listen")))
}

@When[os == "Windows"]
public func NtcCloseRaw(_: Int32): Unit {}

@When[os == "Windows"]
public func NtcSetInt(_: Int32, _: Int32, _: Int32, _: Int32): Option<Exception> { return None }

@When[os == "Windows"]
public func NtcBindDevice(_: Int32, _: String): Option<Exception> { return None }

@When[os == "Windows"]
public func NtcBind(_: Int32, _: netip.Addr, _: UInt16): Option<Exception> {
    return Some(Exception("raw NtcBind not supported on Windows"))
}

@When[os == "Windows"]
public func NtcListen(_: Int32, _: Int32): Option<Exception> {
    return Some(Exception("raw NtcListen not supported on Windows"))
}

@When[os == "Windows"]
public func NtcConnect(_: Int32, _: netip.Addr, _: UInt16, _: Int64): (Option<EpollSlot>, Option<Exception>) {
    return (None, Some(Exception("raw NtcConnect not supported on Windows")))
}

@When[os == "Windows"]
public func NtcLocalAddr(_: Int32): UDPAddr {
    return UDPAddr(netip.MustParseAddr("0.0.0.0"), 0)
}

@When[os == "Windows"]
public func NtcRemoteAddr(_: Int32): UDPAddr {
    return UDPAddr(netip.MustParseAddr("0.0.0.0"), 0)
}

@When[os == "Windows"]
public func NtcGetOriginalDst(_: Int32): Option<String> { return None }

@When[os == "Windows"]
public func NtcEnableTransparent(_: Int32): Unit {}

@When[os == "Windows"]
public class NativeTcpConn <: Conn & WriteCloser & SlabConn {
    private let sock: TcpSocket
    private let mu: Mutex = Mutex()
    private var closed: Bool = false
    // Separate locks & scratch buffers for full-duplex ReadSlab/WriteSlab (read and write never contend).
    private let readMu: Mutex = Mutex()
    private let writeMu: Mutex = Mutex()
    private var readBuf: Array<Byte> = Array<Byte>(0, repeat: 0)
    private var writeBuf: Array<Byte> = Array<Byte>(0, repeat: 0)

    public init(fd: Int32, slot: EpollSlot) {
        let _ = fd
        let _ = slot
        throw Exception("NativeTcpConn(fd, slot) is not supported on Windows")
    }

    init(sock: TcpSocket) {
        this.sock = sock
        try {
            this.sock.setSocketOptionIntNative(winIpprotoTcp, winTcpNoDelay, 1)
        } catch (_: Exception) {}
        try {
            this.sock.setSocketOptionBool(OptionLevel.SOCKET, OptionName.SO_KEEPALIVE, true)
        } catch (_: Exception) {}
    }

    public func Fd(): Int32 { return -1 }

    public func PeekIdleNonBlocking(): Int64 { return 1 }

    private func ensureReadBufLocked(need: Int64): Array<Byte> {
        if (this.readBuf.size < need) {
            this.readBuf = Array<Byte>(need, repeat: 0)
        }
        return this.readBuf
    }

    private func ensureWriteBufLocked(need: Int64): Array<Byte> {
        if (this.writeBuf.size < need) {
            this.writeBuf = Array<Byte>(need, repeat: 0)
        }
        return this.writeBuf
    }

    public func ReadSlab(slab: RawSlab): (Int64, Option<Exception>) {
        if (slab.size <= 0) {
            return (0, None)
        }
        this.readMu.lock()
        try {
            let tmp = this.ensureReadBufLocked(slab.size)
            let (n, err) = this.Read(tmp, 0, slab.size)
            if (n > 0) {
                CopyArrayToRaw(tmp, 0, slab.ptr, n)
            }
            return (n, err)
        } finally {
            this.readMu.unlock()
        }
    }

    public func WriteSlab(slab: RawSlab, length: Int64): Option<Exception> {
        if (length <= 0) {
            return None
        }
        this.writeMu.lock()
        try {
            let tmp = this.ensureWriteBufLocked(length)
            CopyRawToArray(slab.ptr, tmp, 0, length)
            let (_, err) = this.Write(tmp, 0, length)
            return err
        } finally {
            this.writeMu.unlock()
        }
    }

    public func ReadRaw(ptr: CPointer<UInt8>, maxLen: Int64): (Int64, Option<Exception>) {
        if (maxLen <= 0 || ptr.isNull()) {
            return (0, None)
        }
        this.readMu.lock()
        try {
            let tmp = this.ensureReadBufLocked(maxLen)
            let (n, err) = this.Read(tmp, 0, maxLen)
            if (n > 0) {
                CopyArrayToRaw(tmp, 0, ptr, n)
            }
            return (n, err)
        } finally {
            this.readMu.unlock()
        }
    }

    public func WriteRaw(ptr: CPointer<UInt8>, len: Int64): Option<Exception> {
        if (len <= 0 || ptr.isNull()) {
            return None
        }
        this.writeMu.lock()
        try {
            let tmp = this.ensureWriteBufLocked(len)
            CopyRawToArray(ptr, tmp, 0, len)
            let (_, err) = this.Write(tmp, 0, len)
            return err
        } finally {
            this.writeMu.unlock()
        }
    }

    public func SpliceInto(_: NativeTcpConn): (Int64, Option<Exception>, Bool) {
        return (0, None, false)
    }

    public func SpliceN(_: NativeTcpConn, _: Int64): (Int64, Option<Exception>, Bool) {
        return (0, None, false)
    }

    public func NativePeer(): Option<NativeTcpConn> { return Some(this) }

    public func PendingSlab(_: RawSlab): (Int64, Option<Exception>) { return (0, None) }

    public func OnSpliced(_: Int64, _: Bool): Unit {}

    public func Read(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        if (length <= 0) {
            return (0, None)
        }
        try {
            let slice = buffer[offset..(offset + length)]
            let n = this.sock.read(slice)
            return (n, None)
        } catch (_: SocketTimeoutException) {
            return (0, Some(NetTimeoutException("read timeout")))
        } catch (e: Exception) {
            return (0, Some(e))
        }
    }

    public func Write(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        if (length <= 0) {
            return (0, None)
        }
        try {
            let slice = buffer[offset..(offset + length)]
            this.sock.write(slice)
            return (length, None)
        } catch (_: SocketTimeoutException) {
            return (0, Some(NetTimeoutException("write timeout")))
        } catch (e: Exception) {
            return (0, Some(e))
        }
    }

    public func CloseWrite(): Unit {
        this.Close()
    }

    public func Close(): Unit {
        this.mu.lock()
        let already = this.closed
        this.closed = true
        this.mu.unlock()
        if (!already) {
            try { this.sock.close() } catch (_: Exception) {}
        }
    }

    public func LocalAddr(): Addr {
        try { return fromWinSockAddr(this.sock.localAddress) } catch (_: Exception) { return UDPAddr(netip.MustParseAddr("0.0.0.0"), 0) }
    }

    public func RemoteAddr(): Addr {
        try { return fromWinSockAddr(this.sock.remoteAddress) } catch (_: Exception) { return UDPAddr(netip.MustParseAddr("0.0.0.0"), 0) }
    }

    public func SetDeadline(t: Int64): Unit {
        this.SetReadDeadline(t)
        this.SetWriteDeadline(t)
    }

    public func SetReadDeadline(t: Int64): Unit {
        try { this.sock.readTimeout = winDeadlineDuration(t) } catch (_: Exception) {}
    }

    public func SetWriteDeadline(t: Int64): Unit {
        try { this.sock.writeTimeout = winDeadlineDuration(t) } catch (_: Exception) {}
    }
}

@When[os == "Windows"]
public class NativeTcpListener <: Listener {
    private let srv: TcpServerSocket
    private let mu: Mutex = Mutex()
    private var closed: Bool = false

    public init(fd: Int32, slot: EpollSlot) {
        let _ = fd
        let _ = slot
        throw Exception("NativeTcpListener(fd, slot) is not supported on Windows")
    }

    init(srv: TcpServerSocket) {
        this.srv = srv
    }

    public func Accept(): Conn {
        while (true) {
            this.mu.lock()
            let isClosed = this.closed
            this.mu.unlock()
            if (isClosed) {
                throw Exception("listener closed")
            }
            try {
                let client = this.srv.accept(timeout: Duration.millisecond * 200)
                return NativeTcpConn(client)
            } catch (_: SocketTimeoutException) {
                continue
            }
        }
        throw Exception("listener closed")
    }

    public func Addr(): AddrT {
        try { return fromWinSockAddr(this.srv.localAddress) } catch (_: Exception) { return UDPAddr(netip.MustParseAddr("0.0.0.0"), 0) }
    }

    public func Close(): Unit {
        this.mu.lock()
        let already = this.closed
        this.closed = true
        this.mu.unlock()
        if (!already) {
            try { this.srv.close() } catch (_: Exception) {}
        }
    }
}

@When[os == "Windows"]
public class NativeTcp {
    public static func Dial(ip: netip.Addr, port: UInt16, timeoutMs: Int64,
        _: String, _: Int32): (Option<NativeTcpConn>, Option<Exception>) {
        try {
            let remote = IPSocketAddress(toWinIPAddr(ip), port)
            let sock = TcpSocket(remote)
            if (timeoutMs > 0) {
                sock.connect(timeout: Duration.millisecond * timeoutMs)
            } else {
                sock.connect()
            }
            return (Some(NativeTcpConn(sock)), None)
        } catch (e: Exception) {
            return (None, Some(e))
        }
    }

    public static func Listen(ip: netip.Addr, port: UInt16, reuseAddr: Bool,
        _: String, _: Int32, backlog: Int32): (Option<NativeTcpListener>, Option<Exception>) {
        try {
            let _ = reuseAddr
            let addr = IPSocketAddress(toWinIPAddr(ip), port)
            let srv = TcpServerSocket(bindAt: addr)
            srv.backlogSize = if (backlog > 0) { Int64(backlog) } else { 128 }
            srv.bind()
            return (Some(NativeTcpListener(srv)), None)
        } catch (e: Exception) {
            return (None, Some(e))
        }
    }
}
