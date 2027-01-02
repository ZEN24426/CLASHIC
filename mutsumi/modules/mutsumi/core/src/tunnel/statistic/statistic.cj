package mutsumi_core.tunnel.statistic

// 对齐 mihomo tunnel/statistic（manager.go + tracker.go）。
// 差异：
//   - Go 的包级 init（DefaultManager + go handle()）改为顶层 let 初始化 +
//     spawn 后台 ticker（Cangjie 顶层初始化器支持表达式求值）；
//   - os.Getpid 由调用方/宿主注入或以 /proc/self 探测——std 无 getpid，
//     Memory() 首次调用时延迟扫描 /proc/self/stat（即本进程，Linux 下
//     /proc/self 恒指向当前进程，无需 pid）；
//   - TrackerInfo 的原子字段直接暴露 AtomicInt64。

import std.collection.ArrayList
import std.sync.{AtomicBool, AtomicInt64, Condition, Mutex}
import std.time.DateTime

import mutsumi_base.common.atomic
import mutsumi_base.common.buf
import mutsumi_base.common.context
import mutsumi_base.common.net
import mutsumi_base.common.pool.RawSlab
import mutsumi_base.common.utils
import mutsumi_base.common.xsync
import mutsumi_core.component.memory
import mutsumi_contract.constant
import mutsumi_core.engine.EngineInstance
import mutsumi_core.engine.EngineStatisticLedger

// Tracker：连接追踪器（TCP/UDP 通用）。
public interface Tracker {
    func ID(): String
    func Info(): TrackerInfo
}

// ClosableTracker：可关闭的 Tracker（TCPTracker/UDPTracker 实现，CloseIf 统一经此收盘）。
public interface ClosableTracker <: Tracker {
    func Close(): Unit
}

// TrackerInfo：单连接统计信息。
public class TrackerInfo {
    public let UUID: utils.UUID
    public let Metadata: constant.Metadata
    public let UploadTotal: AtomicInt64
    public let DownloadTotal: AtomicInt64
    public let Start: DateTime
    public var Chain: constant.Chain
    public var ProviderChain: constant.Chain
    public var Rule: String
    public var RulePayload: String

    public init(uuid: utils.UUID, metadata: constant.Metadata, uploadTotal: Int64, downloadTotal: Int64,
        start: DateTime, chain: constant.Chain, providerChain: constant.Chain) {
        this.UUID = uuid
        this.Metadata = metadata
        this.UploadTotal = atomic.NewInt64(uploadTotal)
        this.DownloadTotal = atomic.NewInt64(downloadTotal)
        this.Start = start
        this.Chain = chain
        this.ProviderChain = providerChain
        this.Rule = ""
        this.RulePayload = ""
    }
}

// Snapshot：全局统计快照。
public class Snapshot {
    public let DownloadTotal: Int64
    public let UploadTotal: Int64
    public let Connections: Array<TrackerInfo>
    public let Memory: UInt64

    public init(downloadTotal: Int64, uploadTotal: Int64, connections: Array<TrackerInfo>, mem: UInt64) {
        this.DownloadTotal = downloadTotal
        this.UploadTotal = uploadTotal
        this.Connections = connections
        this.Memory = mem
    }
}

public class Manager {
    let connections = xsync.New<String, Tracker>()
    let uploadTemp: AtomicInt64 = atomic.NewInt64(0)
    let downloadTemp: AtomicInt64 = atomic.NewInt64(0)
    let uploadBlip: AtomicInt64 = atomic.NewInt64(0)
    let downloadBlip: AtomicInt64 = atomic.NewInt64(0)
    let uploadTotal: AtomicInt64 = atomic.NewInt64(0)
    let downloadTotal: AtomicInt64 = atomic.NewInt64(0)
    let ledger: Option<EngineStatisticLedger>
    var mem: UInt64 = 0
    // oslimit 惰性缓存：进程物理/容器上限几乎恒定，启动后只算一次，避免每秒重复开 /proc 与 /sys。
    var memLimit: UInt64 = 0
    var memLimitReady: Bool = false
    // 空载门闸：活跃连接数 = 0、无待结算流量、且无订阅者在读 blip 时，1s ticker
    // 阻塞在 idleGate 上，息屏空载期间零周期唤醒；任一唤醒源到达即按需恢复。
    private let gateMu: Mutex = Mutex()
    private let idleGate: Condition
    private var gatePending: Bool = false
    private let gateWaiting: AtomicBool = AtomicBool(false)
    private let demandUntilMs: AtomicInt64 = atomic.NewInt64(0)
    private let gateWaits: AtomicInt64 = atomic.NewInt64(0)

