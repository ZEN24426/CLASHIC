package mutsumi_base.common.observable

import std.collection.ArrayList
import std.sync.{AtomicInt64, Mutex, Condition}

public let DEFAULT_MAX_OBSERVABLE_QUEUE: Int64 = 1024

// BoundedQueue：头游标 + 延迟压缩的有界 FIFO 队列（O(1) 均摊入出队，队满丢弃最旧条目防慢消费者 OOM）。
class BoundedQueue<T> {
    private var items: ArrayList<T> = ArrayList<T>()
    private var head: Int64 = 0
    private let maxSize: Int64

    init(maxSize: Int64) {
        this.maxSize = if (maxSize > 0) { maxSize } else { DEFAULT_MAX_OBSERVABLE_QUEUE }
    }

    func len(): Int64 {
        return items.size - head
    }

    func push(item: T): Unit {
        if (items.size - head >= maxSize) {
            head += 1
        }
        items.add(item)
        compactIfNeeded()
    }

    func pop(): Option<T> {
        if (head >= items.size) {
            return None
        }
        let it = items[head]
        head += 1
        if (head == items.size) {
            items.clear()
            head = 0
        } else {
            compactIfNeeded()
        }
        return Some(it)
    }

    private func compactIfNeeded(): Unit {
        if (head == items.size) {
            items.clear()
            head = 0
            return
        }
        if (head >= 64 && head * 2 >= items.size) {
            let next = ArrayList<T>()
            var i = head
            while (i < items.size) {
                next.add(items[i])
                i += 1
            }
            items = next
            head = 0
        }
    }
}

public class Iterable<T> {
    private let mon: Mutex = Mutex()
    private let cid: Condition
    private let items: BoundedQueue<T>
    private var closed: Bool = false
    // 订阅者计数：Add 只在确实有人听的时候才进 monitor。无订阅者的日志热路径由
    // 「取锁 + 入队 + 唤醒泵线程」降为一次原子读（规范 §3.3 零锁遥测）。
    // 增减都在 Observable 的 listeners 临界区内完成，所以 Subscribe 返回之后的任何
    // Add 必然看到计数 >=1；与订阅并发的 Add 最多少投「订阅开始之前」那一条。
    private let subs: AtomicInt64 = AtomicInt64(0)

    func Retain(): Unit {
        subs.fetchAdd(1)
    }

    func Release(): Unit {
        subs.fetchSub(1)
    }

    public init() {
        this.items = BoundedQueue<T>(DEFAULT_MAX_OBSERVABLE_QUEUE)
        mon.lock()
        cid = mon.condition()
        mon.unlock()
    }

    public init(maxSize: Int64) {
        this.items = BoundedQueue<T>(maxSize)
        mon.lock()
        cid = mon.condition()
        mon.unlock()
    }

    public func Add(item: T): Unit {
        // 判 == 0 而非 < 1：计数万一被多减成负数，宁可退回原路径（慢但不丢事件）。
        if (subs.load() == 0) {
            return
        }
        mon.lock()
        if (closed) {
            mon.unlock()
            return
        }
        items.push(item)
        cid.notify()
        mon.unlock()
    }

    // 只读探针：当前"有人在听"的计数。原子读、不取 mon 锁 ⇒ 探针本身不会新增持锁站点。
    // 语义是"已订阅且未摘除"，不是"已收到事件"；与 Add 的零锁短路判的是同一个数。
    public func Retained(): Int64 {
        return subs.load()
    }

    public func Close(): Unit {
        mon.lock()
        closed = true
        cid.notifyAll()
        mon.unlock()
    }

    public func Take(): Option<T> {
        mon.lock()
        while (items.len() == 0 && !closed) {
            cid.wait()
        }
        let it = items.pop()
        mon.unlock()
        return it
    }

    public func Poll(): Option<T> {
        mon.lock()
        let it = items.pop()
        mon.unlock()
        return it
    }
}

