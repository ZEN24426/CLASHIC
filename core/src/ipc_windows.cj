package clashiccore

@When[os == "Windows"]
import std.convert.*
@When[os == "Windows"]
import std.net.{IPAddress, IPSocketAddress, SocketTimeoutException, TcpSocket}
@When[os == "Windows"]
import std.sync.Mutex
@When[os == "Windows"]
import std.time.DateTime
@When[os == "Windows"]
import mutsumi_base.common.net as mnet
@When[os == "Windows"]
import mutsumi_base.common.netip

@When[os == "Windows"]
class WinIpcConn <: mnet.Conn {
    private let sock: TcpSocket
    private let mu: Mutex = Mutex()
    private var closed: Bool = false

    init(sock: TcpSocket) {
        this.sock = sock
    }

    public func Read(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        if (length <= 0) {
            return (0, None)
        }
        try {
            let n = this.sock.read(buffer[offset..(offset + length)])
            return (n, None)
        } catch (_: SocketTimeoutException) {
            return (0, Some(mnet.NetTimeoutException("ipc read timeout")))
        } catch (e: Exception) {
            return (0, Some(e))
        }
    }

    public func Write(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        if (length <= 0) {
            return (0, None)
        }
        try {
            this.sock.write(buffer[offset..(offset + length)])
            return (length, None)
        } catch (_: SocketTimeoutException) {
            return (0, Some(mnet.NetTimeoutException("ipc write timeout")))
        } catch (e: Exception) {
            return (0, Some(e))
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

    public func LocalAddr(): mnet.Addr {
        return mnet.UDPAddr(netip.MustParseAddr("127.0.0.1"), 0)
    }

    public func RemoteAddr(): mnet.Addr {
        return mnet.UDPAddr(netip.MustParseAddr("127.0.0.1"), 0)
    }

    public func SetDeadline(t: Int64): Unit {
        this.SetReadDeadline(t)
        this.SetWriteDeadline(t)
    }

    public func SetReadDeadline(t: Int64): Unit {
        let d = if (t <= 0) {
            None<Duration>
        } else {
            let rem = t - DateTime.now().toUnixTimeStamp().toMilliseconds()
            Some(Duration.millisecond * (if (rem > 0) { rem } else { 1 }))
        }
        try { this.sock.readTimeout = d } catch (_: Exception) {}
    }

    public func SetWriteDeadline(t: Int64): Unit {
        let d = if (t <= 0) {
            None<Duration>
        } else {
            let rem = t - DateTime.now().toUnixTimeStamp().toMilliseconds()
            Some(Duration.millisecond * (if (rem > 0) { rem } else { 1 }))
        }
        try { this.sock.writeTimeout = d } catch (_: Exception) {}
    }
}

@When[os == "Windows"]
func connectIpc(target: String): Option<mnet.Conn> {
    let port: UInt16
    try {
        port = UInt16.parse(target)
    } catch (_: Exception) {
        println("clashic-core: Windows IPC expects numeric TCP port (127.0.0.1:<port>), got: ${target}")
        return None
    }
    let sock = TcpSocket(IPSocketAddress(IPAddress.parse("127.0.0.1"), port))
    try {
        sock.connect()
    } catch (e: Exception) {
        println("clashic-core: connect 127.0.0.1:${port} failed: ${e.message}")
        return None
    }
    return Some(WinIpcConn(sock))
}
