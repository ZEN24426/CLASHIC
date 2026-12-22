package clashic.vpn

import std.collection.ArrayList
import std.sync.AtomicBool
import std.unittest.*
import std.unittest.testmacro.*

/**
 * TunConnection 测试（原 TunConnection.test.mjs 16 测移植）。
 *
 * 同步模型偏差（相对 TS 微任务时序）：
 * - T11：TS 中 create 经微任务排队、authorize 回调从不运行；仓颉同步
 *   模型 authorize 会进入（在门控处阻塞），保护核心改为断言后端零调用。
 * - 事件等待用 LaunchEventLog + 门控 AtomicBool 替代 JS 微任务时序。
 */

// ===== 共享基建（四连链测试文件共用） =====

/** 跨线程结果盒：spawn 体内异常必须捕获，绝不让线程异常终止进程。 */
class FourChainErrBox {
    public var done: Bool = false
    public var err: Option<Exception> = None
}

class FourChainIntBox {
    public var value: Int64 = 0
}

class FourChainBoolBox {
    public var value: Bool = false
}

class FourChainHandleBox {
    public var handle: Option<TunShutdownHandle> = None
}

/** 循环引用盒：authorize 闭包需要引用尚未构造完成的 TunConnection。 */
class TunRefBox {
    public var conn: Option<TunConnection> = None
}

/** 执行 body 并捕获其异常（不断言必败，由调用方检查 err/done）。 */
func fourChainExpectRejected<T>(body: () -> T): FourChainErrBox {
    let box = FourChainErrBox()
    try {
        let _ = body()
    } catch (e: Exception) {
        box.err = Some(e)
    }
    return box
}

func fourChainSucceeded(box: FourChainErrBox): Bool {
    return box.err.isNone()
}

func fourChainRejectedWith(box: FourChainErrBox, needle: String): Bool {
    if (box.err.isNone()) {
        return false
    }
    return ((box.err.getOrThrow()).message).contains(needle)
}

func fourChainStartsWith(s: String, prefix: String): Bool {
    let a = s.toArray()
    let b = prefix.toArray()
    if (a.size < b.size) {
        return false
    }
    var i: Int64 = 0
    while (i < b.size) {
        if (a[i] != b[i]) {
            return false
        }
        i += 1
    }
    return true
}

func fourChainCount(events: Array<String>, event: String): Int64 {
    var n: Int64 = 0
    for (e in events) {
        if (e == event) {
            n += 1
        }
    }
    return n
}

func fourChainCountPrefix(events: Array<String>, prefix: String): Int64 {
    var n: Int64 = 0
    for (e in events) {
        if (fourChainStartsWith(e, prefix)) {
            n += 1
        }
    }
    return n
}

func fourChainIndexOf(events: Array<String>, event: String): Int64 {
    var i: Int64 = 0
    while (i < events.size) {
        if (events[i] == event) {
            return i
        }
        i += 1
    }
    return -1
}

func fourChainTail(events: Array<String>, n: Int64): Array<String> {
    var start: Int64 = events.size - n
    if (start < 0) {
        start = 0
    }
    let out = ArrayList<String>()
    var i: Int64 = start
    while (i < events.size) {
        out.add(events[i])
        i += 1
    }
    return out.toArray()
}

/** 轮询等待谓词为真（30 秒上限，避免测试挂死）。 */
func fourChainWaitUntil(pred: () -> Bool): Bool {
    var spins: Int64 = 0
    while (!pred() && spins < 30000) {
        sleep(Duration.millisecond)
        spins += 1
    }
    return pred()
}

/** TUN 测试后端：override 存在时完全接管（含日志），默认路径仅计数。 */
class TunTestBackend <: TunBackend {
    public let log: LaunchEventLog
    public var createOverride: Option<() -> Int64> = None
    public var destroyOverride: Option<() -> Unit> = None
    public var invalidateOverride: Option<() -> Unit> = None
    public var consumeCreateOverride: Option<(Exception) -> Bool> = None
    public var consumeDestroyOverride: Option<(Exception) -> Bool> = None
    public let creates: FourChainIntBox = FourChainIntBox()
    public let destroys: FourChainIntBox = FourChainIntBox()

