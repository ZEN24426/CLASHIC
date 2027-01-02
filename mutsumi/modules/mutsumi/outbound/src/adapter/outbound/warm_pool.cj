package mutsumi_outbound.adapter.outbound

import std.collection.{ArrayList, HashMap}
import std.sync.Mutex
import std.time.DateTime

import mutsumi_base.common.net
import mutsumi_core.common

private class WarmPoolEntry {
    let conn: net.Conn
    let addedAtMs: Int64

    init(conn: net.Conn, addedAtMs: Int64) {
        this.conn = conn
        this.addedAtMs = addedAtMs
    }
}

func warmPoolNowMs(): Int64 {
    return DateTime.now().toUnixTimeStamp().toMilliseconds()
}

// 非阻塞活性探针：沿 WithUpstream 解包到 NativeTcpConn 做 MSG_PEEK；
// 对端 FIN/RST（PeekIdleNonBlocking == 0）判死，EOF/未读残留交给上层首写回退兜底。
func isWarmIdleConnAlive(c: net.Conn): Bool {
    match (net.FindUpstream<net.NativeTcpConn>(c)) {
        case Some(raw) => raw.PeekIdleNonBlocking() != 0
        case None => true
    }
}

// —— 退后台收缩接线 ——
// 池实例在 init 自注册、closePool 自注销；收缩钩子全局只装一份，钩子体只读注册表，
// 注册表为空时返回 0 ⇒ 不持有任何池句柄，也不需要按实例反注册钩子。
private let warmRegistryMu: Mutex = Mutex()
private let warmRegistry: HashMap<Int64, WarmConnPool> = HashMap<Int64, WarmConnPool>()
private var warmPoolSeq: Int64 = 0
private var warmHookInstalled: Bool = false

private func warmRegistryAdd(p: WarmConnPool): Int64 {
    var needInstall = false
    warmRegistryMu.lock()
    warmPoolSeq += 1
    let id = warmPoolSeq
    warmRegistry.add(id, p)
    if (!warmHookInstalled) {
        warmHookInstalled = true
        needInstall = true
    }
    warmRegistryMu.unlock()
    if (needInstall) {
        common.RegisterShrinkHook("warm-pool", { _: Bool => warmRegistryDrainIdle() })
    }
    return id
}

private func warmRegistryRemove(id: Int64): Unit {
    warmRegistryMu.lock()
    warmRegistry.remove(id)
    warmRegistryMu.unlock()
}

// warmRegistryDrainIdle：锁内只拍快照，Close 一律在锁外（连接 Close 可能阻塞）。
private func warmRegistryDrainIdle(): Int64 {
    let snapshot = ArrayList<WarmConnPool>()
    warmRegistryMu.lock()
    for ((_, p) in warmRegistry) {
        snapshot.add(p)
    }
    warmRegistryMu.unlock()
    var dropped: Int64 = 0
    for (p in snapshot) {
        dropped += p.drainIdleForShrink()
    }
    return dropped
}

// WarmConnPool：主力 TCP+TLS 出站“已完成 TCP+TLS 握手、未写任何协议目标头”的干净底层连接池。
// 契约：
//   - 每节点 maxIdle（默认 2）上限、idleTtlMs（默认 20s）短 TTL；
//   - 零后台轮询协程，过期清理只在 put/take/size 惰性发生；
//   - 取出前跑非阻塞 MSG_PEEK 探针；池关闭（closePool）后 put 直接关闭新连接、take 恒 None；
//   - clear() 只清空当前存量，供 ResetSession() 调用，不阻止后续预热。
public class WarmConnPool {
    private let maxIdle: Int64
    private let idleTtlMs: Int64
    private let mu: Mutex = Mutex()
    private var items: ArrayList<WarmPoolEntry> = ArrayList<WarmPoolEntry>()
    private var closed: Bool = false
    private var regId: Int64 = -1

    public init(maxIdle!: Int64 = 2, idleTtlMs!: Int64 = 20000) {
        this.maxIdle = if (maxIdle > 0) { maxIdle } else { 1 }
        this.idleTtlMs = if (idleTtlMs > 0) { idleTtlMs } else { 1 }
    }

    // 锁内摘出过期项，锁外统一 Close。
    private func drainExpiredLocked(nowMs: Int64, dead: ArrayList<net.Conn>): Unit {
        var i: Int64 = 0
        while (i < items.size) {
            if (nowMs - items[i].addedAtMs >= idleTtlMs) {
                dead.add(items[i].conn)
                items.remove(i..(i + 1))
            } else {
                i += 1
            }
        }
    }

    public func put(c: net.Conn): Unit {
        let toClose = ArrayList<net.Conn>()
        var reject = false
        mu.lock()
        if (closed) {
            reject = true
        } else {
            // 首次入池才注册收缩钩子（未入过池的实例不进注册表，测试/临时池零驻留）。
            if (regId < 0) {
                regId = warmRegistryAdd(this)
            }
            drainExpiredLocked(warmPoolNowMs(), toClose)
            if (items.size >= maxIdle) {
                toClose.add(items[0].conn)
                items.remove(0..1)
            }
            items.add(WarmPoolEntry(c, warmPoolNowMs()))
        }
        mu.unlock()
        for (d in toClose) {
            d.Close()
        }
        if (reject) {
            c.Close()
        }
    }

