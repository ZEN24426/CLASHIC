package mutsumi_core.component.quic

// POSIX 非阻塞 UDP（Linux 与 OHOS musl 共用原语）：
//   - socket 直接带 SOCK_NONBLOCK|SOCK_CLOEXEC，recvfrom/sendto 永不阻塞 OS 线程；
//   - 复用 epoll_reactor.cj（EPOLLET + gen + Condition），无 poll/pipe/sleep 轮询；
//   - 关闭顺序：EPOLL_CTL_DEL → closed → 两方向 gen 递增 + notifyAll → close(fd)；
//   - 地址结构、长度槽与收发缓冲全部走堆外 Slab（Tiny/Small/Large 分片池），
//     托管数组接口只做 CopyArrayToRaw/CopyRawToArray 宽拷贝，零 acquireArrayRawData；
//   - PATH 另提供 CPointer<UInt8> 直通接口，供 QUIC 层堆外缓冲直接收发。

@When[os != "Windows"]
import std.net.{IPAddress, IPSocketAddress}
@When[os != "Windows"]
import std.sync.Mutex
@When[os != "Windows"]
import std.time.DateTime

@When[os != "Windows"]
import mutsumi_base.common.net.{EpollReactor, EpollSlot, EpollWaitChange}
@When[os != "Windows"]
import raana_pal as raana
@When[os != "Windows"]
import mutsumi_base.common.pool.{RawSlab, TinySlabPool, SmallSlabPool, LargeSlabPool,
    SmallSlabSize, LargeSlabSize, CopyArrayToRaw, CopyRawToArray}

@When[os != "Windows"]
@C
foreign func socket(domain: Int32, kind: Int32, protocol: Int32): Int32

@When[os != "Windows"]
@C
foreign func bind(fd: Int32, addr: CPointer<UInt8>, len: UInt32): Int32

@When[os != "Windows"]
@C
foreign func sendto(fd: Int32, buf: CPointer<UInt8>, len: UIntNative, flags: Int32,
    addr: CPointer<UInt8>, alen: UInt32): IntNative

@When[os != "Windows"]
@C
foreign func recvfrom(fd: Int32, buf: CPointer<UInt8>, len: UIntNative, flags: Int32,
    addr: CPointer<UInt8>, alen: CPointer<UInt32>): IntNative

@When[os != "Windows"]
@C
foreign func setsockopt(fd: Int32, level: Int32, opt: Int32, val: CPointer<UInt8>,
    len: UInt32): Int32

@When[os != "Windows"]
@C
foreign func getsockname(fd: Int32, addr: CPointer<UInt8>, len: CPointer<UInt32>): Int32

@When[os != "Windows"]
@C
foreign func close(fd: Int32): Int32

@When[os != "Windows"]
@C
foreign func inet_pton(af: Int32, src: CString, dst: CPointer<UInt8>): Int32

@When[os != "Windows"]
@C
foreign func inet_ntop(af: Int32, src: CPointer<UInt8>, dst: CPointer<UInt8>,
    size: UInt32): CPointer<UInt8>

@When[os != "Windows"]
let afInet: Int32 = 2
@When[os != "Windows"]
let afInet6: Int32 = 10
@When[os != "Windows"]
let sockDgram: Int32 = 2
@When[os != "Windows"]
let sockNonBlock: Int32 = 0x800
@When[os != "Windows"]
let sockCloexec: Int32 = 0x80000
@When[os != "Windows"]
let solSocket: Int32 = 1
@When[os != "Windows"]
let soRcvbuf: Int32 = 8
@When[os != "Windows"]
let soSndbuf: Int32 = 7
@When[os != "Windows"]
let msgDontWait: Int32 = 0x40
@When[os != "Windows"]
let udpEINTR: Int32 = 4
@When[os != "Windows"]
let udpEAGAIN: Int32 = 11

// ---- 批量收发：sendmmsg/recvmmsg + UDP_SEGMENT(GSO) / UDP_GRO ----
// 仅 Linux glibc 与 Android bionic 提供；OHOS musl 与 Windows 走 posix_udp_windows.cj
// 或本文件里的单包循环回退，语义与批量路径一致。
@When[os == "Linux" && (env == "gnu" || env == "android")]
let udpBatchMax: Int64 = 32
@When[os == "Linux" && (env == "gnu" || env == "android")]
let udpSolUdp: Int32 = 17
@When[os == "Linux" && (env == "gnu" || env == "android")]
let udpOptSegment: Int32 = 103
@When[os == "Linux" && (env == "gnu" || env == "android")]
let udpOptGro: Int32 = 104
@When[os == "Linux" && (env == "gnu" || env == "android")]
let udpMsgTrunc: Int32 = 0x20

