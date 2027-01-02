package mutsumi_core.component.tun

// TunEngine 第一阶段：从 TUN 读取 IP 包 → 解析 → UDP 交给回调并可回包；
// TCP 仅解析计数后丢弃（状态机后续批）。线程安全 start/stop。

import std.sync.Mutex

import mutsumi_base.common.atomic
import mutsumi_base.common.pool

public type TunUdpHandler = (UdpDatagram) -> Option<Array<Byte>>

public class TunEngine {
    private let ioV: TunIO
    private let handler: TunUdpHandler
    private let tcp: Option<TcpProxy>
    private let udp: Option<UdpProxy>
    private let tcpRt: Option<TcpRouteProxy>
    private let udpRt: Option<UdpRouteProxy>
    private let state = Mutex()
    private var started: Bool = false
    private var closed: Bool = false
    private var loopExited: Bool = false
    private let udpCount = atomic.NewInt64(0)
    private let tcpCount = atomic.NewInt64(0)
    private let otherCount = atomic.NewInt64(0)

    public init(io: TunIO, handler: TunUdpHandler,
        tcpProxy!: Option<TcpProxy> = None, udpProxy!: Option<UdpProxy> = None,
        tcpRoute!: Option<TcpRouteProxy> = None, udpRoute!: Option<UdpRouteProxy> = None) {
        this.ioV = io
        this.handler = handler
        this.tcp = tcpProxy
        this.udp = udpProxy
        this.tcpRt = tcpRoute
        this.udpRt = udpRoute
    }

    public func Start(): Unit {
        this.state.lock()
        if (this.started || this.closed) {
            this.state.unlock()
            return
        }
        this.started = true
        this.state.unlock()
        spawn {
            this.loop()
            this.state.lock()
            this.loopExited = true
            this.state.unlock()
        }
    }

    public func Stop(): Unit {
        this.state.lock()
        if (this.closed) {
            this.state.unlock()
            return
        }
        this.closed = true
        this.state.unlock()
        // 唤醒阻塞读：owns=true 由 Close 关 fd；owns=false（外部 fd）由
        // FdTun 的唤醒管道字节毫秒级打断 poll，不碰宿主 fd（gaps G-3）。
        this.ioV.Close()
    }

    /// Exited 读循环是否已退出。Stop 后该值变 true 证明"纤程没有悬住"
    /// （外部 fd 场景的停止验证点）。
    public func Exited(): Bool {
        this.state.lock()
        let e = this.loopExited
        this.state.unlock()
        return e
    }

    func isClosed(): Bool {
        this.state.lock()
        let c = this.closed
        this.state.unlock()
        return c
    }

    public func UdpPackets(): Int64 {
        return this.udpCount.load()
    }

    public func TcpPackets(): Int64 {
        return this.tcpCount.load()
    }

    public func OtherPackets(): Int64 {
        return this.otherCount.load()
    }