    public func take(): Option<net.Conn> {
        while (true) {
            let dead = ArrayList<net.Conn>()
            var cand: Option<net.Conn> = None
            mu.lock()
            if (closed) {
                mu.unlock()
                return None
            }
            drainExpiredLocked(warmPoolNowMs(), dead)
            if (items.size > 0) {
                let idx = items.size - 1
                cand = Some(items[idx].conn)
                items.remove(idx..(idx + 1))
            }
            mu.unlock()
            for (d in dead) {
                d.Close()
            }
            match (cand) {
                case None => return None
                case Some(c) =>
                    if (isWarmIdleConnAlive(c)) {
                        return Some(c)
                    }
                    c.Close()
            }
        }
        return None
    }

    public func size(): Int64 {
        let dead = ArrayList<net.Conn>()
        mu.lock()
        drainExpiredLocked(warmPoolNowMs(), dead)
        let n = items.size
        mu.unlock()
        for (d in dead) {
            d.Close()
        }
        return n
    }

    // 清空存量但池仍可继续 put（ResetSession 语义）。
    public func clear(): Unit {
        let old = ArrayList<net.Conn>()
        mu.lock()
        for (e in items) {
            old.add(e.conn)
        }
        items.clear()
        mu.unlock()
        for (c in old) {
            c.Close()
        }
    }

    // drainIdleForShrink：退后台收缩用——关闭并丢弃全部空闲预热连接，返回丢弃条数。
    // 池本身保持可用（等价 clear 语义），已在飞的业务连接不在池内、不受影响。
    public func drainIdleForShrink(): Int64 {
        let old = ArrayList<net.Conn>()
        mu.lock()
        let n = items.size
        for (e in items) {
            old.add(e.conn)
        }
        items.clear()
        mu.unlock()
        for (c in old) {
            c.Close()
        }
        return n
    }

    // 永久关闭池（节点 Close 语义）：幂等，后续 put 直接拒绝并关闭。
    public func closePool(): Unit {
        let old = ArrayList<net.Conn>()
        var id: Int64 = -1
        mu.lock()
        closed = true
        for (e in items) {
            old.add(e.conn)
        }
        items.clear()
        id = regId
        regId = -1
        mu.unlock()
        for (c in old) {
            c.Close()
        }
        if (id >= 0) {
            warmRegistryRemove(id)
        }
    }

    public func isClosed(): Bool {
        mu.lock()
        let v = closed
        mu.unlock()
        return v
    }
}

// WarmFirstWriteRetryConn：池命中连接的首次业务写若失败（取后瞬间被对端断开的竞态），
// 关闭旧连接，经 rebuild 全新直拨重建完整协议流并无感重放首帧一次；首写成功后不再重试。
public class WarmFirstWriteRetryConn <: net.Conn {
    private let mu: Mutex = Mutex()
    private var inner: net.Conn
    private let rebuild: () -> (Option<net.Conn>, Option<Exception>)
    private var retried: Bool = false
    private var closed: Bool = false

    public init(inner: net.Conn, rebuild: () -> (Option<net.Conn>, Option<Exception>)) {
        this.inner = inner
        this.rebuild = rebuild
    }

    public func Write(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        let cur = inner
        let (wn, werr) = cur.Write(buffer, offset, length)
        if (werr.isNone()) {
            return (wn, werr)
        }
        mu.lock()
        if (retried || closed) {
            mu.unlock()
            return (wn, werr)
        }
        retried = true
        mu.unlock()

        let (newOpt, rerr) = rebuild()
        if (rerr.isSome() || newOpt.isNone()) {
            return (wn, werr)
        }
        let newConn = newOpt.getOrThrow()
        var oldToClose: Option<net.Conn> = None
        var isClosed = false
        mu.lock()
        if (closed) {
            isClosed = true
        } else {
            oldToClose = Some(inner)
            inner = newConn
        }
        mu.unlock()
        match (oldToClose) {
            case Some(o) => o.Close()
            case None => ()
        }
        if (isClosed) {
            newConn.Close()
            return (wn, werr)
        }
        return newConn.Write(buffer, offset, length)
    }

    public func Read(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        return inner.Read(buffer, offset, length)
    }

    public func Close(): Unit {
        var c: Option<net.Conn> = None
        mu.lock()
        if (!closed) {
            closed = true
            c = Some(inner)
        }
        mu.unlock()
        match (c) {
            case Some(v) => v.Close()
            case None => ()
        }
    }

    public func LocalAddr(): net.Addr {
        return inner.LocalAddr()
    }

    public func RemoteAddr(): net.Addr {
        return inner.RemoteAddr()
    }

    public func SetDeadline(t: Int64): Unit {
        inner.SetDeadline(t)
    }

    public func SetReadDeadline(t: Int64): Unit {
        inner.SetReadDeadline(t)
    }

    public func SetWriteDeadline(t: Int64): Unit {
        inner.SetWriteDeadline(t)
    }
}