// 64 位 Linux 的 struct msghdr / mmsghdr / iovec / cmsghdr 布局（x86_64 与 aarch64 一致）。
@When[os == "Linux" && (env == "gnu" || env == "android")]
let mmNameOff: Int64 = 0
@When[os == "Linux" && (env == "gnu" || env == "android")]
let mmNamelenOff: Int64 = 8
@When[os == "Linux" && (env == "gnu" || env == "android")]
let mmIovOff: Int64 = 16
@When[os == "Linux" && (env == "gnu" || env == "android")]
let mmIovlenOff: Int64 = 24
@When[os == "Linux" && (env == "gnu" || env == "android")]
let mmControlOff: Int64 = 32
@When[os == "Linux" && (env == "gnu" || env == "android")]
let mmControllenOff: Int64 = 40
@When[os == "Linux" && (env == "gnu" || env == "android")]
let mmFlagsOff: Int64 = 48
@When[os == "Linux" && (env == "gnu" || env == "android")]
let mmMsgLenOff: Int64 = 56
@When[os == "Linux" && (env == "gnu" || env == "android")]
let mmEntrySize: Int64 = 64
@When[os == "Linux" && (env == "gnu" || env == "android")]
let iovBaseOff: Int64 = 0
@When[os == "Linux" && (env == "gnu" || env == "android")]
let iovLenOff: Int64 = 8
@When[os == "Linux" && (env == "gnu" || env == "android")]
let iovSize: Int64 = 16
@When[os == "Linux" && (env == "gnu" || env == "android")]
let cmsgLenOff: Int64 = 0
@When[os == "Linux" && (env == "gnu" || env == "android")]
let cmsgLevelOff: Int64 = 8
@When[os == "Linux" && (env == "gnu" || env == "android")]
let cmsgTypeOff: Int64 = 12
@When[os == "Linux" && (env == "gnu" || env == "android")]
let cmsgDataOff: Int64 = 16
@When[os == "Linux" && (env == "gnu" || env == "android")]
let cmsgBufSize: Int64 = 64
// 控制块内部布局：sockaddr / 选项槽 / mmsghdr 数组 / iovec 数组各自对齐到 8 字节边界。
@When[os == "Linux" && (env == "gnu" || env == "android")]
let batchAddrOff: Int64 = 0
@When[os == "Linux" && (env == "gnu" || env == "android")]
let batchOptOff: Int64 = 32
@When[os == "Linux" && (env == "gnu" || env == "android")]
let batchHdrOff: Int64 = 64
@When[os == "Linux" && (env == "gnu" || env == "android")]
let batchIovOff: Int64 = 64 + 32 * 64
// 接收侧每条还要一块 cmsg 缓冲与一块来源地址槽。
@When[os == "Linux" && (env == "gnu" || env == "android")]
let batchRxAddrOff: Int64 = 64 + 32 * 64 + 32 * 16
@When[os == "Linux" && (env == "gnu" || env == "android")]
let batchRxCmsgOff: Int64 = 64 + 32 * 64 + 32 * 16 + 32 * 32

@When[os == "Linux" && (env == "gnu" || env == "android")]
@C
foreign func sendmmsg(fd: Int32, msgvec: CPointer<UInt8>, vlen: UInt32, flags: UInt32): Int32

@When[os == "Linux" && (env == "gnu" || env == "android")]
@C
foreign func recvmmsg(fd: Int32, msgvec: CPointer<UInt8>, vlen: UInt32, flags: UInt32,
    timeout: CPointer<UInt8>): Int32

@When[os == "Linux" && (env == "gnu" || env == "android")]
func writePtrRaw(p: CPointer<UInt8>, v: CPointer<UInt8>): Unit {
    unsafe { CPointer<CPointer<UInt8>>(p).write(v) }
}

@When[os == "Linux" && (env == "gnu" || env == "android")]
func writeU64Raw(p: CPointer<UInt8>, v: UInt64): Unit {
    var i: Int64 = 0
    while (i < 8) {
        unsafe { (p + i).write(UInt8((v >> (8 * i)) & 0xff)) }
        i += 1
    }
}

@When[os == "Linux" && (env == "gnu" || env == "android")]
func readU64Raw(p: CPointer<UInt8>): UInt64 {
    var v: UInt64 = 0
    var i: Int64 = 0
    while (i < 8) {
        v |= UInt64(unsafe { (p + i).read() }) << (8 * i)
        i += 1
    }
    return v
}

@When[os == "Linux" && (env == "gnu" || env == "android")]
func readI32Raw(p: CPointer<UInt8>): Int32 {
    var v: Int64 = 0
    var i: Int64 = 0
    while (i < 4) {
        v |= Int64(unsafe { (p + i).read() }) << (8 * i)
        i += 1
    }
    return Int32(v)
}

// rxScratch 布局（1024B）
@When[os != "Windows"]
let rxAddrOff: Int64 = 0
@When[os != "Windows"]
let rxLenOff: Int64 = 32
@When[os != "Windows"]
let rxTextOff: Int64 = 64
@When[os != "Windows"]
let rxLastFromOff: Int64 = 160
// txScratch 布局（1024B）
@When[os != "Windows"]
let txAddrOff: Int64 = 128
@When[os != "Windows"]
let txOptOff: Int64 = 192

@When[os != "Windows"]
func udpNowMs(): Int64 {
    return DateTime.now().toUnixTimeStamp().toMilliseconds()
}

@When[os != "Windows"]
func udpErrno(): Int32 {
    return raana.lastErrno()
}

@When[os != "Windows"]
func zeroRaw(p: CPointer<UInt8>, n: Int64): Unit {
    var i: Int64 = 0
    while (i < n) {
        unsafe { (p + i).write(UInt8(0)) }
        i += 1
    }
}