    public init(log: LaunchEventLog) {
        this.log = log
    }

    public func create(): Int64 {
        match (this.createOverride) {
            case Some(f) =>
                return f()
            case None =>
                this.creates.value += 1
                return 7
        }
    }

    public func destroy(): Unit {
        match (this.destroyOverride) {
            case Some(f) =>
                f()
            case None =>
                this.destroys.value += 1
        }
    }

    public func invalidate(): Unit {
        match (this.invalidateOverride) {
            case Some(f) => f()
            case None => ()
        }
    }

    public func consumeCreateNotDispatchedProof(error: Exception): Bool {
        match (this.consumeCreateOverride) {
            case Some(f) => return f(error)
            case None => return false
        }
    }

    public func consumeDestroyUncertainProof(error: Exception): Bool {
        match (this.consumeDestroyOverride) {
            case Some(f) => return f(error)
            case None => return false
        }
    }
}

/** 基类操作在子类中保持可用（原 class Adapter extends TunConnection）。 */
class TunTestSubclass <: TunConnection {
    public init(authorize: () -> Unit, backend: TunBackend) {
        super(authorize, backend)
    }
}

@Test
class TunConnectionTests {
    // 1. safety gate rejects before any system operation
    @TestCase
    func safetyGateRejectsBeforeAnySystemOperation() {
        let log = LaunchEventLog()
        let backend = TunTestBackend(log)
        let lease = TunConnection({ => throw Exception("not verified") }, backend)
        let box = fourChainExpectRejected({ => lease.create() })
        @Assert(fourChainRejectedWith(box, "authorization denied"))
        @Assert(lease.state == TunState.Idle)
        @Assert(backend.creates.value == 0)
        @Assert(backend.destroys.value == 0)
    }

    // 2. caller cannot replace instance internals to bypass the gate
    //（原 Reflect 篡改测试：仓颉私有成员由语言封装保护）
    @TestCase
    func instanceInternalsAreLanguageSealedAndGateCannotBeBypassed() {
        let log = LaunchEventLog()
        let backend = TunTestBackend(log)
        let lease = TunConnection({ => throw Exception("not verified") }, backend)
        let box = fourChainExpectRejected({ => lease.create() })
        @Assert(fourChainRejectedWith(box, "authorization denied"))
        let box2 = fourChainExpectRejected({ => lease.create() })
        @Assert(fourChainRejectedWith(box2, "authorization denied"))
        @Assert(lease.state == TunState.Idle)
        @Assert(backend.creates.value == 0)
    }

    // 3. system TUN floor proceeds and still runs the authorize callback first
    @TestCase
    func systemTunFloorRunsAuthorizeCallbackFirst() {
        let log = LaunchEventLog()
        let backend = TunTestBackend(log)
        let authorized = FourChainIntBox()
        let lease = TunConnection({ =>
            assertSystemTunStartBlocked({ => authorized.value += 1 })
        }, backend)
        let fd = lease.create()
        @Assert(fd == 7)
        @Assert(authorized.value == 1)
        @Assert(backend.creates.value == 1)
        lease.destroy()
        @Assert(lease.state == TunState.Closed)
    }

    // 4. base operations remain usable in a subclass
    @TestCase
    func baseOperationsRemainUsableInSubclass() {
        let log = LaunchEventLog()
        let backend = TunTestBackend(log)
        let lease = TunTestSubclass({ => () }, backend)
        let fd = lease.create()
        @Assert(fd == 7)
        lease.destroy()
        @Assert(lease.state == TunState.Closed)
    }

