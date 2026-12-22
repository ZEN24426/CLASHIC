package clashic.vpn

import std.collection.ArrayList
import std.sync.{AtomicBool, MultiConditionMonitor}
import std.unittest.*
import std.unittest.testmacro.*
import clashic.subscription.RegionId

/** 线程安全事件日志：跨线程记录端口/会话调用序。 */
class LaunchEventLog {
    private let mon: MultiConditionMonitor = MultiConditionMonitor()
    private let list: ArrayList<String> = ArrayList<String>()

    public func push(event: String): Unit {
        this.mon.lock()
        try {
            this.list.add(event)
        } finally {
            this.mon.unlock()
        }
    }

    public func contains(event: String): Bool {
        this.mon.lock()
        try {
            for (e in this.list) {
                if (e == event) {
                    return true
                }
            }
            return false
        } finally {
            this.mon.unlock()
        }
    }

    public func snapshot(): Array<String> {
        this.mon.lock()
        try {
            return this.list.toArray()
        } finally {
            this.mon.unlock()
        }
    }
}

/** 等待事件出现（带超时上限，避免测试挂死）。 */
func launchWaitEvent(log: LaunchEventLog, event: String): Bool {
    var spins: Int64 = 0
    while (!log.contains(event) && spins < 20000) {
        sleep(Duration.millisecond)
        spins += 1
    }
    return log.contains(event)
}

/** 阻塞直到 release 置位（模拟异步 gate）。 */
func launchWaitGate(release: AtomicBool): Unit {
    var spins: Int64 = 0
    while (!release.load() && spins < 20000) {
        sleep(Duration.millisecond)
        spins += 1
    }
}

func launchSameEvents(actual: Array<String>, expected: Array<String>): Bool {
    if (actual.size != expected.size) {
        return false
    }
    var i: Int64 = 0
    while (i < actual.size) {
        if (actual[i] != expected[i]) {
            return false
        }
        i += 1
    }
    return true
}

func noRegions(): Array<RegionId> {
    return Array<RegionId>(0, repeat: "")
}

/** 布尔箱：跨闭包捕获可变布尔。 */
class LaunchChoiceBox {
    public var value: Bool = false
}

class LaunchHarnessSession <: ExtensionSession {
    public let log: LaunchEventLog
    public var startOverride: Option<() -> ExtensionStartResult> = None

    public init(log: LaunchEventLog) {
        this.log = log
    }

    public func start(groupIndex: Int64, timeoutMs: Int64, disabled: Array<RegionId>, listenerConsent: Bool): ExtensionStartResult {
        this.log.push("start")
        match (this.startOverride) {
            case Some(f) =>
                return f()
            case None =>
                return ExtensionStartResult.Active
        }
    }

    public func cancel(): ExtensionCancelResult {
        this.log.push("cancel")
        return ExtensionCancelResult.Cancelled
    }
}

class LaunchHarnessPorts <: ProtectedSessionPorts {
    public let log: LaunchEventLog
    public let session: ExtensionSession
    public var prepareOverride: Option<() -> Unit> = None
    public var assertOverride: Option<() -> Unit> = None
    public var loadFactoryOverride: Option<() -> (Bool) -> ExtensionSession> = None

    public init(log: LaunchEventLog, session: ExtensionSession) {
        this.log = log
        this.session = session
    }

    public func prepare(): Unit {
        this.log.push("protect")
        match (this.prepareOverride) {
            case Some(f) => f()
            case None => ()
        }
    }

    public func assertLoadAllowed(): Unit {
        this.log.push("authorize")
        match (this.assertOverride) {
            case Some(f) => f()
            case None => ()
        }
    }

    public func loadFactory(): (Bool) -> ExtensionSession {
        this.log.push("load")
        match (this.loadFactoryOverride) {
            case Some(f) =>
                return f()
            case None =>
                return { consent =>
                    this.log.push("construct")
                    this.session
                }
        }
    }

    public func invalidate(): Unit {
        this.log.push("invalidate")
    }
}