@When[os != "Windows"]
func writeI32Raw(p: CPointer<UInt8>, v: Int32): Unit {
    let u = Int64(v)
    unsafe {
        (p + 0).write(UInt8(u & 0xff))
        (p + 1).write(UInt8((u >> 8) & 0xff))
        (p + 2).write(UInt8((u >> 16) & 0xff))
        (p + 3).write(UInt8((u >> 24) & 0xff))
    }
}

@When[os != "Windows"]
func encodeSockaddrRaw(host: String, port: Int64, out: CPointer<UInt8>): UInt32 {
    let isV6 = host.contains(":")
    let af = if (isV6) { afInet6 } else { afInet }
    zeroRaw(out, 28)
    unsafe {
        (out + 0).write(UInt8(af & 0xff))
        (out + 1).write(UInt8((af >> 8) & 0xff))
        (out + 2).write(UInt8((port >> 8) & 0xff))
        (out + 3).write(UInt8(port & 0xff))
    }
    let off: Int64 = if (isV6) { 8 } else { 4 }
    let cs = unsafe { LibC.mallocCString(host) }
    let rc = unsafe { inet_pton(af, cs, out + off) }
    unsafe { free(cs) }
    if (rc != 1) {
        return 0
    }
    return if (isV6) { UInt32(28) } else { UInt32(16) }
}

@When[os != "Windows"]
public class PosixUdp {
    private var fd: Int32 = -1
    private var closed: Bool = false
    private var activeReaders: Int64 = 0
    private var boundPort: UInt16 = 0
    private let slot: EpollSlot
    private let stateLock: Mutex = Mutex()
    private let rxLock: Mutex = Mutex()
    private let txScratch: RawSlab
    private let rxScratch: RawSlab
    private var released: Bool = false
    // stateLock 下复用：最近一次发送目标
    private var lastTargetHost: String = ""
    private var lastTargetPort: Int64 = -1
    private var lastTargetAlen: UInt32 = 0
    private var lastTargetReady: Bool = false
    // rxLock 下复用：最近一次来源地址缓存
    private var lastFromAddr: Option<IPSocketAddress> = None
    private var lastFromLen: UInt32 = 0
    // 批量收发降级闩：探测失败一次就永久记住结论，避免每轮都吃一次失败的 setsockopt。
    @When[os == "Linux" && (env == "gnu" || env == "android")]
    private var gsoOff: Bool = false
    @When[os == "Linux" && (env == "gnu" || env == "android")]
    private var groProbed: Bool = false
    @When[os == "Linux" && (env == "gnu" || env == "android")]
    private var groOn: Bool = false
    // GRO 合帧拆出的、当前批次装不下的尾段：下一批开头先补发。
    @When[os == "Linux" && (env == "gnu" || env == "android")]
    private let groSpill: Array<Array<Byte>> = Array<Array<Byte>>(32, repeat: Array<Byte>(0, repeat: 0))
    @When[os == "Linux" && (env == "gnu" || env == "android")]
    private var groSpillHead: Int64 = 0
    @When[os == "Linux" && (env == "gnu" || env == "android")]
    private var groSpillCount: Int64 = 0

    private init(fd: Int32, slot: EpollSlot) {
        this.fd = fd
        this.slot = slot
        this.txScratch = TinySlabPool.Borrow()
        this.rxScratch = TinySlabPool.Borrow()
    }

    public static func Bind(bindAddr: IPSocketAddress): (Option<PosixUdp>, Option<Exception>) {
        let host = bindAddr.address.toString()
        let port = Int64(bindAddr.port)
        let isV6 = host.contains(":")
        let domain = if (isV6) { afInet6 } else { afInet }
        let fd = unsafe { socket(domain, sockDgram | sockNonBlock | sockCloexec, 0) }
        if (fd < 0) {
            return (None, Some(Exception("posix udp: socket failed errno=${udpErrno()}")))
        }
        if (!raana.protectFd(fd)) {
            let _ = unsafe { close(fd) }
            return (None, Some(Exception("posix udp: protectFd rejected fd=${fd}")))
        }
        let tmp = TinySlabPool.Borrow()
        var localPort: UInt16 = UInt16(port & 0xffff)
        var failMsg = ""
        try {
            let opt = unsafe { tmp.ptr + txOptOff }
            writeI32Raw(opt, Int32(4 * 1024 * 1024))
            let _ = unsafe { setsockopt(fd, solSocket, soRcvbuf, opt, 4) }
            let _ = unsafe { setsockopt(fd, solSocket, soSndbuf, opt, 4) }
            let alen = encodeSockaddrRaw(host, port, tmp.ptr)
            if (alen == 0) {
                failMsg = "posix udp: bad bind address ${host}"
            } else if (unsafe { bind(fd, tmp.ptr, alen) } != 0) {
                failMsg = "posix udp: bind ${host}:${port} failed errno=${udpErrno()}"
            } else if (port == 0) {
                zeroRaw(tmp.ptr, 28)
                let plen = unsafe { CPointer<UInt32>(tmp.ptr + rxLenOff) }
                unsafe { plen.write(UInt32(28)) }
                if (unsafe { getsockname(fd, tmp.ptr, plen) } == 0) {
                    let hi = Int64(unsafe { (tmp.ptr + 2).read() })
                    let lo = Int64(unsafe { (tmp.ptr + 3).read() })
                    localPort = UInt16((hi << 8) | lo)
                }
            }
        } finally {
            TinySlabPool.Release(tmp)
        }
        if (failMsg != "") {
            let _ = unsafe { close(fd) }
            return (None, Some(Exception(failMsg)))
        }
        let (slotOpt, rerr) = EpollReactor.shared.Register(fd)
        if (slotOpt.isNone()) {
            let _ = unsafe { close(fd) }
            return (None, rerr)
        }
        let p = PosixUdp(fd, slotOpt.getOrThrow())
        p.boundPort = localPort
        return (Some(p), None)
    }

