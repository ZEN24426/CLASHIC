package clashic.vpn

import std.sync.AtomicBool
import std.unittest.*
import std.unittest.testmacro.*

/**
 * CorePacketEngine 测试（原 CorePacketEngine.test.mjs 6 测移植）。
 *
 * 同步模型偏差（相对 TS 微任务时序）：
 * - 挂起的 lifecycleEpoch/launch/startTun 用 AtomicBool 门控替代
 *   pending Promise；stop 与 start 的并发交错用 spawn + 事件等待固化。
 * - TS 测试 3 的 pending.resolve('2') 在本模型中为 epoch 门控放行后
 *   返回无效纪元 "2"——无论取消是否先到，结果都确定性地失败。
 */

/** 核心绑定测试桩：默认路径打日志并返回成功值；旋钮供并发用例使用。 */
class CpeTestBindings <: CorePacketBindings {
    public let log: LaunchEventLog
    public var assertError: Option<Exception> = None
    public var epochGate: Option<AtomicBool> = None
    public var epochResult: String = "9007199254740993"
    public var launchGate: Option<AtomicBool> = None
    public var launchError: Option<Exception> = None
    public var launchResult: Int64 = 1
    public var startTunGate: Option<AtomicBool> = None
    public var startTunResult: Int64 = 1

    public init(log: LaunchEventLog) {
        this.log = log
    }

    public func assertReady(): Unit {
        this.log.push("guard")
        match (this.assertError) {
            case Some(e) => throw e
            case None => ()
        }
    }

    public func lifecycleEpoch(): String {
        this.log.push("epoch")
        match (this.epochGate) {
            case Some(g) => launchWaitGate(g)
            case None => ()
        }
        return this.epochResult
    }

    public func launch(epoch: String): Int64 {
        this.log.push("launch:${epoch}")
        match (this.launchGate) {
            case Some(g) => launchWaitGate(g)
            case None => ()
        }
        match (this.launchError) {
            case Some(e) => throw e
            case None => ()
        }
        return this.launchResult
    }

    public func startTun(borrowedFd: Int64, epoch: String): Int64 {
        this.log.push("attach:${borrowedFd}:${epoch}")
        match (this.startTunGate) {
            case Some(g) => launchWaitGate(g)
            case None => ()
        }
        return this.startTunResult
    }

    public func cancelLifecycle(): String {
        this.log.push("cancel")
        return "9007199254740994"
    }

    public func stopChecked(epoch: String, timeoutMs: Int64): Int64 {
        this.log.push("stop:${epoch}")
        return 0
    }
}

/** 核心引擎测试系统：仅打 create/destroy 日志。 */
class CpeTestSystem <: VpnSystem {
    public let log: LaunchEventLog

    public init(log: LaunchEventLog) {
        this.log = log
    }

    public func isSingleUse(): Bool {
        return false
    }

    public func create(): Int64 {
        this.log.push("create")
        return 12
    }

    public func destroy(): Unit {
        this.log.push("destroy")
    }

    public func invalidate(): Unit {
        ()
    }

    public func ownsCreatedTunCleanup(error: Exception): Bool {
        return false
    }

    public func ownsTunCreateNotDispatched(error: Exception): Bool {
        return false
    }
}

@Test
class CorePacketEngineTests {
    // 1. readiness gate rejects before native calls or creating a system VPN
    @TestCase
    func readinessGateRejectsBeforeNativeCallsOrCreatingSystemVpn() {
        let log = LaunchEventLog()
        let b = CpeTestBindings(log)
        b.assertError = Some(Exception("private"))
        let engine = CorePacketEngine(b, 100)
        let session = VpnSession(CpeTestSystem(log), engine: Some(engine))
        let box = fourChainExpectRejected({ => session.start() })
        @Assert(fourChainRejectedWith(box, "core preparation failed"))
        @Assert(launchSameEvents(log.snapshot(), ["guard"]))
    }

    // 2. preserves exact epoch for launch and borrowed attach and destroys after verified stop
    @TestCase
    func preservesExactEpochForLaunchAndBorrowedAttachAndDestroysAfterVerifiedStop() {
        let log = LaunchEventLog()
        let b = CpeTestBindings(log)
        let engine = CorePacketEngine(b, 100)
        let session = VpnSession(CpeTestSystem(log), engine: Some(engine))
        session.start()
        @Assert(session.state == SessionState.Active)
        @Assert(launchSameEvents(log.snapshot(), [
            "guard",
            "epoch",
            "launch:9007199254740993",
            "create",
            "attach:12:9007199254740993"
        ]))
        session.stop()
        @Assert(launchSameEvents(fourChainTail(log.snapshot(), 3), [
            "cancel",
            "stop:9007199254740994",
            "destroy"
        ]))
        @Assert(session.state == SessionState.Idle)
    }

