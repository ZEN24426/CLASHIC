package clashic.vpn

import std.sync.AtomicBool
import std.unittest.*
import std.unittest.testmacro.*
import clashic.subscription.{ListenerConsentBackend, ListenerConsentStore}

/**
 * startWithListenerChoice / ListenerConsentStore 快照派发测试
 * （原 tools/vpn-bridge/listener-consent-start.test.mjs 5 测移植）。
 *
 * 同步模型偏差（相对 TS promise 队列时序）：
 * - 排队顺序由 queueMon 串行保证；先 spawn 先入队由 write/read 事件
 *  （launchWaitEvent）屏障确保。
 * - 测试 3/4 的异步时序以 spawn + 门控 AtomicBool 复现；spawn 体内
 *  异常全部捕获进 FourChainErrBox，绝不外泄线程异常。
 */

// ===== 测试基建 =====

/** 旋钮式测试后端：override 存在时完全接管（含日志），默认路径写 rawValue 并计数。 */
class ConsentTestBackend <: ListenerConsentBackend {
    public var rawValue: Option<String> = None
    public var readOverride: Option<() -> Option<String>> = None
    public var writeOverride: Option<(String) -> Unit> = None
    public let writes: FourChainIntBox = FourChainIntBox()

    public func read(): Option<String> {
        match (this.readOverride) {
            case Some(f) => return f()
            case None => return this.rawValue
        }
    }

    public func write(value: String): Unit {
        match (this.writeOverride) {
            case Some(f) =>
                f(value)
            case None =>
                this.writes.value += 1
                this.rawValue = Some(value)
        }
    }
}

/** 旋钮式目标：记录调用三元组；failStart 置位时抛 'uncertain'。 */
class ConsentTestTarget <: ListenerChoiceTarget<String> {
    public let calls: FourChainIntBox = FourChainIntBox()
    public let group: FourChainIntBox = FourChainIntBox()
    public let timeout: FourChainIntBox = FourChainIntBox()
    public let choice: FourChainBoolBox = FourChainBoolBox()
    public var failStart: Bool = false

    public func start(groupIndex: Int64, timeoutMs: Int64, listenerConsent: Bool): String {
        this.calls.value += 1
        this.group.value = groupIndex
        this.timeout.value = timeoutMs
        this.choice.value = listenerConsent
        if (this.failStart) {
            throw Exception("uncertain")
        }
        return "starting"
    }
}

@Test
class ListenerConsentStartTests {
    // 1. captures stored approval into the same start call
    @TestCase
    func capturesStoredApprovalIntoTheSameStartCall() {
        let backend = ConsentTestBackend()
        let store = ListenerConsentStore(backend)
        store.setApproved(true)
        let target = ConsentTestTarget()
        let result = startWithListenerChoice(store, target, 7, 1200)
        @Assert(result == "starting")
        @Assert(target.calls.value == 1)
        @Assert(target.group.value == 7)
        @Assert(target.timeout.value == 1200)
        @Assert(target.choice.value)
    }

    // 2. missing choice is false and a failed read does not dispatch
    @TestCase
    func missingChoiceIsFalseAndAFailedReadDoesNotDispatch() {
        let target = ConsentTestTarget()
        let freshBackend = ConsentTestBackend()
        let fresh = ListenerConsentStore(freshBackend)
        let freshBox = fourChainExpectRejected({ => startWithListenerChoice(fresh, target, 2, 1200) })
        @Assert(fourChainSucceeded(freshBox))
        @Assert(target.calls.value == 1)
        @Assert(target.group.value == 2)
        @Assert(target.timeout.value == 1200)
        @Assert(target.choice.value == false)
        let brokenBackend = ConsentTestBackend()
        brokenBackend.readOverride = Some({ => throw Exception("unavailable") })
        let broken = ListenerConsentStore(brokenBackend)
        let brokenBox = fourChainExpectRejected({ => startWithListenerChoice(broken, target, 2, 1200) })
        @Assert(fourChainRejectedWith(brokenBox, "listener preference unavailable"))
        @Assert(target.calls.value == 1)
    }

    // 3. withdrawal queued before start is persisted before snapshot and dispatch
    @TestCase
    func withdrawalQueuedBeforeStartIsPersistedBeforeSnapshotAndDispatch() {
        let log = LaunchEventLog()
        let backend = ConsentTestBackend()
        backend.rawValue = Some("{\"version\":1,\"approved\":true}")
        let release = AtomicBool(false)
        backend.writeOverride = Some({ value =>
            log.push("write")
            launchWaitGate(release)
            backend.rawValue = Some(value)
        })
        let store = ListenerConsentStore(backend)
        store.load()
        let withdrawalFut = spawn {
            fourChainExpectRejected({ => store.setApproved(false) })
        }
        @Assert(launchWaitEvent(log, "write"))
        let target = ConsentTestTarget()
        let startFut = spawn {
            fourChainExpectRejected({ => startWithListenerChoice(store, target, 1, 1000) })
        }
        release.store(true)
        let withdrawalBox = withdrawalFut.get()
        @Assert(fourChainSucceeded(withdrawalBox))
        let startBox = startFut.get()
        @Assert(fourChainSucceeded(startBox))
        @Assert(target.choice.value == false)
    }

    // 4. start locks choice before asynchronous snapshot and rejects withdrawal
    //    until reconciliation exists
    @TestCase
    func startLocksChoiceBeforeAsynchronousSnapshotAndRejectsWithdrawalUntilReconciliationExists() {
        let log = LaunchEventLog()
        let backend = ConsentTestBackend()
        backend.rawValue = Some("{\"version\":1,\"approved\":true}")
        let release = AtomicBool(false)
        backend.readOverride = Some({ =>
            log.push("read")
            launchWaitGate(release)
            return Some(backend.rawValue.getOrThrow())
        })
        let store = ListenerConsentStore(backend)
        let target = ConsentTestTarget()
        let startFut = spawn {
            fourChainExpectRejected({ => startWithListenerChoice(store, target, 1, 1000) })
        }
        @Assert(launchWaitEvent(log, "read"))
        @Assert(store.lockedForStart)
        let lockBox = fourChainExpectRejected({ => store.setApproved(false) })
        @Assert(fourChainRejectedWith(lockBox, "listener choice locked"))
        @Assert(backend.writes.value == 0)
        release.store(true)
        let startBox = startFut.get()
        @Assert(fourChainSucceeded(startBox))
        @Assert(target.choice.value)
        let lockBox2 = fourChainExpectRejected({ => store.setApproved(false) })
        @Assert(fourChainRejectedWith(lockBox2, "listener choice locked"))
    }

    // 5. an uncertain failed dispatch stays locked and no second start is sent
    @TestCase
    func anUncertainFailedDispatchStaysLockedAndNoSecondStartIsSent() {
        let backend = ConsentTestBackend()
        let store = ListenerConsentStore(backend)
        let target = ConsentTestTarget()
        target.failStart = true
        let first = fourChainExpectRejected({ => startWithListenerChoice(store, target, 1, 1000) })
        @Assert(fourChainRejectedWith(first, "uncertain"))
        let lockBox = fourChainExpectRejected({ => store.setApproved(false) })
        @Assert(fourChainRejectedWith(lockBox, "listener choice locked"))
        let second = fourChainExpectRejected({ => startWithListenerChoice(store, target, 1, 1000) })
        @Assert(fourChainRejectedWith(second, "listener choice locked"))
        @Assert(target.calls.value == 1)
    }
}