    func loop(): Unit {
        // 读缓冲走分级 SlabPool（65535 精确档）。pkt 只是切片视图，下游 ParseIPPacket /
        // TryIcmp* 全部深拷贝成独立数组后才跨包持有，故本轮结束后归还安全。
        let buf = pool.AcquireSlab(65535)
        try {
            while (!this.isClosed()) {
                let (n, err) = this.ioV.Read(buf, 0, 65535)
                if (err.isSome()) {
                    return
                }
                if (n <= 0) {
                    return
                }
                // 零拷贝视图直传：ParseIPPacket 的地址/载荷字段均由 sliceOf 深拷贝为独立数组，
                // TryIcmp* 亦只读 pkt 生成新回复数组，无任何切片逃逸到下一轮 Read（每包省 1 次分配+1 次整包拷贝）。
                let pkt = buf[0..n]
                let (parsedOpt, perr) = ParseIPPacket(pkt)
                if (perr.isSome() || parsedOpt.isNone()) {
                    this.otherCount.fetchAdd(1)
                    continue
                }
                let parsed = parsedOpt.getOrThrow()
                if (let Some(udp) <- parsed.Udp) {
                    this.udpCount.fetchAdd(1)
                    if (let Some(ur) <- this.udpRt) {
                        ur.OnDatagram(udp)
                    } else if (let Some(up) <- this.udp) {
                        up.OnDatagram(udp)
                    } else {
                        let resp = this.handler(udp)
                        if (let Some(payload) <- resp) {
                            let out = BuildUdpResponse(udp, payload)
                            let (_, we) = this.ioV.Write(out, 0, out.size)
                            if (we.isSome()) {
                                return
                            }
                        }
                    }
                } else if (let Some(ts) <- parsed.Tcp) {
                    this.tcpCount.fetchAdd(1)
                    if (let Some(tr) <- this.tcpRt) {
                        tr.OnSegment(ts)
                    } else if (let Some(tp) <- this.tcp) {
                        tp.OnSegment(ts)
                    }
                } else {
                    var icmpReply = TryIcmpEcho(pkt)
                    if (icmpReply.isNone()) {
                        icmpReply = TryIcmpv6Echo(pkt)
                    }
                    if (let Some(reply) <- icmpReply) {
                        let (_, we) = this.ioV.Write(reply, 0, reply.size)
                        if (we.isSome()) {
                            return
                        }
                    } else {
                        this.otherCount.fetchAdd(1)
                    }
                }
            }
        } finally {
            pool.ReleaseSlab(buf)
        }
    }
}
// TryIcmpEcho：IPv4 ICMP Echo Request → Echo Reply（交换源/目的，重算 ICMP 校验和）。
// IP 头校验和在地址交换后保持不变（和式可交换）；TTL/标识等原样返回。
public func TryIcmpEcho(pkt: Array<Byte>): Option<Array<Byte>> {
    if (pkt.size < 28) {
        return None
    }
    if ((pkt[0] >> 4) != 4) {
        return None
    }
    let ihl = Int64(pkt[0] & 0x0f) * 4
    if (ihl < 20 || pkt.size < ihl + 8) {
        return None
    }
    if (pkt[9] != 1) {
        return None
    }
    let ic = ihl
    if (pkt[ic] != 8 || pkt[ic + 1] != 0) {
        return None
    }
    let out = Array<Byte>(pkt.size, repeat: 0)
    out[0..out.size] = pkt[0..pkt.size]
    out[12..16] = pkt[16..20]
    out[16..20] = pkt[12..16]
    out[ic] = 0
    out[ic + 2] = 0
    out[ic + 3] = 0
    putBe16(out, ic + 2, checksum16(out, ic, out.size))
    return Some(out)
}

// TryIcmpv6Echo：IPv6 ICMPv6 Echo Request → Echo Reply（伪头参与校验和）。
public func TryIcmpv6Echo(pkt: Array<Byte>): Option<Array<Byte>> {
    if (pkt.size < 48) {
        return None
    }
    if ((pkt[0] >> 4) != 6) {
        return None
    }
    if (pkt[6] != 58) {
        return None
    }
    let l4: Int64 = 40
    if (pkt[l4] != 128 || pkt[l4 + 1] != 0) {
        return None
    }
    let out = Array<Byte>(pkt.size, repeat: 0)
    out[0..out.size] = pkt[0..pkt.size]
    out[8..24] = pkt[24..40]
    out[24..40] = pkt[8..24]
    out[l4] = 129
    out[l4 + 2] = 0
    out[l4 + 3] = 0
    // 伪头：src(16) + dst(16) 即 out[8..40]，再加 upperLen(4B 高低各 1 个 16 位字) + zeros(3B) + next header(58)
    var pseudo: Int64 = sum16(out, 8, 40)
    let upperLen = Int64(out.size) - l4
    pseudo += (upperLen >> 16) & 0xffff
    pseudo += upperLen & 0xffff
    pseudo += 58
    let csum = (foldChecksum(pseudo + sum16(out, l4, out.size)) ^ 0xffff) & 0xffff
    putBe16(out, l4 + 2, csum)
    return Some(out)
}