    // 5. reentrant authorization cannot start a second create
    @TestCase
    func reentrantAuthorizationCannotStartSecondCreate() {
        let log = LaunchEventLog()
        let backend = TunTestBackend(log)
        let ref = TunRefBox()
        let nested = FourChainErrBox()
        let lease = TunConnection({ =>
            let inner = fourChainExpectRejected({ => (ref.conn.getOrThrow()).create() })
            nested.err = inner.err
        }, backend)
        ref.conn = Some(lease)
        let fd = lease.create()
        @Assert(fd == 7)
        @Assert(fourChainRejectedWith(nested, "not idle"))
        @Assert(backend.creates.value == 1)
        lease.destroy()
        @Assert(lease.state == TunState.Closed)
    }

    // 6. only a successful create establishes destroy ownership
    @TestCase
    func onlySuccessfulCreateEstablishesDestroyOwnership() {
        let log = LaunchEventLog()
        let backend = TunTestBackend(log)
        backend.createOverride = Some({ => throw Exception("system") })
        let lease = TunConnection({ => () }, backend)
        let box = fourChainExpectRejected({ => lease.create() })
        @Assert(fourChainRejectedWith(box, "reconciliation"))
        @Assert(lease.state == TunState.Uncertain)
        let dbox = fourChainExpectRejected({ => lease.destroy() })
        @Assert(fourChainRejectedWith(dbox, "not confirmed"))
        let cbox = fourChainExpectRejected({ => lease.create() })
        @Assert(fourChainRejectedWith(cbox, "not idle"))
        @Assert(backend.destroys.value == 0)
    }

