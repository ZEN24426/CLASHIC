package clashic.vpn

import std.sync.AtomicBool
import std.unittest.*
import std.unittest.testmacro.*

/**
 * VpnSession 测试（原 VpnSession.test.mjs 25 测移植）。
 *
 * 同步模型偏差（相对 TS 微任务时序，偏差点均在用例内注明）：
 * - start()/stop() spawn 工作线程并阻塞调用线程；挂起类用例一律
 *   spawn + 事件等待（launchWaitEvent）+ AtomicBool 门控组合。
 * - TS 中经微任务排队“尚未运行”的回调（VS19 的 prepare）在同步模型
 *   会进入，保护核心改为等价断言（如 ！create）。
 */

/** 会话测试系统：override 存在时完全接管（含日志），默认路径打日志。 */
class SessionTestSystem <: VpnSystem {
    public let log: LaunchEventLog
    public var singleUse: Bool = false
    public var createOverride: Option<() -> Int64> = None
    public var destroyOverride: Option<() -> Unit> = None
    public var invalidateOverride: Option<() -> Unit> = None
    public var ownsCleanupOverride: Option<(Exception) -> Bool> = None
    public var ownsNotDispatchedOverride: Option<(Exception) -> Bool> = None
    public let destroys: FourChainIntBox = FourChainIntBox()

    public init(log: LaunchEventLog) {
        this.log = log
    }

    public func isSingleUse(): Bool {
        return this.singleUse
    }

    public func create(): Int64 {
        match (this.createOverride) {
            case Some(f) =>
                return f()
            case None =>
                this.log.push("create")
                return 9
        }
    }

    public func destroy(): Unit {
        match (this.destroyOverride) {
            case Some(f) =>
                f()
            case None =>
                this.log.push("destroy")
                this.destroys.value += 1
        }
    }

    public func invalidate(): Unit {
        match (this.invalidateOverride) {
            case Some(f) => f()
            case None => ()
        }
    }

    public func ownsCreatedTunCleanup(error: Exception): Bool {
        match (this.ownsCleanupOverride) {
            case Some(f) => return f(error)
            case None => return false
        }
    }

    public func ownsTunCreateNotDispatched(error: Exception): Bool {
        match (this.ownsNotDispatchedOverride) {
            case Some(f) => return f(error)
            case None => return false
        }
    }
}

/** 会话测试引擎。 */
class SessionTestEngine <: PacketEngine {
    public let log: LaunchEventLog
    public var prepareOverride: Option<() -> Unit> = None
    public var attachOverride: Option<(Int64) -> Unit> = None
    public var cancelOverride: Option<() -> Unit> = None
    public var stopOverride: Option<() -> Unit> = None

    public init(log: LaunchEventLog) {
        this.log = log
    }

    public func prepare(): Unit {
        match (this.prepareOverride) {
            case Some(f) => f()
            case None => this.log.push("prepare")
        }
    }

    public func attach(fd: Int64): Unit {
        match (this.attachOverride) {
            case Some(f) => f(fd)
            case None => this.log.push("attach:${fd}")
        }
    }

    public func requestCancel(): Unit {
        match (this.cancelOverride) {
            case Some(f) => f()
            case None => this.log.push("cancel")
        }
    }

    public func stop(): Unit {
        match (this.stopOverride) {
            case Some(f) => f()
            case None => this.log.push("engine-stop")
        }
    }
}

class SessionFixture {
    public let log: LaunchEventLog
    public let system: SessionTestSystem
    public let engine: SessionTestEngine
    public let session: VpnSession

    public init() {
        let log = LaunchEventLog()
        let system = SessionTestSystem(log)
        let engine = SessionTestEngine(log)
        let session = VpnSession(system, engine: Some(engine))
        this.log = log
        this.system = system
        this.engine = engine
        this.session = session
    }
}

/** 由另一个 TunConnection 铸造的“成功创建需清理”证明（归属不同实例）。 */
func fourChainForgedInvalidFdError(): Exception {
    let backend = TunTestBackend(LaunchEventLog())
    backend.createOverride = Some({ => -1 })
    let other = TunConnection({ => () }, backend)
    let box = fourChainExpectRejected({ => other.create() })
    return box.err.getOrThrow()
}

