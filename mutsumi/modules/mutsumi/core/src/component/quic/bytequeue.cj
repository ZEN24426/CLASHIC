package mutsumi_core.component.quic

import std.sync.Mutex

// 区间拷贝（8 字节展开，零分配）：避免切片/Array.copyTo 在热路径制造托管对象。
func copyRangeBytes(dst: Array<Byte>, dstOff: Int64, src: Array<Byte>, srcOff: Int64, n: Int64): Unit {
    if (n <= 0) {
        return
    }
    var i: Int64 = 0
    let lim = n - (n & 7)
    while (i < lim) {
        dst[dstOff + i] = src[srcOff + i]
        dst[dstOff + i + 1] = src[srcOff + i + 1]
        dst[dstOff + i + 2] = src[srcOff + i + 2]
        dst[dstOff + i + 3] = src[srcOff + i + 3]
        dst[dstOff + i + 4] = src[srcOff + i + 4]
        dst[dstOff + i + 5] = src[srcOff + i + 5]
        dst[dstOff + i + 6] = src[srcOff + i + 6]
        dst[dstOff + i + 7] = src[srcOff + i + 7]
        i += 8
    }
    while (i < n) {
        dst[dstOff + i] = src[srcOff + i]
        i += 1
    }
}

// 收侧字节队列：内部用可复用的连续缓冲保存字节，收侧不再按包分配/保留数组对象。
// 出队提供 ReadAll（精确分配一次）与 ReadInto（拷进调用方缓冲、零分配）。
// 所有公开方法由内部互斥锁保护，跨协程 Add/ReadInto/ReadAll/Clear 不会撕裂 head/tail。
public class ByteQueue {
    private let mu: Mutex = Mutex()
    private var buf: Array<Byte> = Array<Byte>(0, repeat: 0)
    private var head: Int64 = 0
    private var tail: Int64 = 0

    public func Add(chunk: Array<Byte>): Unit {
        AddRange(chunk, 0, Int64(chunk.size))
    }

    public func AddRange(src: Array<Byte>, off: Int64, len: Int64): Unit {
        mu.lock()
        try {
            addRangeLocked(src, off, len)
        } finally {
            mu.unlock()
        }
    }

    private func addRangeLocked(src: Array<Byte>, off: Int64, len: Int64): Unit {
        let n = len
        if (n <= 0) {
            return
        }
        let live = tail - head
        if (tail + n > Int64(buf.size)) {
            if (head > 0) {
                if (live + n > Int64(buf.size)) {
                    var ncap = if (buf.size == 0) { Int64(256) } else { Int64(buf.size) * 2 }
                    while (ncap < live + n) {
                        ncap *= 2
                    }
                    let nb = Array<Byte>(ncap, repeat: 0)
                    copyRangeBytes(nb, 0, buf, head, live)
                    buf = nb
                } else {
                    copyRangeBytes(buf, 0, buf, head, live)
                }
                head = 0
                tail = live
            }
            if (tail + n > Int64(buf.size)) {
                var ncap = if (buf.size == 0) { Int64(256) } else { Int64(buf.size) }
                while (ncap < tail + n) {
                    ncap *= 2
                }
                let nb = Array<Byte>(ncap, repeat: 0)
                copyRangeBytes(nb, 0, buf, 0, tail)
                buf = nb
            }
        }
        copyRangeBytes(buf, tail, src, off, n)
        tail += n
    }

    public func Size(): Int64 {
        mu.lock()
        try {
            return tail - head
        } finally {
            mu.unlock()
        }
    }

    private func trimIfEmpty(): Unit {
        if (head == tail) {
            head = 0
            tail = 0
            if (Int64(buf.size) > 1024 * 1024) {
                buf = Array<Byte>(0, repeat: 0)
            }
        }
    }

    public func ReadInto(dst: Array<Byte>, offset: Int64, length: Int64): Int64 {
        mu.lock()
        try {
            let avail = tail - head
            if (avail <= 0 || length <= 0) {
                trimIfEmpty()
                return 0
            }
            let n = if (avail < length) { avail } else { length }
            copyRangeBytes(dst, offset, buf, head, n)
            head += n
            trimIfEmpty()
            return n
        } finally {
            mu.unlock()
        }
    }

    // 取走全部字节并清空：队列不再持有 chunk 引用，大队不会像 ArrayList 那样留着容量。
    public func ReadAll(): Array<Byte> {
        mu.lock()
        try {
            let total = tail - head
            if (total == 0) {
                trimIfEmpty()
                return Array<Byte>(0, repeat: 0)
            }
            let out = Array<Byte>(total, repeat: 0)
            copyRangeBytes(out, 0, buf, head, total)
            head = 0
            tail = 0
            if (Int64(buf.size) > 1024 * 1024) {
                buf = Array<Byte>(0, repeat: 0)
            }
            return out
        } finally {
            mu.unlock()
        }
    }

    public func Clear(): Unit {
        mu.lock()
        try {
            head = 0
            tail = 0
            if (Int64(buf.size) > 262144) {
                buf = Array<Byte>(0, repeat: 0)
            }
        } finally {
            mu.unlock()
        }
    }
}