    public func Port(): UInt16 {
        return boundPort
    }

    private func finishCloseLocked(): Unit {
        if (fd >= 0) {
            let _ = unsafe { close(fd) }
            fd = -1
        }
        if (!released) {
            released = true
            TinySlabPool.Release(txScratch)
            TinySlabPool.Release(rxScratch)
        }
    }

    public func Close(): Unit {
        stateLock.lock()
        try {
            if (closed) {
                return
            }
            let curFd = fd
            // EPOLL_CTL_DEL → markClosed（置 closed、两方向 gen++、notifyAll）
            EpollReactor.shared.Unregister(curFd, slot)
            closed = true
            if (activeReaders == 0) {
                finishCloseLocked()
            }
        } finally {
            stateLock.unlock()
        }
    }

    // 堆外直通发送：data 指向调用方堆外缓冲，sendto 同步复制后即可复用。
    public func SendToRaw(addr: IPSocketAddress, data: CPointer<UInt8>, len: Int64): Bool {
        if (len < 0 || len > LargeSlabSize) {
            return false
        }
        let host = addr.address.toString()
        let port = Int64(addr.port)
        var deadline: Int64 = 0
        while (true) {
            var needWait = false
            var waitGen: Int64 = 0
            var retry = false
            stateLock.lock()
            try {
                if (closed || fd < 0) {
                    return false
                }
                if (!lastTargetReady || lastTargetHost != host || lastTargetPort != port) {
                    let alen = encodeSockaddrRaw(host, port, unsafe { txScratch.ptr + txAddrOff })
                    if (alen == 0) {
                        return false
                    }
                    lastTargetAlen = alen
                    lastTargetHost = host
                    lastTargetPort = port
                    lastTargetReady = true
                }
                let gen = slot.WriteGen()
                let n = unsafe {
                    sendto(fd, data, UIntNative(len), 0, txScratch.ptr + txAddrOff, lastTargetAlen)
                }
                if (n >= 0) {
                    return true
                }
                let eno = udpErrno()
                if (eno == udpEINTR) {
                    retry = true
                } else if (eno == udpEAGAIN) {
                    needWait = true
                    waitGen = gen
                } else {
                    return false
                }
            } finally {
                stateLock.unlock()
            }
            if (retry) {
                continue
            }
            if (!needWait) {
                return false
            }
            if (deadline == 0) {
                deadline = udpNowMs() + 2000
            }
            if (udpNowMs() >= deadline) {
                return false
            }
            let werr = EpollWaitChange(slot, waitGen, true, deadline)
            if (werr.isSome()) {
                return false
            }
        }
        return false
    }

    public func SendTo(addr: IPSocketAddress, data: Array<Byte>): Bool {
        return SendToRange(addr, data, Int64(data.size))
    }

    // 只发送 data 的前 len 字节；托管数组版本经堆外 Slab 拷贝后走 SendToRaw。
    public func SendToRange(addr: IPSocketAddress, data: Array<Byte>, len: Int64): Bool {
        if (len < 0 || len > Int64(data.size) || len > LargeSlabSize) {
            return false
        }
        let small = len <= SmallSlabSize
        let slab = if (small) { SmallSlabPool.Borrow() } else { LargeSlabPool.Borrow() }
        try {
            if (len > 0) {
                CopyArrayToRaw(data, 0, slab.ptr, len)
            }
            return SendToRaw(addr, slab.ptr, len)
        } finally {
            if (small) { SmallSlabPool.Release(slab) } else { LargeSlabPool.Release(slab) }
        }
    }

    private func rawToAddr(alen: UInt32): Option<IPSocketAddress> {
        if (alen < 8 || alen > 28) {
            return None
        }
        let raw = unsafe { rxScratch.ptr + rxAddrOff }
        let fam = Int64(unsafe { (raw + 0).read() }) | (Int64(unsafe { (raw + 1).read() }) << 8)
        let port = (Int64(unsafe { (raw + 2).read() }) << 8) | Int64(unsafe { (raw + 3).read() })
        var af: Int32 = 0
        var srcOff: Int64 = 0
        if (fam == Int64(afInet) && alen >= 16) {
            af = afInet
            srcOff = 4
        } else if (fam == Int64(afInet6) && alen >= 28) {
            af = afInet6
            srcOff = 8
        } else {
            return None
        }
        if (lastFromLen == alen && lastFromAddr.isSome()) {
            var same = true
            var i: Int64 = 0
            while (i < Int64(alen)) {
                let a = unsafe { (raw + i).read() }
                let b = unsafe { (rxScratch.ptr + rxLastFromOff + i).read() }
                if (a != b) {
                    same = false
                    break
                }
                i += 1
            }
            if (same) {
                return lastFromAddr
            }
        }
        let text = unsafe { rxScratch.ptr + rxTextOff }
        zeroRaw(text, 64)
        let _ = unsafe { inet_ntop(af, raw + srcOff, text, 64) }
        var n: Int64 = 0
        while (n < 64 && unsafe { (text + n).read() } != 0) {
            n += 1
        }
        if (n == 0) {
            return None
        }
        let hostBytes = Array<Byte>(n, repeat: 0)
        var i: Int64 = 0
        while (i < n) {
            hostBytes[i] = unsafe { (text + i).read() }
            i += 1
        }
        let host = String.fromUtf8(hostBytes)
        var out: Option<IPSocketAddress> = None
        try {
            let ip = IPAddress.parse(host)
            out = Some(IPSocketAddress(ip, UInt16(port)))
        } catch (_: Exception) {
            return None
        }
        var k: Int64 = 0
        while (k < Int64(alen)) {
            let b = unsafe { (raw + k).read() }
            unsafe { (rxScratch.ptr + rxLastFromOff + k).write(b) }
            k += 1
        }
        lastFromLen = alen
        lastFromAddr = out
        return out
    }