@Test
class VpnSessionTests {
    // 1. missing engine refuses to create a VPN
    @TestCase
    func missingEngineRefusesToCreateVpn() {
        let x = SessionFixture()
        let session = VpnSession(x.system, engine: None)
        let box = fourChainExpectRejected({ => session.start() })
        @Assert(fourChainRejectedWith(box, "no verified"))
        @Assert(x.log.snapshot().size == 0)
        @Assert(session.state == SessionState.Idle)
    }

    // 2. prepares before creating and tears down both sides
    @TestCase
    func preparesBeforeCreatingAndTearsDownBothSides() {
        let x = SessionFixture()
        x.session.start()
        @Assert(x.session.state == SessionState.Active)
        @Assert(launchSameEvents(x.log.snapshot(), ["prepare", "create", "attach:9"]))
        x.session.stop()
        @Assert(x.session.state == SessionState.Idle)
        let events = x.log.snapshot()
        @Assert(fourChainCount(events, "engine-stop") == 1)
        @Assert(fourChainCount(events, "destroy") == 1)
    }

    // 3. a session using the one-shot TUN cannot restart after successful cleanup
    @TestCase
    func oneShotTunCannotRestartAfterSuccessfulCleanup() {
        let log = LaunchEventLog()
        let backend = TunTestBackend(log)
        let tun = TunConnection({ => () }, backend)
        let engine = SessionTestEngine(log)
        let session = VpnSession(tun, engine: Some(engine))
        session.start()
        session.stop()
        @Assert(tun.state == TunState.Closed)
        @Assert(session.state == SessionState.Closed)
        let before = log.snapshot()
        let box = fourChainExpectRejected({ => session.start() })
        @Assert(fourChainRejectedWith(box, "not idle"))
        @Assert(launchSameEvents(log.snapshot(), before))
    }

    // 4. failed prepare avoids VPN; failed create does not destroy unknown ownership
    @TestCase
    func failedPrepareAvoidsVpnAndFailedCreateKeepsUnknownOwnership() {
        // 失败的 prepare 绝不触碰 VPN。
        let a = SessionFixture()
        a.engine.prepareOverride = Some({ => throw Exception("prepare") })
        let abox = fourChainExpectRejected({ => a.session.start() })
        @Assert(fourChainRejectedWith(abox, "prepare"))
        let aevents = a.log.snapshot()
        @Assert(fourChainCount(aevents, "create") == 0)
        @Assert(fourChainCount(aevents, "destroy") == 0)
        @Assert(a.session.state == SessionState.Idle)

        // 失败的 create 不销毁未知所有权，进入 cleanup-required。
        let b = SessionFixture()
        b.system.createOverride = Some({ =>
            b.log.push("create")
            throw Exception("uncertain")
        })
        let bbox = fourChainExpectRejected({ => b.session.start() })
        @Assert(fourChainRejectedWith(bbox, "cleanup is required"))
        let bevents = b.log.snapshot()
        @Assert(fourChainCount(bevents, "destroy") == 0)
        @Assert(fourChainCount(bevents, "engine-stop") == 1)
        @Assert(b.session.state == SessionState.CleanupRequired)
        let sbox = fourChainExpectRejected({ => b.session.stop() })
        @Assert(fourChainRejectedWith(sbox, "ownership requires reconciliation"))
        let cbox = fourChainExpectRejected({ => b.session.start() })
        @Assert(fourChainRejectedWith(cbox, "not idle"))
    }

    // 5. invalid fd and attachment failure clean up both sides
    @TestCase
    func invalidFdAndAttachmentFailureCleanUpBothSides() {
        // 无效 fd
        let a = SessionFixture()
        a.system.createOverride = Some({ => -1 })
        let abox = fourChainExpectRejected({ => a.session.start() })
        @Assert(fourChainRejectedWith(abox, "invalid TUN fd"))
        let aevents = a.log.snapshot()
        @Assert(fourChainCount(aevents, "destroy") == 1)
        @Assert(fourChainCount(aevents, "engine-stop") == 1)
        @Assert(a.session.state == SessionState.Idle)

        // attach 失败
        let b = SessionFixture()
        b.engine.attachOverride = Some({ fd => throw Exception("attach") })
        let bbox = fourChainExpectRejected({ => b.session.start() })
        @Assert(fourChainRejectedWith(bbox, "attach"))
        let bevents = b.log.snapshot()
        @Assert(fourChainCount(bevents, "destroy") == 1)
        @Assert(fourChainCount(bevents, "engine-stop") == 1)
        @Assert(b.session.state == SessionState.Idle)
    }

