package mutsumi_base.common.net

// Pipe：对照 mihomo common/net/deadline/pipe_sing.go 的 Pipe()（Dns 出站 TCP 劫持用）。
// 差异：
//   - 每方向固定 64KiB 环形缓冲（总计 128KiB 固定数组，写路径零 per-write 分配）：
//     写满时 Condition 背压等待，读空时阻塞等待；Close 立即唤醒并使读端先排空已缓冲字节
//     再返回 EOF（sing pipe Close 语义，坑 234）；
//   - 读/写超时经 SetDeadline/SetReadDeadline/SetWriteDeadline 绝对 Unix 毫秒时间戳控制
//     （0 清除，无 deadline 时 Condition.wait() 真阻塞、零周期性唤醒）；
//   - pipe 为单共享对象：任一端 Close 即双端关闭（写 ErrClosed；读端已缓冲字节保留可读）。

import std.sync.{Mutex, Condition}
import std.time.DateTime

let pipeRingCap: Int64 = 64 * 1024

class pipeAddr <: Addr {
    public func Network(): String {
        return "pipe"
    }

    public func toString(): String {
        return "pipe"
    }
}

class pipePair {
    let mon = Mutex()
    let cid: Condition
    // bufA：A 端可读环形缓冲（B 写入）；bufB：B 端可读环形缓冲（A 写入）
    let bufA: Array<Byte> = Array<Byte>(pipeRingCap, repeat: 0)
    let bufB: Array<Byte> = Array<Byte>(pipeRingCap, repeat: 0)
    var headA: Int64 = 0
    var lenA: Int64 = 0
    var headB: Int64 = 0
    var lenB: Int64 = 0
    var closed = false
    var readDeadlineA: Int64 = 0
    var readDeadlineB: Int64 = 0
    var writeDeadlineA: Int64 = 0
    var writeDeadlineB: Int64 = 0

    init() {
        mon.lock()
        cid = mon.condition()
        mon.unlock()
    }

    func nowMs(): Int64 {
        return DateTime.now().toUnixTimeStamp().toMilliseconds()
    }
}

class pipeEnd <: Conn {
    private let pair: pipePair
    private let isA: Bool

    init(pair: pipePair, isA: Bool) {
        this.pair = pair
        this.isA = isA
    }

    private func readDeadline(): Int64 {
        return if (isA) { pair.readDeadlineA } else { pair.readDeadlineB }
    }

    private func writeDeadline(): Int64 {
        return if (isA) { pair.writeDeadlineA } else { pair.writeDeadlineB }
    }

    public func Read(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        if (length <= 0) {
            return (0, None)
        }
        let buf = if (isA) { pair.bufA } else { pair.bufB }
        pair.mon.lock()
        while (true) {
            let curLen = if (isA) { pair.lenA } else { pair.lenB }
            if (curLen > 0) {
                let head = if (isA) { pair.headA } else { pair.headB }
                let n = if (length < curLen) { length } else { curLen }
                let first = pipeRingCap - head
                if (n <= first) {
                    buffer[offset..(offset + n)] = buf[head..(head + n)]
                } else {
                    buffer[offset..(offset + first)] = buf[head..pipeRingCap]
                    let rest = n - first
                    buffer[(offset + first)..(offset + n)] = buf[0..rest]
                }
                let newHead = (head + n) % pipeRingCap
                if (isA) {
                    pair.headA = newHead
                    pair.lenA = curLen - n
                } else {
                    pair.headB = newHead
                    pair.lenB = curLen - n
                }
                pair.cid.notifyAll()
                pair.mon.unlock()
                return (n, None)
            }
            if (pair.closed) {
                pair.mon.unlock()
                return (0, Some(EOFException()))
            }
            let dl = readDeadline()
            if (dl > 0) {
                let remain = dl - pair.nowMs()
                if (remain <= 0) {
                    pair.mon.unlock()
                    return (0, Some(NetTimeoutException("i/o timeout")))
                }
                pair.cid.wait(timeout: Duration.millisecond * remain)
            } else {
                pair.cid.wait()
            }
        }
        return (0, None) // 不可达
    }