    private func beginRead(): (Int32, Bool) {
        stateLock.lock()
        try {
            if (closed || fd < 0) {
                return (-1, false)
            }
            activeReaders += 1
            return (fd, true)
        } finally {
            stateLock.unlock()
        }
    }

    private func endRead(): Unit {
        stateLock.lock()
        try {
            activeReaders -= 1
            if (closed && activeReaders == 0) {
                finishCloseLocked()
            }
        } finally {
            stateLock.unlock()
        }
    }

    // 堆外直通接收：成功返回字节数；None 表示超时/关闭/无包。
    public func ReceiveRaw(buf: CPointer<UInt8>, cap: Int64, timeoutMs: Int64): Option<Int64> {
        if (cap <= 0 || cap > LargeSlabSize) {
            return None
        }
        rxLock.lock()
        try {
            let (fdNow, ok) = beginRead()
            if (!ok) {
                return None
            }
            try {
                let noWait = timeoutMs == 0
                let deadline = if (timeoutMs > 0) { udpNowMs() + timeoutMs } else { Int64(0) }
                let alenPtr = unsafe { CPointer<UInt32>(rxScratch.ptr + rxLenOff) }
                while (true) {
                    let gen = slot.ReadGen()
                    unsafe { alenPtr.write(UInt32(28)) }
                    let n = unsafe {
                        recvfrom(fdNow, buf, UIntNative(cap), msgDontWait,
                            rxScratch.ptr + rxAddrOff, alenPtr)
                    }
                    if (n >= 0) {
                        return Some(Int64(n))
                    }
                    let eno = udpErrno()
                    if (eno == udpEINTR) {
                        continue
                    }
                    if (eno != udpEAGAIN || noWait) {
                        return None
                    }
                    if (deadline > 0 && udpNowMs() >= deadline) {
                        return None
                    }
                    let werr = EpollWaitChange(slot, gen, false, deadline)
                    if (werr.isSome()) {
                        return None
                    }
                }
            } finally {
                endRead()
            }
        } finally {
            rxLock.unlock()
        }
        return None
    }

    public func ReceiveFromRaw(buf: CPointer<UInt8>, cap: Int64,
        timeoutMs: Int64): Option<(IPSocketAddress, Int64)> {
        if (cap <= 0 || cap > LargeSlabSize) {
            return None
        }
        rxLock.lock()
        try {
            let (fdNow, ok) = beginRead()
            if (!ok) {
                return None
            }
            try {
                let noWait = timeoutMs == 0
                let deadline = if (timeoutMs > 0) { udpNowMs() + timeoutMs } else { Int64(0) }
                let alenPtr = unsafe { CPointer<UInt32>(rxScratch.ptr + rxLenOff) }
                while (true) {
                    let gen = slot.ReadGen()
                    unsafe { alenPtr.write(UInt32(28)) }
                    let n = unsafe {
                        recvfrom(fdNow, buf, UIntNative(cap), msgDontWait,
                            rxScratch.ptr + rxAddrOff, alenPtr)
                    }
                    if (n >= 0) {
                        let alen = unsafe { alenPtr.read() }
                        if (let Some(a) <- rawToAddr(alen)) {
                            return Some((a, Int64(n)))
                        }
                        return None
                    }
                    let eno = udpErrno()
                    if (eno == udpEINTR) {
                        continue
                    }
                    if (eno != udpEAGAIN || noWait) {
                        return None
                    }
                    if (deadline > 0 && udpNowMs() >= deadline) {
                        return None
                    }
                    let werr = EpollWaitChange(slot, gen, false, deadline)
                    if (werr.isSome()) {
                        return None
                    }
                }
            } finally {
                endRead()
            }
        } finally {
            rxLock.unlock()
        }
        return None
    }

    public func ReceiveFrom(buf: Array<Byte>, timeoutMs: Int64): Option<(IPSocketAddress, Int64)> {
        if (buf.size == 0 || Int64(buf.size) > LargeSlabSize) {
            return None
        }
        let cap = Int64(buf.size)
        let small = cap <= SmallSlabSize
        let slab = if (small) { SmallSlabPool.Borrow() } else { LargeSlabPool.Borrow() }
        try {
            match (ReceiveFromRaw(slab.ptr, cap, timeoutMs)) {
                case Some(rec) =>
                    let (addr, n) = rec
                    if (n > 0) {
                        CopyRawToArray(slab.ptr, buf, 0, n)
                    }
                    return Some((addr, n))
                case None => return None
            }
        } finally {
            if (small) { SmallSlabPool.Release(slab) } else { LargeSlabPool.Release(slab) }
        }
    }

