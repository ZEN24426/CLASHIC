package mutsumi_core.component.quic

import std.net.{IPAddress, IPSocketAddress, SocketAddress, SocketTimeoutException, UdpSocket}
import std.sync.Mutex
import mutsumi_base.common.pool.{CopyArrayToRaw, CopyRawToArray}

// 仅在非 Windows 目标引用 Windows 专用导入，避免未用导入告警且不影响包依赖扫描。
@When[os != "Windows"]
public func _winOnlyImportAnchor(_: IPAddress, _: IPSocketAddress, _: SocketAddress, _: SocketTimeoutException, _: UdpSocket, _: Mutex): Unit {
    let _: (Array<Byte>, Int64, CPointer<UInt8>, Int64) -> Unit = CopyArrayToRaw
    let _: (CPointer<UInt8>, Array<Byte>, Int64, Int64) -> Unit = CopyRawToArray
}
@When[os == "Windows"]
func toIpSocketAddr(sa: SocketAddress): IPSocketAddress {
    match (sa) {
        case ipsa: IPSocketAddress => return ipsa
        case _ => return IPSocketAddress(IPAddress.parse("0.0.0.0"), UInt16(0))
    }
}

@When[os == "Windows"]
let quicWinSolSocket: Int32 = 0xFFFF
@When[os == "Windows"]
let quicWinSoSndBuf: Int32 = 0x1001
@When[os == "Windows"]
let quicWinSoRcvBuf: Int32 = 0x1002

@When[os == "Windows"]
public class PosixUdp {
    private let sock: UdpSocket
    private let mu: Mutex = Mutex()
    private var closed: Bool = false
    private var lastRecvTimeoutMs: Int64 = -1

    init(sock: UdpSocket) {
        this.sock = sock
        try {
            this.sock.setSocketOptionIntNative(quicWinSolSocket, quicWinSoRcvBuf, 4194304)
        } catch (_: Exception) {
            try { this.sock.setSocketOptionIntNative(quicWinSolSocket, quicWinSoRcvBuf, 2097152) } catch (_: Exception) {}
        }
        try {
            this.sock.setSocketOptionIntNative(quicWinSolSocket, quicWinSoSndBuf, 4194304)
        } catch (_: Exception) {
            try { this.sock.setSocketOptionIntNative(quicWinSolSocket, quicWinSoSndBuf, 2097152) } catch (_: Exception) {}
        }
    }

    public static func Bind(bindAddr: IPSocketAddress): (Option<PosixUdp>, Option<Exception>) {
        try {
            let s = UdpSocket(bindAt: bindAddr)
            s.bind()
            return (Some(PosixUdp(s)), None)
        } catch (e: Exception) {
            return (None, Some(e))
        }
    }

    public func Port(): UInt16 {
        try {
            return toIpSocketAddr(this.sock.localAddress).port
        } catch (_: Exception) {
            return UInt16(0)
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

    public func SendToRaw(addr: IPSocketAddress, data: CPointer<UInt8>, len: Int64): Bool {
        if (len <= 0 || data.isNull()) {
            return false
        }
        let tmp = Array<Byte>(len, repeat: 0)
        CopyRawToArray(data, tmp, 0, len)
        return this.SendTo(addr, tmp)
    }

    public func SendTo(addr: IPSocketAddress, data: Array<Byte>): Bool {
        try {
            this.sock.sendTo(addr, data)
            return true
        } catch (_: Exception) {
            return false
        }
    }

    public func SendToRange(addr: IPSocketAddress, data: Array<Byte>, len: Int64): Bool {
        if (len <= 0 || len > data.size) {
            return false
        }
        try {
            this.sock.sendTo(addr, data[0..len])
            return true
        } catch (_: Exception) {
            return false
        }
    }

    public func ReceiveRaw(buf: CPointer<UInt8>, cap: Int64, timeoutMs: Int64): Option<Int64> {
        if (cap <= 0 || buf.isNull()) {
            return None
        }
        let tmp = Array<Byte>(cap, repeat: 0)
        match (this.Receive(tmp, timeoutMs)) {
            case Some(n) =>
                if (n > 0) {
                    CopyArrayToRaw(tmp, 0, buf, n)
                }
                return Some(n)
            case None => return None
        }
    }

    public func ReceiveFromRaw(buf: CPointer<UInt8>, cap: Int64,
        timeoutMs: Int64): Option<(IPSocketAddress, Int64)> {
        if (cap <= 0 || buf.isNull()) {
            return None
        }
        let tmp = Array<Byte>(cap, repeat: 0)
        match (this.ReceiveFrom(tmp, timeoutMs)) {
            case Some((addr, n)) =>
                if (n > 0) {
                    CopyArrayToRaw(tmp, 0, buf, n)
                }
                return Some((addr, n))
            case None => return None
        }
    }

    public func ReceiveFrom(buf: Array<Byte>, timeoutMs: Int64): Option<(IPSocketAddress, Int64)> {
        var remaining = timeoutMs
        let infinite = timeoutMs <= 0
        while (true) {
            this.mu.lock()
            let isClosed = this.closed
            this.mu.unlock()
            if (isClosed) {
                return None
            }
            let stepMs: Int64 = if (infinite || remaining > 200) { 200 } else { remaining }
            try {
                if (this.lastRecvTimeoutMs != stepMs) {
                    this.sock.receiveTimeout = Some(Duration.millisecond * stepMs)
                    this.lastRecvTimeoutMs = stepMs
                }
                let (from, n) = this.sock.receiveFrom(buf)
                return Some((toIpSocketAddr(from), n))
            } catch (_: SocketTimeoutException) {
                if (!infinite) {
                    remaining -= stepMs
                    if (remaining <= 0) {
                        return None
                    }
                }
                continue
            } catch (_: Exception) {
                return None
            }
        }
        return None
    }

    public func Receive(buf: Array<Byte>, timeoutMs: Int64): Option<Int64> {
        match (this.ReceiveFrom(buf, timeoutMs)) {
            case Some((_, n)) => return Some(n)
            case None => return None
        }
    }

    // 批量接口在 Windows 上退化为单包循环，语义与 Linux sendmmsg/recvmmsg 路径一致。
    public func GsoEnabled(): Bool {
        return false
    }

    public func GroEnabled(): Bool {
        return false
    }

    public func SendBatch(addr: IPSocketAddress, datagrams: Array<Array<Byte>>, count: Int64): Int64 {
        if (count <= 0 || count > Int64(datagrams.size)) {
            return 0
        }
        var sent: Int64 = 0
        var i: Int64 = 0
        while (i < count) {
            let l = Int64(datagrams[i].size)
            if (l <= 0 || l > 65535) {
                break
            }
            if (!SendToRange(addr, datagrams[i], l)) {
                break
            }
            sent += 1
            i += 1
        }
        return sent
    }

    public func ReceiveBatchRaw(buf: CPointer<UInt8>, stride: Int64, maxCount: Int64,
        lens: Array<Int64>, timeoutMs: Int64): Int64 {
        if (stride <= 0 || maxCount <= 0 || Int64(lens.size) < maxCount) {
            return 0
        }
        match (ReceiveRaw(buf, stride, timeoutMs)) {
            case Some(n) =>
                lens[0] = n
                return 1
            case None => return 0
        }
    }
}