@Test
class ProtectedSessionLaunchTests {
    @TestCase
    func protectionAndAuthorizationStrictlyPrecedeModuleLoadAndSessionStart() {
        let log = LaunchEventLog()
        let session = LaunchHarnessSession(log)
        let ports = LaunchHarnessPorts(log, session)
        let launch = ProtectedSessionLaunch(ports)
        let result = launch.start(0, 100, noRegions(), false)
        @Assert(result == ExtensionStartResult.Active)
        @Assert(launchSameEvents(log.snapshot(), ["protect", "authorize", "load", "construct", "start"]))
        let cancelResult = launch.cancel()
        @Assert(cancelResult == ExtensionCancelResult.Uncertain)
        let events = log.snapshot()
        @Assert(events.size >= 2)
        @Assert(events[events.size - 2] == "invalidate")
        @Assert(events[events.size - 1] == "cancel")
    }

    @TestCase
    func immutableListenerChoiceReachesSessionConstructor() {
        let log = LaunchEventLog()
        let session = LaunchHarnessSession(log)
        let ports = LaunchHarnessPorts(log, session)
        let choice = LaunchChoiceBox()
        ports.loadFactoryOverride = Some({ =>
            { consent =>
                choice.value = consent
                session
            }
        })
        let launch = ProtectedSessionLaunch(ports)
        let result = launch.start(0, 100, noRegions(), true)
        @Assert(result == ExtensionStartResult.Active)
        @Assert(choice.value)
    }

    @TestCase
    func failedProtectionOrClosedLoadingGateNeverLoadsTheCore() {
        let log = LaunchEventLog()
        let session = LaunchHarnessSession(log)
        let ports = LaunchHarnessPorts(log, session)
        ports.prepareOverride = Some({ =>
            throw Exception("unavailable")
        })
        let launch = ProtectedSessionLaunch(ports)
        let result = launch.start(0, 100, noRegions(), false)
        @Assert(result == ExtensionStartResult.Uncertain)
        @Assert(!log.contains("load"))
        @Assert(log.contains("invalidate"))

        let log2 = LaunchEventLog()
        let session2 = LaunchHarnessSession(log2)
        let ports2 = LaunchHarnessPorts(log2, session2)
        ports2.assertOverride = Some({ =>
            throw Exception("closed")
        })
        let launch2 = ProtectedSessionLaunch(ports2)
        let result2 = launch2.start(0, 100, noRegions(), false)
        @Assert(result2 == ExtensionStartResult.Uncertain)
        @Assert(!log2.contains("load"))
        @Assert(log2.contains("invalidate"))
    }

    @TestCase
    func cancellationDuringProtectionPreventsLoadingAndLateResultStaysUncertain() {
        let log = LaunchEventLog()
        let session = LaunchHarnessSession(log)
        let ports = LaunchHarnessPorts(log, session)
        let release = AtomicBool(false)
        ports.prepareOverride = Some({ =>
            launchWaitGate(release)
        })
        let launch = ProtectedSessionLaunch(ports)
        let fut = spawn {
            launch.start(0, 100, noRegions(), false)
        }
        @Assert(launchWaitEvent(log, "protect"))
        let cancelResult = launch.cancel()
        @Assert(cancelResult == ExtensionCancelResult.Uncertain)
        release.store(true)
        let startResult = fut.get()
        @Assert(startResult == ExtensionStartResult.Uncertain)
        @Assert(!log.contains("load"))
    }

    @TestCase
    func cancellationDuringModuleLoadPreventsConstructionAndStart() {
        let log = LaunchEventLog()
        let session = LaunchHarnessSession(log)
        let ports = LaunchHarnessPorts(log, session)
        let release = AtomicBool(false)
        ports.loadFactoryOverride = Some({ =>
            launchWaitGate(release)
            return { consent =>
                log.push("construct")
                session
            }
        })
        let launch = ProtectedSessionLaunch(ports)
        let fut = spawn {
            launch.start(0, 100, noRegions(), false)
        }
        @Assert(launchWaitEvent(log, "load"))
        let cancelResult = launch.cancel()
        @Assert(cancelResult == ExtensionCancelResult.Uncertain)
        release.store(true)
        let startResult = fut.get()
        @Assert(startResult == ExtensionStartResult.Uncertain)
        @Assert(!log.contains("construct"))
        @Assert(!log.contains("start"))
    }