    // 6. an out-of-range descriptor never reaches the engine
    @TestCase
    func outOfRangeDescriptorNeverReachesEngine() {
        let fds: Array<Int64> = [2147483648, 4294967303, 9223372036854775807]
        for (fd in fds) {
            let log = LaunchEventLog()
            let backend = TunTestBackend(log)
            backend.createOverride = Some({ => fd })
            let tun = TunConnection({ => () }, backend)
            let engine = SessionTestEngine(log)
            let session = VpnSession(tun, engine: Some(engine))
            let box = fourChainExpectRejected({ => session.start() })
            @Assert(fourChainRejectedWith(box, "invalid TUN fd"))
            @Assert(session.state == SessionState.Closed)
            @Assert(tun.state == TunState.Closed)
            @Assert(backend.destroys.value == 1)
            @Assert(fourChainCountPrefix(log.snapshot(), "attach") == 0)
        }
    }

    // 7. a direct adapter cannot pass an out-of-range descriptor to the engine
    @TestCase
    func directAdapterCannotPassOutOfRangeDescriptorToEngine() {
        let x = SessionFixture()
        x.system.createOverride = Some({ => 4294967303 })
        let box = fourChainExpectRejected({ => x.session.start() })
        @Assert(fourChainRejectedWith(box, "invalid TUN fd"))
        let events = x.log.snapshot()
        @Assert(fourChainCount(events, "destroy") == 1)
        @Assert(fourChainCount(events, "engine-stop") == 1)
        @Assert(fourChainCountPrefix(events, "attach") == 0)
    }

    // 8. real TUN wrapper reports resolved invalid fd as owned and session cleans it up
    @TestCase
    func realTunWrapperReportsInvalidFdAsOwnedAndCleansUp() {
        let log = LaunchEventLog()
        let backend = TunTestBackend(log)
        backend.createOverride = Some({ => -1 })
        let tun = TunConnection({ => () }, backend)
        let engine = SessionTestEngine(log)
        let session = VpnSession(tun, engine: Some(engine))
        let box = fourChainExpectRejected({ => session.start() })
        @Assert(fourChainRejectedWith(box, "invalid TUN fd"))
        @Assert(tun.state == TunState.Closed)
        @Assert(session.state == SessionState.Closed)
        @Assert(backend.destroys.value == 1)
        @Assert(fourChainCountPrefix(log.snapshot(), "attach") == 0)
    }

    // 9. backend cannot claim TUN ownership via a forged invalid-fd error
    @TestCase
    func backendCannotClaimTunOwnershipViaForgedInvalidFdError() {
        let forged = fourChainForgedInvalidFdError()
        let log = LaunchEventLog()
        let backend = TunTestBackend(log)
        backend.createOverride = Some({ => throw forged })
        let tun = TunConnection({ => () }, backend)
        let engine = SessionTestEngine(log)
        let session = VpnSession(tun, engine: Some(engine))
        let box = fourChainExpectRejected({ => session.start() })
        @Assert(fourChainRejectedWith(box, "cleanup is required"))
        @Assert(tun.state == TunState.Uncertain)
        @Assert(session.state == SessionState.CleanupRequired)
        @Assert(backend.destroys.value == 0)
    }

    // 10. authorization cannot claim TUN ownership via a forged invalid-fd error
    @TestCase
    func authorizationCannotClaimTunOwnershipViaForgedInvalidFdError() {
        let forged = fourChainForgedInvalidFdError()
        let log = LaunchEventLog()
        let backend = TunTestBackend(log)
        let tun = TunConnection({ => throw forged }, backend)
        let engine = SessionTestEngine(log)
        let session = VpnSession(tun, engine: Some(engine))
        let box = fourChainExpectRejected({ => session.start() })
        @Assert(fourChainRejectedWith(box, "TUN authorization denied"))
        @Assert(tun.state == TunState.Idle)
        @Assert(session.state == SessionState.Idle)
        let events = log.snapshot()
        @Assert(fourChainCount(events, "create") == 0)
        @Assert(fourChainCount(events, "destroy") == 0)
    }

    // 11. direct VpnSystem cannot reuse another adapter ownership proof
    @TestCase
    func directVpnSystemCannotReuseAnotherAdapterOwnershipProof() {
        let forged = fourChainForgedInvalidFdError()
        let x = SessionFixture()
        x.system.createOverride = Some({ => throw forged })
        let box = fourChainExpectRejected({ => x.session.start() })
        @Assert(fourChainRejectedWith(box, "cleanup is required"))
        @Assert(x.session.state == SessionState.CleanupRequired)
        @Assert(fourChainCount(x.log.snapshot(), "destroy") == 0)
    }