    public init(ledger!: Option<EngineStatisticLedger> = None) {
        this.ledger = ledger
        gateMu.lock()
        idleGate = gateMu.condition()
        gateMu.unlock()
    }

    // 订阅者窗口：30s 内有人读过 Now()（REST/WS 流量读数）即视为活跃订阅者。
    static let DemandWindowMs: Int64 = 30000

    private func statNowMs(): Int64 {
        return DateTime.now().toUnixTimeStamp().toMilliseconds()
    }

    // 唤醒门闸：只有 ticker 已挂起时才发券，避免活跃期堆券（否则转空闲后要空转排空）。
    private func signalGate(): Unit {
        if (gateWaiting.compareAndSwap(true, false)) {
            gateMu.lock()
            gatePending = true
            idleGate.notifyAll()
            gateMu.unlock()
        }
    }

    private func hasDemand(): Bool {
        return demandUntilMs.load() > statNowMs()
    }

    // 空载判据：无连接、无待结算流量、无订阅者。
    public func IsIdle(): Bool {
        return connections.Size() == 0 && uploadTemp.load() == 0 && downloadTemp.load() == 0 &&
            !hasDemand()
    }

    // IdleGateWaits：ticker 挂上门闸的累计次数（零空转审计的机器判据：
    // 空载期间该计数必须不增长 ⇒ 没有周期唤醒）。
    public func IdleGateWaits(): Int64 {
        return gateWaits.load()
    }

    public func Join(c: Tracker): Unit {
        connections.Store(c.ID(), c)
        signalGate()
    }

    public func Leave(c: Tracker): Unit {
        connections.Delete(c.ID())
    }

    public func Get(id: String): Option<Tracker> {
        return connections.Load(id)
    }

    public func Range(f: (Tracker) -> Bool): Unit {
        connections.Range({ _: String, value: Tracker => f(value) })
    }

    public func PushUploaded(size: Int64): Unit {
        uploadTemp.fetchAdd(size)
        uploadTotal.fetchAdd(size)
        match (ledger) {
            case Some(l) => l.PushUploaded(size)
            case None => ()
        }
        signalGate()
    }

    public func PushDownloaded(size: Int64): Unit {
        downloadTemp.fetchAdd(size)
        downloadTotal.fetchAdd(size)
        match (ledger) {
            case Some(l) => l.PushDownloaded(size)
            case None => ()
        }
        signalGate()
    }

    public func Now(): (Int64, Int64) {
        demandUntilMs.store(statNowMs() + Manager.DemandWindowMs)
        signalGate()
        return (uploadBlip.load(), downloadBlip.load())
    }

    public func Total(): (Int64, Int64) {
        match (ledger) {
            case Some(l) => return l.Totals()
            case None => return (uploadTotal.load(), downloadTotal.load())
        }
    }

    public func Memory(): UInt64 {
        updateMemory()
        return mem
    }

    // MemoryLimit：进程可用内存上限（字节），供 REST /memory 与 IPC getMemory 共享同一口径。
    public func MemoryLimit(): UInt64 {
        if (!memLimitReady) {
            memLimit = memory.GetOsMemoryLimit()
            memLimitReady = true
        }
        return memLimit
    }

    public func MakeSnapshot(): Snapshot {
        let list = ArrayList<TrackerInfo>()
        Range({ c: Tracker =>
            list.add(c.Info())
            true
        })
        let currentMem = Memory()
        let (ut, dt) = Total()
        return Snapshot(dt, ut, list.toArray(), currentMem)
    }

    // CloseIf：先经 Range 收集命中 pred 的 Tracker 到数组，再在回调外逐个关闭
    // （绝不在 Range 回调内删表）。单个 Close 抛异常不中断其余回收，返回成功关闭数。
    public func CloseIf(pred: (Tracker) -> Bool): Int64 {
        let hits = ArrayList<Tracker>()
        Range({ c: Tracker =>
            if (pred(c)) {
                hits.add(c)
            }
            true
        })
        let arr = hits.toArray()
        var closed: Int64 = 0
        var i = 0
        while (i < arr.size) {
            try {
                if (closeTracker(arr[i])) {
                    closed += 1
                }
            } catch (e: Exception) {
                ()
            }
            i += 1
        }
        return closed
    }