    // 3. cancel while epoch snapshot pending never dispatches launch or creates VPN
    @TestCase
    func cancelWhileEpochSnapshotPendingNeverDispatchesLaunchOrCreatesVpn() {
        let log = LaunchEventLog()
        let release = AtomicBool(false)
        let b = CpeTestBindings(log)
        b.epochGate = Some(release)
        b.epochResult = "2" // 无效纪元 → 与取消竞态无关地确定性失败
        let engine = CorePacketEngine(b, 100)
        let session = VpnSession(CpeTestSystem(log), engine: Some(engine))
        let startBox = FourChainErrBox()
        let startFut = spawn {
            try {
                session.start()
                startBox.done = true
            } catch (e: Exception) {
                startBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(log, "epoch"))
        let stopBox = FourChainErrBox()
        let stopFut = spawn {
            try {
                session.stop()
                stopBox.done = true
            } catch (e: Exception) {
                stopBox.err = Some(e)
            }
        }
        release.store(true)
        startFut.get()
        @Assert(fourChainRejectedWith(startBox, "core preparation failed"))
        stopFut.get()
        @Assert(fourChainSucceeded(stopBox))
        @Assert(launchSameEvents(log.snapshot(), ["guard", "epoch"]))
    }

    // 4. cancel concurrent with a dispatched launch checks core stop without creating a TUN
    @TestCase
    func cancelConcurrentWithDispatchedLaunchChecksCoreStopWithoutCreatingTun() {
        let log = LaunchEventLog()
        let release = AtomicBool(false)
        let b = CpeTestBindings(log)
        b.launchGate = Some(release)
        let engine = CorePacketEngine(b, 100)
        let session = VpnSession(CpeTestSystem(log), engine: Some(engine))
        let startBox = FourChainErrBox()
        let startFut = spawn {
            try {
                session.start()
                startBox.done = true
            } catch (e: Exception) {
                startBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(log, "launch:9007199254740993"))
        let stopBox = FourChainErrBox()
        let stopFut = spawn {
            try {
                session.stop()
                stopBox.done = true
            } catch (e: Exception) {
                stopBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(log, "cancel"))
        @Assert(fourChainCount(log.snapshot(), "create") == 0)
        release.store(true)
        startFut.get()
        @Assert(fourChainRejectedWith(startBox, "core preparation failed"))
        stopFut.get()
        @Assert(fourChainSucceeded(stopBox))
        @Assert(launchSameEvents(fourChainTail(log.snapshot(), 2), ["cancel", "stop:9007199254740994"]))
        let events = log.snapshot()
        @Assert(fourChainCount(events, "create") == 0)
        @Assert(fourChainCount(events, "destroy") == 0)
    }

    // 5. cancel during TUN attach cannot destroy before a verified stop
    @TestCase
    func cancelDuringTunAttachCannotDestroyBeforeVerifiedStop() {
        let log = LaunchEventLog()
        let release = AtomicBool(false)
        let b = CpeTestBindings(log)
        b.startTunGate = Some(release)
        let engine = CorePacketEngine(b, 100)
        let session = VpnSession(CpeTestSystem(log), engine: Some(engine))
        let startBox = FourChainErrBox()
        let startFut = spawn {
            try {
                session.start()
                startBox.done = true
            } catch (e: Exception) {
                startBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(log, "attach:12:9007199254740993"))
        let stopBox = FourChainErrBox()
        let stopFut = spawn {
            try {
                session.stop()
                stopBox.done = true
            } catch (e: Exception) {
                stopBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(log, "cancel"))
        @Assert(fourChainCount(log.snapshot(), "destroy") == 0)
        release.store(true)
        startFut.get()
        @Assert(fourChainRejectedWith(startBox, "core TUN attachment failed"))
        stopFut.get()
        @Assert(fourChainSucceeded(stopBox))
        @Assert(launchSameEvents(fourChainTail(log.snapshot(), 3), [
            "cancel",
            "stop:9007199254740994",
            "destroy"
        ]))
    }

    // 6. invalid or failing epoch and launch hide underlying details
    @TestCase
    func invalidOrFailingEpochAndLaunchHideUnderlyingDetails() {
        // 情形 1：无效纪元 '01'（内核不认前导零）。
        let log1 = LaunchEventLog()
        let b1 = CpeTestBindings(log1)
        b1.epochResult = "01"
        let engine1 = CorePacketEngine(b1, 100)
        let box1 = fourChainExpectRejected({ => engine1.prepare() })
        @Assert(fourChainRejectedWith(box1, "core preparation failed"))
        // 情形 2：launch 抛出敏感错误。
        let log2 = LaunchEventLog()
        let b2 = CpeTestBindings(log2)
        b2.launchError = Some(Exception("private sensitive input"))
        let engine2 = CorePacketEngine(b2, 100)
        let box2 = fourChainExpectRejected({ => engine2.prepare() })
        @Assert(fourChainRejectedWith(box2, "core preparation failed"))
        // 情形 3：launch 返回 0（未发射）。
        let log3 = LaunchEventLog()
        let b3 = CpeTestBindings(log3)
        b3.launchResult = 0
        let engine3 = CorePacketEngine(b3, 100)
        let box3 = fourChainExpectRejected({ => engine3.prepare() })
        @Assert(fourChainRejectedWith(box3, "core preparation failed"))
    }
}