    // 12. stop during pending create prevents attach and destroys late result
    @TestCase
    func stopDuringPendingCreatePreventsAttachAndDestroysLateResult() {
        let x = SessionFixture()
        let release = AtomicBool(false)
        x.system.createOverride = Some({ =>
            x.log.push("create")
            launchWaitGate(release)
            return 9
        })
        let startBox = FourChainErrBox()
        let startFut = spawn {
            try {
                x.session.start()
                startBox.done = true
            } catch (e: Exception) {
                startBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(x.log, "create"))
        let stopBox = FourChainErrBox()
        let stopFut = spawn {
            try {
                x.session.stop()
                stopBox.done = true
            } catch (e: Exception) {
                stopBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(x.log, "cancel"))
        release.store(true)
        startFut.get()
        @Assert(fourChainRejectedWith(startBox, "cancelled"))
        stopFut.get()
        @Assert(fourChainSucceeded(stopBox))
        let events = x.log.snapshot()
        @Assert(fourChainCount(events, "attach:9") == 0)
        @Assert(fourChainCount(events, "destroy") == 1)
        @Assert(fourChainCount(events, "engine-stop") == 1)
        @Assert(x.session.state == SessionState.Idle)
    }

    // 13. extension invalidation plus session close stops engine before late-owned cleanup
    @TestCase
    func extensionInvalidationPlusCloseStopsEngineBeforeLateOwnedCleanup() {
        let log = LaunchEventLog()
        let createdRelease = AtomicBool(false)
        let stoppedRelease = AtomicBool(false)
        let backend = TunTestBackend(log)
        backend.createOverride = Some({ =>
            log.push("create")
            launchWaitGate(createdRelease)
            return 9
        })
        let tun = TunConnection({ => () }, backend)
        let engine = SessionTestEngine(log)
        engine.stopOverride = Some({ =>
            log.push("engine-stop")
            launchWaitGate(stoppedRelease)
        })
        let session = VpnSession(tun, engine: Some(engine))
        let startBox = FourChainErrBox()
        let startFut = spawn {
            try {
                session.start()
                startBox.done = true
            } catch (e: Exception) {
                startBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(log, "create"))
        // 对应 VpnExtensionAbility.onDestroy() 的同步部分。
        tun.invalidate()
        let closeBox = FourChainErrBox()
        let closeFut = spawn {
            try {
                session.close()
                closeBox.done = true
            } catch (e: Exception) {
                closeBox.err = Some(e)
            }
        }
        createdRelease.store(true)
        @Assert(launchWaitEvent(log, "engine-stop"))
        let midEvents = log.snapshot()
        @Assert(backend.destroys.value == 0)
        @Assert(fourChainCountPrefix(midEvents, "attach") == 0)
        let midStart = fourChainExpectRejected({ => session.start() })
        @Assert(fourChainRejectedWith(midStart, "not idle"))
        stoppedRelease.store(true)
        startFut.get()
        @Assert(fourChainRejectedWith(startBox, "shutdown"))
        closeFut.get()
        @Assert(fourChainSucceeded(closeBox))
        @Assert(session.state == SessionState.Closed)
        @Assert(tun.state == TunState.Closed)
        let handle = tun.shutdown()
        handle.join()
        @Assert(backend.destroys.value == 1)
        let againStart = fourChainExpectRejected({ => session.start() })
        @Assert(fourChainRejectedWith(againStart, "not idle"))
    }

    // 14. timed-out close keeps restart blocked and becomes closed after late cleanup
    @TestCase
    func timedOutCloseKeepsRestartBlockedAndClosesAfterLateCleanup() {
        let x = SessionFixture()
        let pendingStop = AtomicBool(false)
        x.engine.stopOverride = Some({ =>
            x.log.push("engine-stop")
            launchWaitGate(pendingStop)
        })
        x.session.start()
        let closeBox = fourChainExpectRejected({ => x.session.close(waitMs: 5) })
        @Assert(fourChainRejectedWith(closeBox, "still pending"))
        let startBox = fourChainExpectRejected({ => x.session.start() })
        @Assert(fourChainRejectedWith(startBox, "not idle"))
        @Assert(fourChainCount(x.log.snapshot(), "destroy") == 0)
        pendingStop.store(true)
        @Assert(fourChainWaitUntil({ => x.session.state == SessionState.Closed }))
        @Assert(fourChainCount(x.log.snapshot(), "destroy") == 1)
        let again = fourChainExpectRejected({ => x.session.start() })
        @Assert(fourChainRejectedWith(again, "not idle"))
    }

    // 15. rejects overlapping starts and shares concurrent stop
    @TestCase
    func rejectsOverlappingStartsAndSharesConcurrentStop() {
        let x = SessionFixture()
        let release = AtomicBool(false)
        x.engine.prepareOverride = Some({ =>
            x.log.push("prepare")
            launchWaitGate(release)
        })
        let startBox = FourChainErrBox()
        let startFut = spawn {
            try {
                x.session.start()
                startBox.done = true
            } catch (e: Exception) {
                startBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(x.log, "prepare"))
        let second = fourChainExpectRejected({ => x.session.start() })
        @Assert(fourChainRejectedWith(second, "not idle"))
        let stopOneBox = FourChainErrBox()
        let stopOneFut = spawn {
            try {
                x.session.stop()
                stopOneBox.done = true
            } catch (e: Exception) {
                stopOneBox.err = Some(e)
            }
        }
        let stopTwoBox = FourChainErrBox()
        let stopTwoFut = spawn {
            try {
                x.session.stop()
                stopTwoBox.done = true
            } catch (e: Exception) {
                stopTwoBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(x.log, "cancel"))
        release.store(true)
        startFut.get()
        @Assert(fourChainRejectedWith(startBox, "cancelled"))
        stopOneFut.get()
        @Assert(fourChainSucceeded(stopOneBox))
        stopTwoFut.get()
        @Assert(fourChainSucceeded(stopTwoBox))
        let events = x.log.snapshot()
        @Assert(fourChainCount(events, "engine-stop") == 1)
        @Assert(fourChainCount(events, "create") == 0)
    }

    // 16. a reentrant cancellation hook joins the same stop without recursion
    //（偏差：重入 stop(waitMs:5) 确定性超时 'stop still pending' 由内层
    //  捕获吞掉；TS 中 reentered promise 干净 resolve。核心不变量——
    //  无递归、cancel/engine-stop/destroy 各恰好一次——保持不变。）
    @TestCase
    func reentrantCancellationHookJoinsSameStopWithoutRecursion() {
        let log = LaunchEventLog()
        let system = SessionTestSystem(log)
        let engine = SessionTestEngine(log)
        let session = VpnSession(system, engine: Some(engine))
        let reentered = FourChainErrBox()
        engine.cancelOverride = Some({ =>
            log.push("cancel")
            let inner = fourChainExpectRejected({ => session.stop(waitMs: 5) })
            reentered.err = inner.err
        })
        session.start()
        session.stop()
        @Assert(session.state == SessionState.Idle)
        let events = log.snapshot()
        @Assert(fourChainCount(events, "cancel") == 1)
        @Assert(fourChainCount(events, "engine-stop") == 1)
        @Assert(fourChainCount(events, "destroy") == 1)
        @Assert(fourChainRejectedWith(reentered, "stop still pending"))
    }

    // 17. an invalidation failure cannot bypass ordered engine and VPN cleanup
    //（原 invalidation getter 抛出的等价：invalidateOverride 抛出；
    //  singleUse 必须在 session 构造前设置——init 时读取 isSingleUse()。）
    @TestCase
    func invalidationFailureCannotBypassOrderedEngineAndVpnCleanup() {
        let log = LaunchEventLog()
        let system = SessionTestSystem(log)
        system.singleUse = true
        system.invalidateOverride = Some({ => throw Exception("unavailable") })
        let engine = SessionTestEngine(log)
        let session = VpnSession(system, engine: Some(engine))
        session.start()
        session.stop()
        let events = log.snapshot()
        @Assert(fourChainIndexOf(events, "engine-stop") < fourChainIndexOf(events, "destroy"))
        @Assert(session.state == SessionState.Closed)
        let box = fourChainExpectRejected({ => session.start() })
        @Assert(fourChainRejectedWith(box, "not idle"))
    }

    // 18. a start cannot begin while an idle stop is waiting to run
    @TestCase
    func startCannotBeginWhileIdleStopIsWaitingToRun() {
        let x = SessionFixture()
        let release = AtomicBool(false)
        x.engine.cancelOverride = Some({ =>
            x.log.push("cancel")
            launchWaitGate(release)
        })
        let stopBox = FourChainErrBox()
        let stopFut = spawn {
            try {
                x.session.stop()
                stopBox.done = true
            } catch (e: Exception) {
                stopBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(x.log, "cancel"))
        let startBox = fourChainExpectRejected({ => x.session.start() })
        @Assert(fourChainRejectedWith(startBox, "not idle"))
        release.store(true)
        stopFut.get()
        @Assert(fourChainSucceeded(stopBox))
        @Assert(x.session.state == SessionState.Idle)
        @Assert(fourChainCount(x.log.snapshot(), "create") == 0)
    }

    // 19. immediate stop before adapter work does not create
    //（偏差：同步模型 start 任务已进入 prepare；核心保证改为 ！create。）
    @TestCase
    func immediateStopBeforeAdapterWorkDoesNotCreate() {
        let x = SessionFixture()
        let release = AtomicBool(false)
        x.engine.prepareOverride = Some({ =>
            x.log.push("prepare")
            launchWaitGate(release)
        })
        let startBox = FourChainErrBox()
        let startFut = spawn {
            try {
                x.session.start()
                startBox.done = true
            } catch (e: Exception) {
                startBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(x.log, "prepare"))
        let stopBox = FourChainErrBox()
        let stopFut = spawn {
            try {
                x.session.stop(waitMs: 5)
                stopBox.done = true
            } catch (e: Exception) {
                stopBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(x.log, "cancel"))
        // 等待重入 stop(5) 确定性超时后再放行 prepare。
        @Assert(fourChainWaitUntil({ => stopBox.err.isSome() }))
        @Assert(fourChainRejectedWith(stopBox, "stop still pending"))
        release.store(true)
        startFut.get()
        @Assert(fourChainRejectedWith(startBox, "cancelled"))
        stopFut.get()
        @Assert(fourChainCount(x.log.snapshot(), "create") == 0)
        @Assert(x.session.state == SessionState.Idle)
    }

    // 20. stop requests cancellation of a pending attach before cleanup
    @TestCase
    func stopRequestsCancellationOfPendingAttachBeforeCleanup() {
        let x = SessionFixture()
        let pending = AtomicBool(false)
        x.engine.attachOverride = Some({ fd =>
            x.log.push("attach:${fd}")
            launchWaitGate(pending)
        })
        x.engine.cancelOverride = Some({ =>
            x.log.push("cancel")
            pending.store(true)
        })
        let startBox = FourChainErrBox()
        let startFut = spawn {
            try {
                x.session.start()
                startBox.done = true
            } catch (e: Exception) {
                startBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(x.log, "attach:9"))
        let stopBox = FourChainErrBox()
        let stopFut = spawn {
            try {
                x.session.stop()
                stopBox.done = true
            } catch (e: Exception) {
                stopBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(x.log, "cancel"))
        startFut.get()
        @Assert(fourChainRejectedWith(startBox, "cancelled"))
        stopFut.get()
        @Assert(fourChainSucceeded(stopBox))
        let events = x.log.snapshot()
        @Assert(fourChainIndexOf(events, "cancel") < fourChainIndexOf(events, "destroy"))
        @Assert(x.session.state == SessionState.Idle)
    }

    // 21. failed engine stop keeps the TUN until a successful retry
    @TestCase
    func failedEngineStopKeepsTunUntilSuccessfulRetry() {
        let x = SessionFixture()
        let failing = FourChainBoolBox()
        failing.value = true
        x.engine.stopOverride = Some({ =>
            x.log.push("engine-stop")
            if (failing.value) {
                throw Exception("failed")
            }
        })
        x.session.start()
        let s1 = fourChainExpectRejected({ => x.session.stop() })
        @Assert(fourChainRejectedWith(s1, "cleanup"))
        @Assert(x.session.state == SessionState.CleanupRequired)
        @Assert(fourChainCount(x.log.snapshot(), "destroy") == 0)
        let startBox = fourChainExpectRejected({ => x.session.start() })
        @Assert(fourChainRejectedWith(startBox, "not idle"))
        failing.value = false
        x.session.stop()
        @Assert(x.session.state == SessionState.Idle)
        @Assert(fourChainCount(x.log.snapshot(), "destroy") == 1)
    }

    // 22. cleanup guards are language-sealed and block restart
    //（原 Reflect 篡改测试：仓颉私有成员由语言封装保护）
    @TestCase
    func cleanupGuardsAreLanguageSealedAndBlockRestart() {
        let x = SessionFixture()
        x.engine.stopOverride = Some({ =>
            x.log.push("engine-stop")
            throw Exception("still running")
        })
        x.session.start()
        let s1 = fourChainExpectRejected({ => x.session.stop() })
        @Assert(fourChainRejectedWith(s1, "cleanup"))
        @Assert(x.session.state == SessionState.CleanupRequired)
        let startBox = fourChainExpectRejected({ => x.session.start() })
        @Assert(fourChainRejectedWith(startBox, "not idle"))
        @Assert(x.session.state == SessionState.CleanupRequired)
        @Assert(fourChainCount(x.log.snapshot(), "destroy") == 0)
    }

    // 23. system destroy waits for packet engine stop to settle
    @TestCase
    func systemDestroyWaitsForPacketEngineStopToSettle() {
        let x = SessionFixture()
        let stopped = AtomicBool(false)
        x.engine.stopOverride = Some({ =>
            x.log.push("engine-stop")
            launchWaitGate(stopped)
        })
        x.session.start()
        let stopBox = FourChainErrBox()
        let stopFut = spawn {
            try {
                x.session.stop()
                stopBox.done = true
            } catch (e: Exception) {
                stopBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(x.log, "engine-stop"))
        @Assert(fourChainCount(x.log.snapshot(), "destroy") == 0)
        let startBox = fourChainExpectRejected({ => x.session.start() })
        @Assert(fourChainRejectedWith(startBox, "not idle"))
        stopped.store(true)
        stopFut.get()
        @Assert(fourChainSucceeded(stopBox))
        let events = x.log.snapshot()
        @Assert(fourChainIndexOf(events, "engine-stop") < fourChainIndexOf(events, "destroy"))
        @Assert(x.session.state == SessionState.Idle)
    }

    // 24. timed out stop remains pending, blocks restart, and cleans up after late completion
    @TestCase
    func timedOutStopRemainsPendingAndCleansUpAfterLateCompletion() {
        let x = SessionFixture()
        let stopped = AtomicBool(false)
        x.engine.stopOverride = Some({ =>
            x.log.push("engine-stop")
            launchWaitGate(stopped)
        })
        x.session.start()
        let s5 = fourChainExpectRejected({ => x.session.stop(waitMs: 5) })
        @Assert(fourChainRejectedWith(s5, "still pending"))
        @Assert(x.session.state == SessionState.Stopping)
        @Assert(fourChainCount(x.log.snapshot(), "destroy") == 0)
        let startBox = fourChainExpectRejected({ => x.session.start() })
        @Assert(fourChainRejectedWith(startBox, "not idle"))
        stopped.store(true)
        x.session.stop(waitMs: 1000)
        @Assert(x.session.state == SessionState.Idle)
        @Assert(fourChainCount(x.log.snapshot(), "destroy") == 1)
    }

    // 25. timed out create does not destroy until its late result proves ownership
    @TestCase
    func timedOutCreateDoesNotDestroyUntilLateResultProvesOwnership() {
        let x = SessionFixture()
        let created = AtomicBool(false)
        x.system.createOverride = Some({ =>
            x.log.push("create")
            launchWaitGate(created)
            return 9
        })
        let startBox = FourChainErrBox()
        let startFut = spawn {
            try {
                x.session.start()
                startBox.done = true
            } catch (e: Exception) {
                startBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(x.log, "create"))
        let s5 = fourChainExpectRejected({ => x.session.stop(waitMs: 5) })
        @Assert(fourChainRejectedWith(s5, "still pending"))
        @Assert(fourChainCount(x.log.snapshot(), "destroy") == 0)
        let startMid = fourChainExpectRejected({ => x.session.start() })
        @Assert(fourChainRejectedWith(startMid, "not idle"))
        created.store(true)
        startFut.get()
        @Assert(fourChainRejectedWith(startBox, "cancelled"))
        x.session.stop(waitMs: 1000)
        let events = x.log.snapshot()
        @Assert(fourChainCount(events, "attach:9") == 0)
        @Assert(fourChainCount(events, "destroy") == 1)
        @Assert(x.session.state == SessionState.Idle)
    }
}