    // CloseAll：关闭全部存量连接（热重载规则变化时用），复用 CloseIf。
    public func CloseAll(): Int64 {
        return CloseIf({ _: Tracker => true })
    }

    func closeTracker(t: Tracker): Bool {
        match (t as ClosableTracker) {
            case Some(ct) =>
                ct.Close()
                return true
            case None => ()
        }
        match (t as constant.Conn) {
            case Some(cc) =>
                cc.Close()
                return true
            case None => ()
        }
        match (t as constant.PacketConn) {
            case Some(pc) =>
                pc.Close()
                return true
            case None => ()
        }
        return false
    }

    public func ResetStatistic(): Unit {
        uploadTemp.store(0)
        uploadBlip.store(0)
        uploadTotal.store(0)
        downloadTemp.store(0)
        downloadBlip.store(0)
        downloadTotal.store(0)
        match (ledger) {
            case Some(l) => l.Reset()
            case None => ()
        }
    }

    func updateMemory(): Unit {
        // 优先 /proc/self/status VmRSS（kB，免疫 4KB/16KB 页差异），缺失回退 statm，均失败则保留旧值。
        let rss = memory.GetSelfRssBytes()
        if (rss > 0) {
            mem = rss
        }
    }

    // handle：按需 1s 结算。空载时阻塞在 idleGate（零周期唤醒）；活跃时按秒把 temp
    // 换进 blip，转空闲即重新挂起。
    func handle(): Unit {
        while (true) {
            if (IsIdle()) {
                gateWaiting.store(true)
                // 双重检查：挂起前若已有唤醒源到位（Join/Push/Now），直接不挂起。
                gateMu.lock()
                if (IsIdle() && !gatePending) {
                    gateWaits.fetchAdd(1)
                    idleGate.wait()
                }
                gatePending = false
                gateMu.unlock()
                gateWaiting.store(false)
            }
            var active = true
            while (active) {
                sleep(Duration.second)
                uploadBlip.store(uploadTemp.swap(0))
                downloadBlip.store(downloadTemp.swap(0))
                active = !IsIdle()
            }
        }
    }
}

// TrafficAcc：连接内累加、到阈值再推全局。
// 原来每块数据都要做 2 次全局原子 RMW（manager 的 temp+total）加 1 次连接原子 RMW，
// 高并发下这几条缓存行在所有连接之间来回弹；改为连接本地累加、每 64KB 推一次。
// 尾数必须由 Close 补齐，否则短连接的小流量会整体丢失。
class TrafficAcc {
    static let Threshold: Int64 = 64 * 1024

    let manager: Manager
    let info: TrackerInfo
    let pushToManager: Bool
    let up: AtomicInt64 = atomic.NewInt64(0)
    let down: AtomicInt64 = atomic.NewInt64(0)

    init(manager: Manager, info: TrackerInfo, pushToManager: Bool) {
        this.manager = manager
        this.info = info
        this.pushToManager = pushToManager
    }

    func addUp(n: Int64): Unit {
        if (n <= 0) {
            return
        }
        if (up.fetchAdd(n) + n >= TrafficAcc.Threshold) {
            flushUp()
        }
    }

    func addDown(n: Int64): Unit {
        if (n <= 0) {
            return
        }
        if (down.fetchAdd(n) + n >= TrafficAcc.Threshold) {
            flushDown()
        }
    }

    func flushUp(): Unit {
        let take = up.swap(0)
        if (take > 0) {
            if (pushToManager) {
                manager.PushUploaded(take)
            }
            info.UploadTotal.fetchAdd(take)
        }
    }

    func flushDown(): Unit {
        let take = down.swap(0)
        if (take > 0) {
            if (pushToManager) {
                manager.PushDownloaded(take)
            }
            info.DownloadTotal.fetchAdd(take)
        }
    }

    func flush(): Unit {
        flushUp()
        flushDown()
    }
}

// ---- TCP tracker ----

public class TCPTracker <: Tracker & ClosableTracker & constant.Conn & net.SlabConn & net.WriteCloser {
    let conn: constant.Conn
    let info: TrackerInfo
    let manager: Manager
    let acc: TrafficAcc
    let closed: AtomicBool = AtomicBool(false)
    // 内层整链都堆外合格才走快路径；记账仍在本层，绝不因提速丢掉流量统计。
    let slabInner: Option<net.SlabConn>

    init(conn: constant.Conn, manager: Manager, info: TrackerInfo, pushToManager: Bool) {
        this.conn = conn
        this.manager = manager
        this.info = info
        this.acc = TrafficAcc(manager, info, pushToManager)
        this.slabInner = net.SlabChain(conn)
    }

