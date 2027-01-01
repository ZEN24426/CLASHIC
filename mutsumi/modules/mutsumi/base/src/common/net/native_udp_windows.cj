package mutsumi_base.common.net

import std.convert.*
import std.net.{IPAddress, IPSocketAddress, SocketAddress, SocketTimeoutException, UdpSocket}
import std.sync.Mutex
import std.time.DateTime
import mutsumi_base.common.netip

// 仅在非 Windows 目标引用 Windows 专用导入，避免未用导入告警且不影响包依赖扫描。
@When[os != "Windows"]
public func _winOnlyImportAnchor(_: IPAddress, _: IPSocketAddress, _: SocketAddress, _: SocketTimeoutException, _: UdpSocket, _: Mutex, _: DateTime, _: netip.Addr): Unit {
    let _ = UInt16.parse("0")
}
@When[os == "Windows"]
func winUdpDeadline(deadlineMs: Int64): Option<Duration> {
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
func winUdpToAddr(sa: SocketAddress): UDPAddr {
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
let winSolSocket: Int32 = 0xFFFF
@When[os == "Windows"]
let winSoSndBuf: Int32 = 0x1001
@When[os == "Windows"]
let winSoRcvBuf: Int32 = 0x1002

@When[os == "Windows"]
public class NativeUdp <: Conn & PacketConn {
    private let sock: UdpSocket
    private let mu: Mutex = Mutex()
    private var closed: Bool = false
    private var readDeadlineMs: Int64 = 0
    private var lastReadTimeoutMs: Int64 = -1

    init(sock: UdpSocket) {
        this.sock = sock
        try {
            this.sock.setSocketOptionIntNative(winSolSocket, winSoRcvBuf, 4194304)
        } catch (_: Exception) {
            try { this.sock.setSocketOptionIntNative(winSolSocket, winSoRcvBuf, 2097152) } catch (_: Exception) {}
        }
        try {
            this.sock.setSocketOptionIntNative(winSolSocket, winSoSndBuf, 4194304)
        } catch (_: Exception) {
            try { this.sock.setSocketOptionIntNative(winSolSocket, winSoSndBuf, 2097152) } catch (_: Exception) {}
        }
    }

    private func ensureReceiveTimeoutMs(ms: Int64): Unit {
        if (this.lastReadTimeoutMs != ms) {
            this.sock.receiveTimeout = Some(Duration.millisecond * ms)
            this.lastReadTimeoutMs = ms
        }
    }

    public static func Bind(ip: netip.Addr, port: UInt16, _: Bool,
        _: Int32): (Option<NativeUdp>, Option<Exception>) {
        try {
            let bindAddr = IPSocketAddress(IPAddress.parse(ip.toString()), port)
            let s = UdpSocket(bindAt: bindAddr)
            s.bind()
            return (Some(NativeUdp(s)), None)
        } catch (e: Exception) {
            return (None, Some(e))
        }
    }

    public func Connect(ip: netip.Addr, port: UInt16): Option<Exception> {
        try {
            this.sock.connect(IPSocketAddress(IPAddress.parse(ip.toString()), port))
            return None
        } catch (e: Exception) {
            return Some(e)
        }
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

    public func Read(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        if (length <= 0) {
            return (0, None)
        }
        while (true) {
            this.mu.lock()
            let isClosed = this.closed
            let dl = this.readDeadlineMs
            this.mu.unlock()
            if (isClosed) {
                return (0, Some(Exception("udp socket closed")))
            }
            let sliceMs: Int64 = if (dl > 0) {
                let rem = dl - DateTime.now().toUnixTimeStamp().toMilliseconds()
                if (rem <= 0) {
                    return (0, Some(NetTimeoutException("udp read timeout")))
                }
                if (rem < 200) { rem } else { 200 }
            } else {
                200
            }
            try {
                this.ensureReceiveTimeoutMs(sliceMs)
                let slice = buffer[offset..(offset + length)]
                let n = this.sock.receive(slice)
                return (n, None)
            } catch (_: SocketTimeoutException) {
                if (dl > 0 && DateTime.now().toUnixTimeStamp().toMilliseconds() >= dl) {
                    return (0, Some(NetTimeoutException("udp read timeout")))
                }
                continue
            } catch (e: Exception) {
                return (0, Some(e))
            }
        }
        return (0, Some(Exception("udp socket closed")))
    }

    public func Write(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        if (length <= 0) {
            return (0, None)
        }
        try {
            let slice = buffer[offset..(offset + length)]
            this.sock.send(slice)
            return (length, None)
        } catch (_: SocketTimeoutException) {
            return (0, Some(NetTimeoutException("udp write timeout")))
        } catch (e: Exception) {
            return (0, Some(e))
        }
    }

    public func ReadFrom(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Addr, Option<Exception>) {
        let zeroAddr = UDPAddr(netip.MustParseAddr("0.0.0.0"), 0)
        if (length <= 0) {
            return (0, zeroAddr, None)
        }
        while (true) {
            this.mu.lock()
            let isClosed = this.closed
            let dl = this.readDeadlineMs
            this.mu.unlock()
            if (isClosed) {
                return (0, zeroAddr, Some(Exception("udp socket closed")))
            }
            let sliceMs: Int64 = if (dl > 0) {
                let rem = dl - DateTime.now().toUnixTimeStamp().toMilliseconds()
                if (rem <= 0) {
                    return (0, zeroAddr, Some(NetTimeoutException("udp receiveFrom timeout")))
                }
                if (rem < 200) { rem } else { 200 }
            } else {
                200
            }
            try {
                this.ensureReceiveTimeoutMs(sliceMs)
                let slice = buffer[offset..(offset + length)]
                let (from, n) = this.sock.receiveFrom(slice)
                return (n, winUdpToAddr(from), None)
            } catch (_: SocketTimeoutException) {
                if (dl > 0 && DateTime.now().toUnixTimeStamp().toMilliseconds() >= dl) {
                    return (0, zeroAddr, Some(NetTimeoutException("udp receiveFrom timeout")))
                }
                continue
            } catch (e: Exception) {
                return (0, zeroAddr, Some(e))
            }
        }
        return (0, zeroAddr, Some(Exception("udp socket closed")))
    }

    public func WriteTo(buffer: Array<Byte>, offset: Int64, length: Int64, addr: Addr): (Int64, Option<Exception>) {
        if (length <= 0) {
            return (0, None)
        }
        try {
            let slice = buffer[offset..(offset + length)]
            let target = match (addr) {
                case u: UDPAddr => IPSocketAddress(IPAddress.parse(u.IP.toString()), u.Port)
                case _ =>
                    let s = addr.toString()
                    let hp = SplitHostPort(s)
                    IPSocketAddress(IPAddress.parse(hp.Host), UInt16.parse(hp.Port))
            }
            this.sock.sendTo(target, slice)
            return (length, None)
        } catch (e: Exception) {
            return (0, Some(e))
        }
    }

    public func LocalAddr(): Addr {
        try { return winUdpToAddr(this.sock.localAddress) } catch (_: Exception) { return UDPAddr(netip.MustParseAddr("0.0.0.0"), 0) }
    }

    public func RemoteAddr(): Addr {
        try {
            match (this.sock.remoteAddress) {
                case Some(ra) => return winUdpToAddr(ra)
                case None => return UDPAddr(netip.MustParseAddr("0.0.0.0"), 0)
            }
        } catch (_: Exception) {
            return UDPAddr(netip.MustParseAddr("0.0.0.0"), 0)
        }
    }

    public func SetDeadline(t: Int64): Unit {
        this.SetReadDeadline(t)
        this.SetWriteDeadline(t)
    }

    public func SetReadDeadline(t: Int64): Unit {
        this.mu.lock()
        this.readDeadlineMs = t
        this.mu.unlock()
        try { this.sock.receiveTimeout = winUdpDeadline(t) } catch (_: Exception) {}
    }

    public func SetWriteDeadline(t: Int64): Unit {
        try { this.sock.sendTimeout = winUdpDeadline(t) } catch (_: Exception) {}
    }
}