    @TestCase
    func loadFailureAndConstructionFailureRemainUncertainAndCannotRetry() {
        // loadFactory 自身失败
        let log = LaunchEventLog()
        let session = LaunchHarnessSession(log)
        let ports = LaunchHarnessPorts(log, session)
        ports.loadFactoryOverride = Some({ =>
            throw Exception("failed")
        })
        let launch = ProtectedSessionLaunch(ports)
        let result = launch.start(0, 100, noRegions(), false)
        @Assert(result == ExtensionStartResult.Uncertain)
        let retry = launch.start(0, 100, noRegions(), false)
        @Assert(retry == ExtensionStartResult.Cancelled)
        let cancelResult = launch.cancel()
        @Assert(cancelResult == ExtensionCancelResult.Uncertain)

        // 工厂闭包（构造期）失败
        let log2 = LaunchEventLog()
        let session2 = LaunchHarnessSession(log2)
        let ports2 = LaunchHarnessPorts(log2, session2)
        ports2.loadFactoryOverride = Some({ =>
            { consent =>
                throw Exception("failed")
            }
        })
        let launch2 = ProtectedSessionLaunch(ports2)
        let result2 = launch2.start(0, 100, noRegions(), false)
        @Assert(result2 == ExtensionStartResult.Uncertain)
        let retry2 = launch2.start(0, 100, noRegions(), false)
        @Assert(retry2 == ExtensionStartResult.Cancelled)
        let cancelResult2 = launch2.cancel()
        @Assert(cancelResult2 == ExtensionCancelResult.Uncertain)
    }

    @TestCase
    func cancelBeforeStartDispatchesNoProtectionOrCoreLoad() {
        let log = LaunchEventLog()
        let session = LaunchHarnessSession(log)
        let ports = LaunchHarnessPorts(log, session)
        let launch = ProtectedSessionLaunch(ports)
        let cancelResult = launch.cancel()
        @Assert(cancelResult == ExtensionCancelResult.Cancelled)
        let result = launch.start(0, 100, noRegions(), false)
        @Assert(result == ExtensionStartResult.Cancelled)
        @Assert(launchSameEvents(log.snapshot(), ["invalidate"]))
    }

    @TestCase
    func lateActiveResultAfterCancelRemainsUncertain() {
        let log = LaunchEventLog()
        let session = LaunchHarnessSession(log)
        let release = AtomicBool(false)
        session.startOverride = Some({ =>
            launchWaitGate(release)
            return ExtensionStartResult.Active
        })
        let ports = LaunchHarnessPorts(log, session)
        let launch = ProtectedSessionLaunch(ports)
        let fut = spawn {
            launch.start(0, 100, noRegions(), false)
        }
        @Assert(launchWaitEvent(log, "start"))
        let cancelResult = launch.cancel()
        @Assert(cancelResult == ExtensionCancelResult.Uncertain)
        release.store(true)
        let startResult = fut.get()
        @Assert(startResult == ExtensionStartResult.Uncertain)
    }

    @TestCase
    func nonActiveResultAfterModuleLoadDoesNotClaimCleanCancellation() {
        let log = LaunchEventLog()
        let session = LaunchHarnessSession(log)
        session.startOverride = Some({ =>
            return ExtensionStartResult.Cancelled
        })
        let ports = LaunchHarnessPorts(log, session)
        let launch = ProtectedSessionLaunch(ports)
        let result = launch.start(0, 100, noRegions(), false)
        @Assert(result == ExtensionStartResult.Uncertain)
        @Assert(log.contains("invalidate"))
    }
}