    public func Receive(buf: Array<Byte>, timeoutMs: Int64): Option<Int64> {
        if (buf.size == 0 || Int64(buf.size) > LargeSlabSize) {
            return None
        }
        let cap = Int64(buf.size)
        let small = cap <= SmallSlabSize
        let slab = if (small) { SmallSlabPool.Borrow() } else { LargeSlabPool.Borrow() }
        try {
            match (ReceiveRaw(slab.ptr, cap, timeoutMs)) {
                case Some(n) =>
                    if (n > 0) {
                        CopyRawToArray(slab.ptr, buf, 0, n)
                    }
                    return Some(n)
                case None => return None
            }
        } finally {
            if (small) { SmallSlabPool.Release(slab) } else { LargeSlabPool.Release(slab) }
        }
    }

    // ===== 批量收发 =====
    // 语义：把 datagrams[0..count) 全部发往 addr，返回实际发出的数据报数；
    // 任何一条发不出去即停在它之前（已发出的不回滚）。
    @When[os == "Linux" && (env == "gnu" || env == "android")]
    private func groEnableLocked(opt: CPointer<UInt8>): Bool {
        if (groProbed) {
            return groOn
        }
        groProbed = true
        writeI32Raw(opt, 1)
        // 内核不认这个选项就永久降级，不再每轮吃一次失败的 setsockopt。
        groOn = unsafe { setsockopt(fd, udpSolUdp, udpOptGro, opt, 4) } == 0
        return groOn
    }

    @When[os == "Linux" && (env == "gnu" || env == "android")]
    private func groDisableLocked(opt: CPointer<UInt8>): Unit {
        if (!groOn) {
            return
        }
        groOn = false
        writeI32Raw(opt, 0)
        let _ = unsafe { setsockopt(fd, udpSolUdp, udpOptGro, opt, 4) }
    }

    @When[os == "Linux" && (env == "gnu" || env == "android")]
    public func GsoEnabled(): Bool {
        return !gsoOff
    }

    @When[os == "Linux" && (env == "gnu" || env == "android")]
    public func GroEnabled(): Bool {
        return groOn
    }

    // 仅测试用：强制把 GSO 标成不可用，走 sendmmsg 逐条降级路径。
    @When[os == "Linux" && (env == "gnu" || env == "android")]
    public func ForceDisableGso(): Unit {
        gsoOff = true
    }