    // 半关闭透传：Relay 每个方向结束时只关写半边，不透传就会退化成整条 Close，
    // 把对向仍在跑的字节流一起掐断（实测 256 并发下载因此挂死）。
    public func CloseWrite(): Unit {
        match (conn as net.WriteCloser) {
            case Some(w) =>
                w.CloseWrite()
            case None =>
                Close()
        }
    }

    public func PendingSlab(slab: RawSlab): (Int64, Option<Exception>) {
        match (slabInner) {
            case Some(x) =>
                let (n, err) = x.PendingSlab(slab)
                if (n > 0) {
                    acc.addDown(n)
                }
                return (n, err)
            case None =>
                return (0, None)
        }
    }

    // splice 整段绕过 ReadSlab/WriteSlab，字节数必须在这里补记，否则流量统计与
    // traffic 规则（quota / 明细）会因为看不见零拷贝流量而失准。
    public func OnSpliced(n: Int64, asRead: Bool): Unit {
        if (n <= 0) {
            return
        }
        if (asRead) {
            acc.addDown(n)
        } else {
            acc.addUp(n)
        }
    }

    public func NativePeer(): Option<net.NativeTcpConn> {
        match (slabInner) {
            case Some(s) =>
                return s.NativePeer()
            case None =>
                return None
        }
    }

    public func ReadSlab(slab: RawSlab): (Int64, Option<Exception>) {
        match (slabInner) {
            case Some(s) =>
                let (n, err) = s.ReadSlab(slab)
                acc.addDown(n)
                return (n, err)
            case None =>
                return (0, Some(Exception("tcp tracker: inner is not slab-capable")))
        }
    }

    public func WriteSlab(slab: RawSlab, length: Int64): Option<Exception> {
        match (slabInner) {
            case Some(s) =>
                let err = s.WriteSlab(slab, length)
                if (err.isNone()) {
                    acc.addUp(length)
                }
                return err
            case None =>
                return Some(Exception("tcp tracker: inner is not slab-capable"))
        }
    }

    public func ID(): String {
        return info.UUID.toString()
    }

    public func Info(): TrackerInfo {
        return info
    }

    public func Read(b: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        let (n, err) = conn.Read(b, offset, length)
        acc.addDown(n)
        return (n, err)
    }

    public func ReadBuffer(buffer: buf.Buffer): Option<Exception> {
        let err = conn.ReadBuffer(buffer)
        acc.addDown(Int64(buffer.Len()))
        return err
    }

    public func Write(b: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        let (n, err) = conn.Write(b, offset, length)
        acc.addUp(n)
        return (n, err)
    }

    public func WriteBuffer(buffer: buf.Buffer): Option<Exception> {
        let upload = Int64(buffer.Len())
        let err = conn.WriteBuffer(buffer)
        acc.addUp(upload)
        return err
    }

    public func Close(): Unit {
        if (!closed.compareAndSwap(false, true)) {
            return
        }
        acc.flush()
        manager.Leave(this)
        conn.Close()
    }

    public func Upstream(): Any {
        return conn
    }

    public func ReaderReplaceable(): Bool {
        return conn.ReaderReplaceable()
    }

    public func WriterReplaceable(): Bool {
        return conn.WriterReplaceable()
    }

    public func LocalAddr(): net.Addr {
        return conn.LocalAddr()
    }

    public func RemoteAddr(): net.Addr {
        return conn.RemoteAddr()
    }

    public func SetDeadline(t: Int64): Unit {
        conn.SetDeadline(t)
    }

    public func SetReadDeadline(t: Int64): Unit {
        conn.SetReadDeadline(t)
    }

    public func SetWriteDeadline(t: Int64): Unit {
        conn.SetWriteDeadline(t)
    }

    public func Chains(): constant.Chain {
        return info.Chain
    }

    public func ProviderChains(): constant.Chain {
        return info.ProviderChain
    }

    public func AppendToChains(adapter: constant.ProxyAdapter): Unit {
        conn.AppendToChains(adapter)
    }

    public func RemoteDestination(): String {
        return conn.RemoteDestination()
    }
}