    // 7. creation and destruction are serialized and destruction may be retried
    @TestCase
    func creationAndDestructionAreSerializedAndDestroyMayBeRetried() {
        let log = LaunchEventLog()
        let backend = TunTestBackend(log)
        let release = AtomicBool(false)
        backend.createOverride = Some({ =>
            log.push("backend-create")
            launchWaitGate(release)
            return 7
        })
        let attempts = FourChainIntBox()
        backend.destroyOverride = Some({ =>
            attempts.value += 1
            if (attempts.value == 1) {
                throw Exception("system")
            }
        })
        let lease = TunConnection({ => () }, backend)
        let createBox = FourChainErrBox()
        let createFut = spawn {
            try {
                createBox.done = lease.create() == 7
            } catch (e: Exception) {
                createBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(log, "backend-create"))
        let second = fourChainExpectRejected({ => lease.create() })
        @Assert(fourChainRejectedWith(second, "not idle"))
        let early = fourChainExpectRejected({ => lease.destroy() })
        @Assert(fourChainRejectedWith(early, "not confirmed"))
        release.store(true)
        createFut.get()
        @Assert(createBox.done)
        let d1 = fourChainExpectRejected({ => lease.destroy() })
        @Assert(fourChainRejectedWith(d1, "failed"))
        @Assert(lease.state == TunState.Active)
        lease.destroy()
        lease.destroy()
        @Assert(attempts.value == 2)
        @Assert(lease.state == TunState.Closed)
    }

    // 8. a resolved but invalid descriptor is never returned and still permits cleanup
    @TestCase
    func resolvedInvalidDescriptorIsNeverReturnedButPermitsCleanup() {
        let log = LaunchEventLog()
        let backend = TunTestBackend(log)
        backend.createOverride = Some({ => -1 })
        let lease = TunConnection({ => () }, backend)
        let box = fourChainExpectRejected({ => lease.create() })
        @Assert(fourChainRejectedWith(box, "invalid"))
        @Assert(lease.state == TunState.Active)
        lease.destroy()
        @Assert(backend.destroys.value == 1)
    }

    // 9. out-of-range native descriptors are rejected while preserving cleanup
    //（1.5/NaN/Infinity 在 Int64 模型中不可表示，不移植）
    @TestCase
    func outOfRangeDescriptorsAreRejectedButCleanupPreserved() {
        let fds: Array<Int64> = [2147483648, 4294967303, 9223372036854775807, -1]
        for (fd in fds) {
            let log = LaunchEventLog()
            let backend = TunTestBackend(log)
            backend.createOverride = Some({ => fd })
            let lease = TunConnection({ => () }, backend)
            let box = fourChainExpectRejected({ => lease.create() })
            @Assert(fourChainRejectedWith(box, "invalid"))
            @Assert(lease.state == TunState.Active)
            lease.destroy()
            @Assert(backend.destroys.value == 1)
            @Assert(lease.state == TunState.Closed)
        }
    }

    // 10. native descriptor integer endpoints remain representable
    @TestCase
    func nativeDescriptorIntegerEndpointsRemainRepresentable() {
        let fds: Array<Int64> = [0, 2147483647]
        for (fd in fds) {
            let log = LaunchEventLog()
            let backend = TunTestBackend(log)
            backend.createOverride = Some({ => fd })
            let lease = TunConnection({ => () }, backend)
            let got = lease.create()
            @Assert(got == fd)
            lease.destroy()
        }
    }

    // 11. shutdown immediately invalidates a queued create before system calls
    //（偏差：同步模型 authorize 回调会进入；核心保证为后端零调用）
    @TestCase
    func shutdownInvalidatesInFlightCreateBeforeSystemCalls() {
        let log = LaunchEventLog()
        let backend = TunTestBackend(log)
        let release = AtomicBool(false)
        let lease = TunConnection({ =>
            log.push("authorize")
            launchWaitGate(release)
        }, backend)
        let createBox = FourChainErrBox()
        let createFut = spawn {
            try {
                createBox.done = lease.create() == 7
            } catch (e: Exception) {
                createBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(log, "authorize"))
        let handle = lease.shutdown()
        release.store(true)
        createFut.get()
        @Assert(fourChainRejectedWith(createBox, "closing"))
        let again = fourChainExpectRejected({ => lease.create() })
        @Assert(fourChainRejectedWith(again, "not idle"))
        handle.join()
        @Assert(lease.state == TunState.Closed)
        @Assert(backend.creates.value == 0)
        @Assert(backend.destroys.value == 0)
    }

    // 12. shutdown during create never exposes late fd and destroys once
    @TestCase
    func shutdownDuringCreateNeverExposesLateFdAndDestroysOnce() {
        let log = LaunchEventLog()
        let backend = TunTestBackend(log)
        let release = AtomicBool(false)
        backend.createOverride = Some({ =>
            log.push("backend-create")
            launchWaitGate(release)
            return 7
        })
        let lease = TunConnection({ => () }, backend)
        let createBox = FourChainErrBox()
        let createFut = spawn {
            try {
                createBox.done = lease.create() == 7
            } catch (e: Exception) {
                createBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(log, "backend-create"))
        let first = lease.shutdown()
        let second = lease.shutdown()
        let again = fourChainExpectRejected({ => lease.create() })
        @Assert(fourChainRejectedWith(again, "not idle"))
        @Assert(backend.destroys.value == 0)
        release.store(true)
        createFut.get()
        @Assert(fourChainRejectedWith(createBox, "shutdown"))
        first.join()
        second.join()
        @Assert(backend.destroys.value == 1)
        @Assert(lease.state == TunState.Closed)
    }

    // 13. shutdown after a rejected create keeps unknown ownership without destroying
    @TestCase
    func shutdownAfterRejectedCreateKeepsUnknownOwnership() {
        let log = LaunchEventLog()
        let backend = TunTestBackend(log)
        let release = AtomicBool(false)
        backend.createOverride = Some({ =>
            log.push("backend-create")
            launchWaitGate(release)
            throw Exception("system")
        })
        let lease = TunConnection({ => () }, backend)
        let createBox = FourChainErrBox()
        let createFut = spawn {
            try {
                createBox.done = lease.create() == 7
            } catch (e: Exception) {
                createBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(log, "backend-create"))
        let handle = lease.shutdown()
        let again = fourChainExpectRejected({ => lease.create() })
        @Assert(fourChainRejectedWith(again, "not idle"))
        release.store(true)
        createFut.get()
        @Assert(fourChainRejectedWith(createBox, "reconciliation"))
        let joinBox = fourChainExpectRejected({ => handle.join() })
        @Assert(fourChainRejectedWith(joinBox, "reconciliation"))
        let againShutdown = lease.shutdown()
        let joinBox2 = fourChainExpectRejected({ => againShutdown.join() })
        @Assert(fourChainRejectedWith(joinBox2, "reconciliation"))
        let againCreate = fourChainExpectRejected({ => lease.create() })
        @Assert(fourChainRejectedWith(againCreate, "not idle"))
        @Assert(lease.state == TunState.Uncertain)
        @Assert(backend.destroys.value == 0)
    }

    // 14. shutdown after destroy failure permits cleanup retry but never restart
    @TestCase
    func shutdownAfterDestroyFailurePermitsCleanupRetryButNeverRestart() {
        let log = LaunchEventLog()
        let backend = TunTestBackend(log)
        let destroys = FourChainIntBox()
        backend.destroyOverride = Some({ =>
            destroys.value += 1
            if (destroys.value == 1) {
                throw Exception("system")
            }
        })
        let lease = TunConnection({ => () }, backend)
        let fd = lease.create()
        @Assert(fd == 7)
        let handle1 = lease.shutdown()
        let join1 = fourChainExpectRejected({ => handle1.join() })
        @Assert(fourChainRejectedWith(join1, "destroy failed"))
        @Assert(lease.state == TunState.Active)
        let again = fourChainExpectRejected({ => lease.create() })
        @Assert(fourChainRejectedWith(again, "not idle"))
        let handle2 = lease.shutdown()
        handle2.join()
        @Assert(destroys.value == 2)
        @Assert(lease.state == TunState.Closed)
    }

    // 15. shutdown joins an already pending destruction
    @TestCase
    func shutdownJoinsAlreadyPendingDestruction() {
        let log = LaunchEventLog()
        let backend = TunTestBackend(log)
        let destroys = FourChainIntBox()
        let release = AtomicBool(false)
        backend.destroyOverride = Some({ =>
            log.push("backend-destroy")
            destroys.value += 1
            launchWaitGate(release)
        })
        let lease = TunConnection({ => () }, backend)
        let fd = lease.create()
        @Assert(fd == 7)
        let destroyBox = FourChainErrBox()
        let destroyFut = spawn {
            try {
                lease.destroy()
                destroyBox.done = true
            } catch (e: Exception) {
                destroyBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(log, "backend-destroy"))
        let handle = lease.shutdown()
        @Assert(destroys.value == 1)
        release.store(true)
        destroyFut.get()
        @Assert(destroyBox.done)
        handle.join()
        @Assert(destroys.value == 1)
        @Assert(lease.state == TunState.Closed)
    }

    // 16. reentrant shutdown from authorization prevents backend creation
    @TestCase
    func reentrantShutdownFromAuthorizationPreventsBackendCreation() {
        let log = LaunchEventLog()
        let backend = TunTestBackend(log)
        let ref = TunRefBox()
        let handleBox = FourChainHandleBox()
        let lease = TunConnection({ =>
            handleBox.handle = Some((ref.conn.getOrThrow()).shutdown())
        }, backend)
        ref.conn = Some(lease)
        let box = fourChainExpectRejected({ => lease.create() })
        @Assert(fourChainRejectedWith(box, "closing"))
        match (handleBox.handle) {
            case Some(h) => h.join()
            case None => ()
        }
        @Assert(backend.creates.value == 0)
        @Assert(lease.state == TunState.Closed)
    }
}