    @When[os == "Linux" && (env == "gnu" || env == "android")]
    public func SendBatch(addr: IPSocketAddress, datagrams: Array<Array<Byte>>, count: Int64): Int64 {
        if (count <= 0 || count > Int64(datagrams.size)) {
            return 0
        }
        var n = count
        if (n > udpBatchMax) {
            n = udpBatchMax
        }
        var total: Int64 = 0
        var sameLen = true
        let firstLen = Int64(datagrams[0].size)
        var i: Int64 = 0
        while (i < n) {
            let l = Int64(datagrams[i].size)
            if (l <= 0 || l > 65535) {
                return 0
            }
            if (l != firstLen) {
                sameLen = false
            }
            total += l
            i += 1
        }
        if (n == 1) {
            return if (SendToRange(addr, datagrams[0], firstLen)) { 1 } else { 0 }
        }
        // 逐条模式每段起点对齐到 8 字节（宽拷贝前提），合帧模式要求整段连续。
        let aligned = ((total + 7) / 8) * 8 + 8 * n
        if (aligned > LargeSlabSize) {
            var sent: Int64 = 0
            var k: Int64 = 0
            while (k < n) {
                if (!SendToRange(addr, datagrams[k], Int64(datagrams[k].size))) {
                    break
                }
                sent += 1
                k += 1
            }
            return sent
        }
        let host = addr.address.toString()
        let port = Int64(addr.port)
        let ctl = SmallSlabPool.Borrow()
        let pay = LargeSlabPool.Borrow()
        try {
            unsafe {
            let alen = encodeSockaddrRaw(host, port, ctl.ptr + batchAddrOff)
            if (alen == 0) {
                return 0
            }
            let hdrBase = ctl.ptr + batchHdrOff
            let iovBase = ctl.ptr + batchIovOff
            let optPtr = ctl.ptr + batchOptOff
            var deadline: Int64 = 0
            var prepared = false
            var useGso = false
            while (true) {
                var needWait = false
                var waitGen: Int64 = 0
                var retry = false
                stateLock.lock()
                try {
                    if (closed || fd < 0) {
                        return 0
                    }
                    if (!prepared) {
                        // 先定合帧还是逐条：setsockopt 失败即永久降级，iov 布局随之而定。
                        if (sameLen && (firstLen % 8) == 0 && !gsoOff) {
                            writeI32Raw(optPtr, Int32(firstLen))
                            if (unsafe { setsockopt(fd, udpSolUdp, udpOptSegment, optPtr, 4) } == 0) {
                                useGso = true
                            } else {
                                gsoOff = true
                            }
                        }
                        var off: Int64 = 0
                        var j: Int64 = 0
                        while (j < n) {
                            let l = Int64(datagrams[j].size)
                            CopyArrayToRaw(datagrams[j], 0, pay.ptr + off, l)
                            let entry = hdrBase + j * mmEntrySize
                            let iov = iovBase + j * iovSize
                            writePtrRaw(iov + iovBaseOff, pay.ptr + off)
                            writeU64Raw(iov + iovLenOff, UInt64(l))
                            writePtrRaw(entry + mmNameOff, ctl.ptr + batchAddrOff)
                            writeI32Raw(entry + mmNamelenOff, Int32(alen))
                            writePtrRaw(entry + mmIovOff, iov)
                            writeU64Raw(entry + mmIovlenOff, UInt64(1))
                            writePtrRaw(entry + mmControlOff, CPointer<UInt8>())
                            writeU64Raw(entry + mmControllenOff, UInt64(0))
                            writeI32Raw(entry + mmFlagsOff, 0)
                            writeI32Raw(entry + mmMsgLenOff, 0)
                            off += l
                            if (!useGso) {
                                off = ((off + 7) / 8) * 8
                            }
                            j += 1
                        }
                        if (useGso) {
                            // 合帧：整段缓冲作为一条消息，内核按 firstLen 切片。
                            writePtrRaw(iovBase + iovBaseOff, pay.ptr)
                            writeU64Raw(iovBase + iovLenOff, UInt64(total))
                        }
                        prepared = true
                    }
                    let gen = slot.WriteGen()
                    let vlen: UInt32 = if (useGso) { UInt32(1) } else { UInt32(n) }
                    let rc = unsafe { sendmmsg(fd, hdrBase, vlen, UInt32(0)) }
                    if (useGso) {
                        writeI32Raw(optPtr, 0)
                        let _ = unsafe { setsockopt(fd, udpSolUdp, udpOptSegment, optPtr, 4) }
                    }
                    if (rc >= 0) {
                        return if (useGso) { n } else { Int64(rc) }
                    }
                    let eno = udpErrno()
                    if (eno == udpEINTR) {
                        retry = true
                    } else if (eno == udpEAGAIN) {
                        needWait = true
                        waitGen = gen
                    } else {
                        return 0
                    }
                } finally {
                    stateLock.unlock()
                }
                if (retry) {
                    continue
                }
                if (!needWait) {
                    return 0
                }
                if (deadline == 0) {
                    deadline = udpNowMs() + 2000
                }
                if (udpNowMs() >= deadline) {
                    return 0
                }
                let werr = EpollWaitChange(slot, waitGen, true, deadline)
                if (werr.isSome()) {
                    return 0
                }
            }
            return 0
            }
        } finally {
            SmallSlabPool.Release(ctl)
            LargeSlabPool.Release(pay)
        }
    }