    public func Write(buffer: Array<Byte>, offset: Int64, length: Int64): (Int64, Option<Exception>) {
        if (length <= 0) {
            return (0, None)
        }
        // A 写 bufB，B 写 bufA
        let buf = if (isA) { pair.bufB } else { pair.bufA }
        var written: Int64 = 0
        pair.mon.lock()
        while (written < length) {
            if (pair.closed) {
                pair.mon.unlock()
                let err = ErrClosedException()
                if (written > 0) {
                    return (written, Some(err))
                }
                return (0, Some(err))
            }
            let wdl = writeDeadline()
            if (wdl > 0 && pair.nowMs() > wdl) {
                pair.mon.unlock()
                let err = NetTimeoutException("i/o timeout")
                if (written > 0) {
                    return (written, Some(err))
                }
                return (0, Some(err))
            }
            let curLen = if (isA) { pair.lenB } else { pair.lenA }
            let space = pipeRingCap - curLen
            if (space <= 0) {
                if (wdl > 0) {
                    let remain = wdl - pair.nowMs()
                    if (remain <= 0) {
                        pair.mon.unlock()
                        let err = NetTimeoutException("i/o timeout")
                        if (written > 0) {
                            return (written, Some(err))
                        }
                        return (0, Some(err))
                    }
                    pair.cid.wait(timeout: Duration.millisecond * remain)
                } else {
                    pair.cid.wait()
                }
                continue
            }
            let head = if (isA) { pair.headB } else { pair.headA }
            let tail = (head + curLen) % pipeRingCap
            let remainW = length - written
            let n = if (remainW < space) { remainW } else { space }
            let first = pipeRingCap - tail
            if (n <= first) {
                buf[tail..(tail + n)] = buffer[(offset + written)..(offset + written + n)]
            } else {
                buf[tail..pipeRingCap] = buffer[(offset + written)..(offset + written + first)]
                let rest = n - first
                buf[0..rest] = buffer[(offset + written + first)..(offset + written + n)]
            }
            if (isA) {
                pair.lenB = curLen + n
            } else {
                pair.lenA = curLen + n
            }
            written += n
            pair.cid.notifyAll()
        }
        pair.mon.unlock()
        return (written, None)
    }

    public func Close(): Unit {
        // sing pipe 语义：Close 仅标记"不再有新数据"，
        // 已缓冲字节保留可读（Read 队列优先），读尽后返回 EOF。
        // 不可清空缓冲——tunnel 关闭写端时读端可能尚未读完（HTTP plain
        // 代理 body 丢失实测，坑 234）。
        pair.mon.lock()
        pair.closed = true
        pair.cid.notifyAll()
        pair.mon.unlock()
    }

    public func LocalAddr(): Addr {
        return pipeAddr()
    }

    public func RemoteAddr(): Addr {
        return pipeAddr()
    }

    public func SetDeadline(t: Int64): Unit {
        pair.mon.lock()
        if (isA) {
            pair.readDeadlineA = t
            pair.writeDeadlineA = t
        } else {
            pair.readDeadlineB = t
            pair.writeDeadlineB = t
        }
        pair.cid.notifyAll()
        pair.mon.unlock()
    }

    public func SetReadDeadline(t: Int64): Unit {
        pair.mon.lock()
        if (isA) {
            pair.readDeadlineA = t
        } else {
            pair.readDeadlineB = t
        }
        pair.cid.notifyAll()
        pair.mon.unlock()
    }

    public func SetWriteDeadline(t: Int64): Unit {
        pair.mon.lock()
        if (isA) {
            pair.writeDeadlineA = t
        } else {
            pair.writeDeadlineB = t
        }
        pair.cid.notifyAll()
        pair.mon.unlock()
    }
}

// Pipe：创建一对内存连接，一端写入的数据在另一端可读（Dns 出站用）。
public func Pipe(): (Conn, Conn) {
    let pair = pipePair()
    return (pipeEnd(pair, true), pipeEnd(pair, false))
}