public func NewTCPTracker(conn: constant.Conn, manager: Manager, metadata: constant.Metadata,
    rule: Option<constant.Rule>, uploadTotal: Int64, downloadTotal: Int64, pushToManager: Bool): TCPTracker {
    metadata.RemoteDst = conn.RemoteDestination()

    let info = TrackerInfo(utils.NewUUIDV4(), metadata, uploadTotal, downloadTotal,
        DateTime.now(), conn.Chains(), conn.ProviderChains())

    if (pushToManager) {
        if (uploadTotal > 0) {
            manager.PushUploaded(uploadTotal)
        }
        if (downloadTotal > 0) {
            manager.PushDownloaded(downloadTotal)
        }
    }

    if (rule.isSome()) {
        info.Rule = rule.getOrThrow().RuleType().toString()
        info.RulePayload = rule.getOrThrow().Payload()
    }

    let t = TCPTracker(conn, manager, info, pushToManager)
    manager.Join(t)
    return t
}

// ---- UDP tracker ----

public class UDPTracker <: Tracker & ClosableTracker & constant.PacketConn {
    let conn: constant.PacketConn
    let info: TrackerInfo
    let manager: Manager
    let acc: TrafficAcc
    let closed: AtomicBool = AtomicBool(false)

    init(conn: constant.PacketConn, manager: Manager, info: TrackerInfo, pushToManager: Bool) {
        this.conn = conn
        this.manager = manager
        this.info = info
        this.acc = TrafficAcc(manager, info, pushToManager)
    }

    public func ID(): String {
        return info.UUID.toString()
    }

    public func Info(): TrackerInfo {
        return info
    }

    public func ReadFrom(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, net.Addr, Option<Exception>) {
        let (n, addr, err) = conn.ReadFrom(buffer, offset, length)
        acc.addDown(n)
        return (n, addr, err)
    }

    public func WaitReadFrom(): net.WaitReadFromResult {
        let r = conn.WaitReadFrom()
        acc.addDown(Int64(r.Data.size))
        return r
    }

    public func WriteTo(buffer: Array<Byte>, offset: Int64, length: Int64, addr: net.Addr): (Int64, Option<Exception>) {
        let (n, err) = conn.WriteTo(buffer, offset, length, addr)
        acc.addUp(n)
        return (n, err)
    }

    public func Close(): Unit {
        if (!closed.compareAndSwap(false, true)) {
            return
        }
        acc.flush()
        manager.Leave(this)
        conn.Close()
    }

    public func Upstream(): Any {
        return conn
    }

    public func LocalAddr(): net.Addr {
        return conn.LocalAddr()
    }

    public func SetDeadline(t: Int64): Unit {
        conn.SetDeadline(t)
    }

    public func SetReadDeadline(t: Int64): Unit {
        conn.SetReadDeadline(t)
    }

    public func SetWriteDeadline(t: Int64): Unit {
        conn.SetWriteDeadline(t)
    }

    public func Chains(): constant.Chain {
        return info.Chain
    }

    public func ProviderChains(): constant.Chain {
        return info.ProviderChain
    }

    public func AppendToChains(adapter: constant.ProxyAdapter): Unit {
        conn.AppendToChains(adapter)
    }

    public func RemoteDestination(): String {
        return conn.RemoteDestination()
    }

    public func ResolveUDP(ctx: context.Context, metadata: constant.Metadata): Unit {
        conn.ResolveUDP(ctx, metadata)
    }
}

public func NewUDPTracker(conn: constant.PacketConn, manager: Manager, metadata: constant.Metadata,
    rule: Option<constant.Rule>, uploadTotal: Int64, downloadTotal: Int64, pushToManager: Bool): UDPTracker {
    metadata.RemoteDst = conn.RemoteDestination()

    let info = TrackerInfo(utils.NewUUIDV4(), metadata, uploadTotal, downloadTotal,
        DateTime.now(), conn.Chains(), conn.ProviderChains())

    if (pushToManager) {
        if (uploadTotal > 0) {
            manager.PushUploaded(uploadTotal)
        }
        if (downloadTotal > 0) {
            manager.PushDownloaded(downloadTotal)
        }
    }

    if (rule.isSome()) {
        info.Rule = rule.getOrThrow().RuleType().toString()
        info.RulePayload = rule.getOrThrow().Payload()
    }

    let ut = UDPTracker(conn, manager, info, pushToManager)
    manager.Join(ut)
    return ut
}

// DefaultManager：全局统计管理器（顶层初始化 + 后台 ticker）。
public let DefaultManager = Manager(ledger: Some(EngineInstance.Default().StatisticLedger()))

// 启动 1s ticker（对齐 Go init 中 go handle()）。
let _ = spawn {
    DefaultManager.handle()
}