    // 接收一批数据报：第 i 条落在 buf + i*stride，长度写进 lens[i]，返回条数。
    // stride 必须 ≥ 65535 才会尝试开启 UDP_GRO（合帧后的数据报可能顶到 64KB，
    // 小 stride 会被内核截断成静默丢数据）；否则保持关闭、按普通 recvmmsg 逐条收。
    @When[os == "Linux" && (env == "gnu" || env == "android")]
    public func ReceiveBatchRaw(buf: CPointer<UInt8>, stride: Int64, maxCount: Int64,
        lens: Array<Int64>, timeoutMs: Int64): Int64 {
        if (stride <= 0 || stride > 65535 || maxCount <= 0 || Int64(lens.size) < maxCount) {
            return 0
        }
        var n = maxCount
        if (n > udpBatchMax) {
            n = udpBatchMax
        }
        rxLock.lock()
        try {
            let (fdNow, ok) = beginRead()
            if (!ok) {
                return 0
            }
            try {
                let ctl = LargeSlabPool.Borrow()
                try {
                    unsafe {
                    let hdrBase = ctl.ptr + batchHdrOff
                    let iovBase = ctl.ptr + batchIovOff
                    let addrBase = ctl.ptr + batchRxAddrOff
                    let cmsgBase = ctl.ptr + batchRxCmsgOff
                    let optPtr = ctl.ptr + batchOptOff
                    var out: Int64 = 0
                    // 上一轮合帧拆出的尾段先补发，不再多打一次系统调用。
                    while (out < n && groSpillCount > 0) {
                        let seg = groSpill[groSpillHead]
                        groSpill[groSpillHead] = Array<Byte>(0, repeat: 0)
                        groSpillHead = (groSpillHead + 1) % 32
                        groSpillCount -= 1
                        let l = Int64(seg.size)
                        if (l <= 0 || l > stride) {
                            continue
                        }
                        CopyArrayToRaw(seg, 0, buf + out * stride, l)
                        lens[out] = l
                        out += 1
                    }
                    if (out > 0) {
                        return out
                    }
                    let noWait = timeoutMs == 0
                    let deadline = if (timeoutMs > 0) { udpNowMs() + timeoutMs } else { Int64(0) }
                    var got: Int64 = 0
                    while (true) {
                        let gen = slot.ReadGen()
                        var i: Int64 = 0
                        while (i < n) {
                            let entry = hdrBase + i * mmEntrySize
                            let iov = iovBase + i * iovSize
                            zeroRaw(addrBase + i * 32, 28)
                            writePtrRaw(iov + iovBaseOff, buf + i * stride)
                            writeU64Raw(iov + iovLenOff, UInt64(stride))
                            writePtrRaw(entry + mmNameOff, addrBase + i * 32)
                            writeI32Raw(entry + mmNamelenOff, 28)
                            writePtrRaw(entry + mmIovOff, iov)
                            writeU64Raw(entry + mmIovlenOff, UInt64(1))
                            writePtrRaw(entry + mmControlOff, cmsgBase + i * cmsgBufSize)
                            writeU64Raw(entry + mmControllenOff, UInt64(cmsgBufSize))
                            writeI32Raw(entry + mmFlagsOff, 0)
                            writeI32Raw(entry + mmMsgLenOff, 0)
                            zeroRaw(cmsgBase + i * cmsgBufSize, cmsgBufSize)
                            i += 1
                        }
                        if (stride >= 65535) {
                            let _ = groEnableLocked(optPtr)
                        }
                        let rc = unsafe { recvmmsg(fdNow, hdrBase, UInt32(n), UInt32(msgDontWait),
                            CPointer<UInt8>()) }
                        if (rc > 0) {
                            got = Int64(rc)
                            break
                        }
                        let eno = udpErrno()
                        if (eno == udpEINTR) {
                            continue
                        }
                        if (eno != udpEAGAIN || noWait) {
                            return 0
                        }
                        if (deadline > 0 && udpNowMs() >= deadline) {
                            return 0
                        }
                        let werr = EpollWaitChange(slot, gen, false, deadline)
                        if (werr.isSome()) {
                            return 0
                        }
                    }
                    var e: Int64 = 0
                    while (e < got) {
                        let entry = hdrBase + e * mmEntrySize
                        let msgLen = Int64(readI32Raw(entry + mmMsgLenOff))
                        let flags = readI32Raw(entry + mmFlagsOff)
                        if (msgLen <= 0 || msgLen > stride) {
                            e += 1
                            continue
                        }
                        if ((flags & udpMsgTrunc) != 0) {
                            // 被截断说明 stride 不够大：永久关掉 GRO，后续按单条收。
                            groDisableLocked(optPtr)
                        }
                        var seg: Int64 = 0
                        let controllen = Int64(readU64Raw(entry + mmControllenOff))
                        let cbase = cmsgBase + e * cmsgBufSize
                        var cpos: Int64 = 0
                        while (cpos + cmsgDataOff <= controllen && cpos + cmsgDataOff <= cmsgBufSize) {
                            let clen = Int64(readU64Raw(cbase + cpos + cmsgLenOff))
                            if (clen < cmsgDataOff || cpos + clen > cmsgBufSize) {
                                break
                            }
                            if (readI32Raw(cbase + cpos + cmsgLevelOff) == udpSolUdp &&
                                readI32Raw(cbase + cpos + cmsgTypeOff) == udpOptGro) {
                                seg = Int64(readI32Raw(cbase + cpos + cmsgDataOff))
                            }
                            cpos += ((clen + 7) / 8) * 8
                        }
                        if (seg > 0 && msgLen > seg) {
                            let tmp = Array<Byte>(msgLen, repeat: 0)
                            CopyRawToArray(buf + e * stride, tmp, 0, msgLen)
                            var p: Int64 = 0
                            while (p < msgLen) {
                                let l = if (msgLen - p < seg) { msgLen - p } else { seg }
                                if (out < n) {
                                    CopyArrayToRaw(tmp, p, buf + out * stride, l)
                                    lens[out] = l
                                    out += 1
                                } else if (groSpillCount < 32) {
                                    let idx = (groSpillHead + groSpillCount) % 32
                                    let copy = Array<Byte>(l, repeat: 0)
                                    copy[0..l] = tmp[p..p + l]
                                    groSpill[idx] = copy
                                    groSpillCount += 1
                                } else {
                                    // 溢出：宁可用系统调用换正确性，也不静默丢段。
                                    groDisableLocked(optPtr)
                                    p = msgLen
                                    break
                                }
                                p += l
                            }
                        } else {
                            if (out != e) {
                                let tmp = Array<Byte>(msgLen, repeat: 0)
                                CopyRawToArray(buf + e * stride, tmp, 0, msgLen)
                                CopyArrayToRaw(tmp, 0, buf + out * stride, msgLen)
                            }
                            lens[out] = msgLen
                            out += 1
                        }
                        e += 1
                    }
                    return out
                    }
                } finally {
                    LargeSlabPool.Release(ctl)
                }
            } finally {
                endRead()
            }
        } finally {
            rxLock.unlock()
        }
        return 0
    }

    // 非 Linux gnu/android 的 POSIX 目标（OHOS musl 等）：批量接口退化为单包循环，
    // 语义与原生批量路径一致（发多少返回多少；收一次返回一条）。
    @When[os != "Linux" || (env != "gnu" && env != "android")]
    public func GsoEnabled(): Bool {
        return false
    }

    @When[os != "Linux" || (env != "gnu" && env != "android")]
    public func GroEnabled(): Bool {
        return false
    }

    @When[os != "Linux" || (env != "gnu" && env != "android")]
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

    @When[os != "Linux" || (env != "gnu" && env != "android")]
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