public class Subscriber<T> {
    private let mon: Mutex = Mutex()
    private let cid: Condition
    private let buffer: BoundedQueue<T>
    private var closed: Bool = false
    var retired: Bool = false

    init() {
        this.buffer = BoundedQueue<T>(DEFAULT_MAX_OBSERVABLE_QUEUE)
        mon.lock()
        cid = mon.condition()
        mon.unlock()
    }

    init(maxSize: Int64) {
        this.buffer = BoundedQueue<T>(maxSize)
        mon.lock()
        cid = mon.condition()
        mon.unlock()
    }

    func Emit(item: T): Unit {
        mon.lock()
        if (closed) {
            mon.unlock()
            return
        }
        buffer.push(item)
        cid.notify()
        mon.unlock()
    }

    func Take(): Option<T> {
        mon.lock()
        while (buffer.len() == 0 && !closed) {
            cid.wait()
        }
        let it = buffer.pop()
        mon.unlock()
        return it
    }

    func Poll(): Option<T> {
        mon.lock()
        let it = buffer.pop()
        mon.unlock()
        return it
    }

    func Len(): Int64 {
        mon.lock()
        let n = buffer.len()
        mon.unlock()
        return n
    }

    func Close(): Unit {
        mon.lock()
        closed = true
        cid.notifyAll()
        mon.unlock()
    }
}

public class Subscription<T> {
    let subscriber: Subscriber<T>

    init(subscriber: Subscriber<T>) {
        this.subscriber = subscriber
    }

    public func Take(): Option<T> {
        return subscriber.Take()
    }

    public func Poll(): Option<T> {
        return subscriber.Poll()
    }

    // Interrupt：唤醒阻塞在 Take() 的读者（对照 Go close(ch) 的接收侧语义）。
    // 只置本订阅者自身的 closed，不触碰 Observable 的其它监听者；幂等。
    public func Interrupt(): Unit {
        subscriber.Close()
    }
}

public class Observable<T> {
    private let iterable: Iterable<T>
    private let listeners: ArrayList<Subscriber<T>>
    private let mutex: Mutex = Mutex()
    private var done: Bool

    public init(iterable: Iterable<T>) {
        this.iterable = iterable
        listeners = ArrayList<Subscriber<T>>()
        done = false
        spawn {
            process()
        }
    }

    private func process(): Unit {
        while (true) {
            match (iterable.Take()) {
                case Some(item) =>
                    mutex.lock()
                    for (sub in listeners) {
                        sub.Emit(item)
                    }
                    mutex.unlock()
                case None =>
                    close()
                    return
            }
        }
    }

    private func close(): Unit {
        mutex.lock()
        done = true
        for (sub in listeners) {
            sub.Close()
        }
        mutex.unlock()
    }

    // SubscriberCount：live 订阅者数（经由 iterable 的原子计数，见 Iterable.Retained）。
    // 为 verify 面 t_logs179 而设——/logs 断连回收的判据必须是这个数回落，而不是"纤程变少"。
    public func SubscriberCount(): Int64 {
        return iterable.Retained()
    }

    public func Subscribe(): Subscription<T> {
        mutex.lock()
        if (done) {
            mutex.unlock()
            throw Exception("observable is closed")
        }
        let subscriber = Subscriber<T>()
        listeners.add(subscriber)
        iterable.Retain()
        mutex.unlock()
        return Subscription<T>(subscriber)
    }

    public func UnSubscribe(sub: Subscription<T>): Unit {
        mutex.lock()
        let subber = sub.subscriber
        // 幂等守卫：removeIf 会把所有 retired 的一次清掉，重复 UnSubscribe 不许再减计数。
        if (!subber.retired) {
            subber.retired = true
            listeners.removeIf { s =>
                s.retired
            }
            iterable.Release()
        }
        mutex.unlock()
        subber.Close()
    }
}
