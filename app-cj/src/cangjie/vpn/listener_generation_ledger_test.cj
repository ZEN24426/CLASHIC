package clashic.vpn

import std.sync.AtomicBool
import std.unittest.*
import std.unittest.testmacro.*

/**
 * 监听代账本测试（原 tools/vpn-bridge/listener-generation.test.mjs 1-12 移植；
 * 13/14 依赖 VpnControlClient 类与 VpnExtensionControl，后续批次追加）。
 *
 * 同步模型偏差（相对 TS promise/微任务时序）：
 * - 测试 1 的 16 路 Promise.all 并发 claim 在 JS 单线程下实为同步串行
 *   acquire 竞争；仓颉映射为主线程串行 16 次调用，结果同为恰 1 真。
 * - 测试 6 的写钩子阻塞以 spawn + launchWaitEvent/launchWaitGate 屏障复现，
 *   spawn 体内异常全部捕获进 LedgerBoolOutcome，绝不外泄线程异常。
 * - 测试 11 的 TS 畸形状态对象（多余键 extra）无法用 typed struct 表示，
 *   以 readStatus 抛异常模拟（生产中畸形文本先被 parseVpnStatus 拒绝）。
 */

// ===== 测试基建 =====

/** 内存存储：锁、命令、状态、失败旋钮与写钩子。 */
class LedgerStorage {
    public var lock: Bool = false
    public var command: Option<VpnControlCommand> = None
    public var state: Option<String> = None
    public var failRelease: Bool = false
    public var writeHook: Option<(String) -> Unit> = None
}

class LedgerStoragePorts <: ListenerGenerationPorts {
    public let s: LedgerStorage

    public init(s: LedgerStorage) {
        this.s = s
    }

    public func acquire(): Bool {
        if (this.s.lock) {
            return false
        }
        this.s.lock = true
        return true
    }

    public func release(): Bool {
        this.s.lock = false
        return !this.s.failRelease
    }

    public func readCommand(): Option<VpnControlCommand> {
        return this.s.command
    }

    public func writeCommand(command: VpnControlCommand): Unit {
        this.s.command = Some(command)
    }

    public func readState(): Option<String> {
        return this.s.state
    }

    public func writeState(value: String): Unit {
        this.s.state = Some(value)
        match (this.s.writeHook) {
            case Some(hook) =>
                hook(value)
            case None =>
                ()
        }
    }
}

/** spawn 内运行 Bool 体并捕获结果/异常（绝不让线程异常外泄）。 */
class LedgerBoolOutcome {
    public var done: Bool = false
    public var value: Bool = false
    public var err: Option<Exception> = None
}

func ledgerRunBool(outcome: LedgerBoolOutcome, body: () -> Bool): Unit {
    try {
        outcome.value = body()
        outcome.done = true
    } catch (e: Exception) {
        outcome.err = Some(e)
    }
}

/** 对账端口桩：旋钮式（可配事件名、快照队列、存储引用、异常注入）。 */
class LedgerReconcilePorts <: PriorVpnStartPorts {
    public let log: LaunchEventLog
    public var enabledFlag: Bool = true
    public var logSnapshot: Bool = true
    public var snapshotEvent: String = "snapshot"
    public var journalEvent: String = "journal"
    public var signalEvent: String = "signal"
    public var extensionEvent: String = "extension"
    public var useSnapshotQueue: Bool = false
    public var snapshotQueue: Array<Option<Bool>> = Array<Option<Bool>>(0, repeat: None)
    public var snapshotCursor: Int64 = 0
    public var storageRef: Option<LedgerStorage> = None
    public var commandValue: Option<VpnControlCommand> = None
    public var statusValue: Option<VpnControlStatus> = None
    public var statusThrows: Bool = false
    public var innerPorts: Option<ListenerGenerationPorts> = None
    public var lastWritten: Option<VpnControlCommand> = None
    public var stopExtensionThrows: Bool = false

    public init(log: LaunchEventLog) {
        this.log = log
    }

    public func enabled(): Bool {
        return this.enabledFlag
    }

    public func hasNoVpn(): Bool {
        if (this.logSnapshot) {
            this.log.push(this.snapshotEvent)
        }
        if (this.useSnapshotQueue) {
            if (this.snapshotCursor >= this.snapshotQueue.size) {
                throw Exception("snapshot unavailable")
            }
            let known = this.snapshotQueue[this.snapshotCursor]
            this.snapshotCursor += 1
            match (known) {
                case Some(v) =>
                    return v
                case None =>
                    throw Exception("snapshot unavailable")
            }
        }
        return true
    }

    public func readCommand(): Option<VpnControlCommand> {
        match (this.storageRef) {
            case Some(s) =>
                return s.command
            case None =>
                return this.commandValue
        }
    }

    public func readStatus(): Option<VpnControlStatus> {
        if (this.statusThrows) {
            throw Exception("status unavailable")
        }
        return this.statusValue
    }

    public func writeCommand(command: VpnControlCommand): Unit {
        this.log.push(this.journalEvent)
        this.lastWritten = Some(command)
        match (this.innerPorts) {
            case Some(p) =>
                writeListenerGenerationCommand(p, command)
            case None =>
                ()
        }
    }

    public func signalStop(id: String): Unit {
        this.log.push(this.signalEvent)
    }

    public func stopExtension(): Unit {
        this.log.push(this.extensionEvent)
        if (this.stopExtensionThrows) {
            throw Exception("stop unavailable")
        }
    }

    public func trace(step: Int64): Unit {
        let _ = step
    }
}

/** 快照样本：TS { snapshots, stopFails, expected } 的等价载体。 */
class LedgerReconcileSample {
    public let snapshots: Array<Option<Bool>>
    public let stopFails: Bool
    public let expected: Array<String>

    public init(snapshots: Array<Option<Bool>>, stopFails: Bool, expected: Array<String>) {
        this.snapshots = snapshots
        this.stopFails = stopFails
        this.expected = expected
    }
}

// ===== 辅助函数 =====

func ledgerCommand(id!: String = "1234567890abcdef1234567890abcdef",
    action!: VpnAction = VpnAction.Start): VpnControlCommand {
    return VpnControlCommand(id, action, 1, 1000, true)
}

func ledgerNonce(): String {
    return "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
}

func ledgerOtherNonce(): String {
    return "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
}

/** i 的 32 位十六进制 padStart 形式（如 1 → "000...01"）。 */
func ledgerTestId(value: Int64): String {
    let digits = "0123456789abcdef".toArray()
    let out = Array<UInt8>(32, repeat: 0x30)
    var v = value
    var i: Int64 = 31
    while (v > 0) {
        out[i] = digits[Int64(v % 16)]
        v = v / 16
        i -= 1
    }
    return String.fromUtf8(out)
}

func ledgerStatePhase(s: LedgerStorage): String {
    let root = jsonParse(s.state.getOrThrow()).getOrThrow()
    return strField(jsonGet(root, "phase")).getOrThrow()
}

func ledgerStateSequence(s: LedgerStorage): Int64 {
    let root = jsonParse(s.state.getOrThrow()).getOrThrow()
    return Int64(numField(jsonGet(root, "sequence")).getOrThrow())
}

func ledgerEncodedPhase(value: String): String {
    let root = jsonParse(value).getOrThrow()
    return strField(jsonGet(root, "phase")).getOrThrow()
}

func ledgerSameCommand(a: VpnControlCommand, b: VpnControlCommand): Bool {
    return a.id == b.id && a.action == b.action && a.groupIndex == b.groupIndex &&
        a.timeoutMs == b.timeoutMs && a.listenerConsent == b.listenerConsent
}

@Test
class ListenerGenerationLedgerTests {

    // 1. only live UI approval of a fresh extension challenge permits one claim
    @TestCase
    func onlyLiveUiApprovalOfAFreshExtensionChallengePermitsOneClaim() {
        let s = LedgerStorage()
        let ports = LedgerStoragePorts(s)
        let c = ledgerCommand()
        s.command = Some(c) // 遗留陈旧命令无状态，从不授予批准
        @Assert(!challengeListenerGeneration(ports, c, ledgerNonce()))
        writeListenerGenerationCommand(ports, c)
        @Assert(challengeListenerGeneration(ports, c, ledgerNonce()))
        @Assert(!challengeListenerGeneration(ports, c, ledgerOtherNonce()))
        @Assert(!claimListenerGeneration(ports, c, ledgerNonce()))
        let approved = approveListenerGeneration(ports, c, { => true })
        @Assert(approved)
        @Assert(!claimListenerGeneration(ports, c, ledgerOtherNonce()))
        // TS 为 16 路 Promise.all 并发；JS 单线程下实为串行 acquire 竞争，
        // 仓颉映射为串行 16 次，同为恰 1 真。
        var trues: Int64 = 0
        var i: Int64 = 0
        while (i < 16) {
            if (claimListenerGeneration(ports, c, ledgerNonce())) {
                trues += 1
            }
            i += 1
        }
        @Assert(trues == 1)
        @Assert(!claimListenerGeneration(ports, c, ledgerNonce()))
        @Assert(ledgerStatePhase(s) == "claimed")
    }

    // 2. stop makes old pending, challenged or approved generations unusable after restart
    @TestCase
    func stopMakesOldGenerationsUnusableAfterRestart() {
        for (phaseName in ["pending", "challenged", "approved"]) {
            let s = LedgerStorage()
            let ports = LedgerStoragePorts(s)
            let c = ledgerCommand()
            writeListenerGenerationCommand(ports, c)
            if (phaseName != "pending") {
                @Assert(challengeListenerGeneration(ports, c, ledgerNonce()))
            }
            if (phaseName == "approved") {
                let approved = approveListenerGeneration(ports, c, { => true })
                @Assert(approved)
            }
            writeListenerGenerationCommand(ports, ledgerCommand(id: c.id, action: VpnAction.Stop))
            @Assert(!challengeListenerGeneration(ports, c, ledgerNonce()))
            let approvedAgain = approveListenerGeneration(ports, c, { => true })
            @Assert(!approvedAgain)
            @Assert(!claimListenerGeneration(ports, c, ledgerNonce()))
        }
    }

    // 3. unapproved and migrated legacy starts also require a live challenge
    @TestCase
    func unapprovedAndMigratedLegacyStartsAlsoRequireALiveChallenge() {
        let s = LedgerStorage()
        let ports = LedgerStoragePorts(s)
        let c = VpnControlCommand("1234567890abcdef1234567890abcdef", VpnAction.Start, 1, 1000, false)
        s.command = Some(c)
        @Assert(!challengeListenerGeneration(ports, c, ledgerNonce()))
        writeListenerGenerationCommand(ports, c)
        @Assert(challengeListenerGeneration(ports, c, ledgerNonce()))
        let approved = approveListenerGeneration(ports, c, { => true })
        @Assert(approved)
        @Assert(claimListenerGeneration(ports, c, ledgerNonce()))
        @Assert(!claimListenerGeneration(ports, c, ledgerNonce()))
    }

    // 4. terminal state written before dispatch prevents any session start
    @TestCase
    func terminalStateWrittenBeforeDispatchPreventsAnySessionStart() {
        let s = LedgerStorage()
        let ports = LedgerStoragePorts(s)
        let c = ledgerCommand()
        let dispatched = FourChainIntBox()
        writeListenerGenerationCommand(ports, c)
        @Assert(challengeListenerGeneration(ports, c, ledgerNonce()))
        let approved = approveListenerGeneration(ports, c, { => true })
        @Assert(approved)
        @Assert(claimListenerGeneration(ports, c, ledgerNonce()))
        writeListenerGenerationCommand(ports, ledgerCommand(id: c.id, action: VpnAction.Stop))
        let box = fourChainExpectRejected({ =>
            dispatchListenerGeneration(ports, c, { => true }, { =>
                return spawn {
                    dispatched.value += 1
                }
            })
        })
        @Assert(fourChainRejectedWith(box, "generation unavailable"))
        @Assert(dispatched.value == 0)
    }

    // 5. crash or failed release leaves a non-reusable state and missing live UI cannot approve
    @TestCase
    func failedReleaseLeavesNonReusableStateAndMissingLiveUiCannotApprove() {
        let s = LedgerStorage()
        let ports = LedgerStoragePorts(s)
        let c = ledgerCommand()
        writeListenerGenerationCommand(ports, c)
        @Assert(challengeListenerGeneration(ports, c, ledgerNonce()))
        let denied = approveListenerGeneration(ports, c, { => false })
        @Assert(!denied)
        @Assert(!challengeListenerGeneration(ports, c, ledgerOtherNonce()))
        let approved = approveListenerGeneration(ports, c, { => true })
        @Assert(approved)
        s.failRelease = true
        @Assert(!claimListenerGeneration(ports, c, ledgerNonce()))
        s.failRelease = false
        @Assert(!claimListenerGeneration(ports, c, ledgerNonce()))
    }

    // 6. cancellation while approval writes terminal before releasing lock
    @TestCase
    func cancellationWhileApprovalWritesTerminalBeforeReleasingLock() {
        let s = LedgerStorage()
        let ports = LedgerStoragePorts(s)
        let c = ledgerCommand()
        writeListenerGenerationCommand(ports, c)
        @Assert(challengeListenerGeneration(ports, c, ledgerNonce()))
        let log = LaunchEventLog()
        let release = AtomicBool(false)
        s.writeHook = Some({ value =>
            if (ledgerEncodedPhase(value) == "approved") {
                log.push("approved-write")
                launchWaitGate(release)
            }
        })
        let alive = FourChainBoolBox()
        alive.value = true
        let outcome = LedgerBoolOutcome()
        let fut = spawn {
            ledgerRunBool(outcome, { => approveListenerGeneration(ports, c, { => alive.value }) })
        }
        @Assert(launchWaitEvent(log, "approved-write"))
        alive.value = false
        release.store(true)
        fut.get()
        @Assert(outcome.done)
        @Assert(!outcome.value)
        @Assert(outcome.err.isNone())
        @Assert(ledgerStatePhase(s) == "terminal")
        @Assert(!claimListenerGeneration(ports, c, ledgerNonce()))
    }

    // 7. one monotonic record supports more than 128 reconciled generations
    @TestCase
    func oneMonotonicRecordSupportsMoreThan128ReconciledGenerations() {
        let s = LedgerStorage()
        let ports = LedgerStoragePorts(s)
        var i: Int64 = 1
        while (i <= 140) {
            let id = ledgerTestId(i)
            writeListenerGenerationCommand(ports, ledgerCommand(id: id))
            writeListenerGenerationCommand(ports, ledgerCommand(id: id, action: VpnAction.Stop))
            i += 1
        }
        @Assert(ledgerStateSequence(s) == 140)
        @Assert(ledgerStatePhase(s) == "terminal")
    }

    // 8. reconciling a self-cancelled start retires its claimed generation before the next start
    @TestCase
    func reconcilingSelfCancelledStartRetiresClaimedGenerationBeforeNextStart() {
        let s = LedgerStorage()
        let ports = LedgerStoragePorts(s)
        let previous = ledgerCommand()
        let next = ledgerCommand(id: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        writeListenerGenerationCommand(ports, previous)
        @Assert(challengeListenerGeneration(ports, previous, ledgerNonce()))
        let approved = approveListenerGeneration(ports, previous, { => true })
        @Assert(approved)
        @Assert(claimListenerGeneration(ports, previous, ledgerNonce()))
        let rej = fourChainExpectRejected({ => writeListenerGenerationCommand(ports, next) })
        @Assert(fourChainRejectedWith(rej, "generation unavailable"))

        let log = LaunchEventLog()
        let p = LedgerReconcilePorts(log)
        p.storageRef = Some(s)
        p.innerPorts = Some(ports)
        p.statusValue = Some(VpnControlStatus(previous.id, VpnControlPhase.Cancelled))
        @Assert(reconcilePriorVpnStart(p))
        @Assert(launchSameEvents(log.snapshot(), ["snapshot", "journal", "signal", "extension", "snapshot"]))
        @Assert(p.lastWritten.isSome())
        @Assert(ledgerSameCommand(p.lastWritten.getOrThrow(),
            ledgerCommand(id: previous.id, action: VpnAction.Stop)))
        writeListenerGenerationCommand(ports, next)
        @Assert(ledgerStateSequence(s) == 2)
        @Assert(s.command.isSome())
        @Assert((s.command.getOrThrow()).id == next.id)
    }

    // 9. matching stale active records retire the exact old generation before the next start
    @TestCase
    func matchingStaleActiveRecordsRetireExactOldGenerationBeforeNextStart() {
        for (alreadyStopped in [false, true]) {
            let s = LedgerStorage()
            let ports = LedgerStoragePorts(s)
            let previous = ledgerCommand()
            let next = ledgerCommand(id: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
            writeListenerGenerationCommand(ports, previous)
            @Assert(challengeListenerGeneration(ports, previous, ledgerNonce()))
            let approved = approveListenerGeneration(ports, previous, { => true })
            @Assert(approved)
            @Assert(claimListenerGeneration(ports, previous, ledgerNonce()))
            if (alreadyStopped) {
                writeListenerGenerationCommand(ports, ledgerCommand(id: previous.id, action: VpnAction.Stop))
            }
            let log = LaunchEventLog()
            let p = LedgerReconcilePorts(log)
            p.storageRef = Some(s)
            p.innerPorts = Some(ports)
            p.snapshotEvent = "no VPN"
            p.journalEvent = "terminal stop"
            p.extensionEvent = "own extension stop"
            p.statusValue = Some(VpnControlStatus(previous.id, VpnControlPhase.Active))
            @Assert(reconcilePriorVpnStart(p))
            @Assert(launchSameEvents(log.snapshot(), ["no VPN", "no VPN", "terminal stop", "signal",
                "own extension stop", "no VPN"]))
            @Assert(p.lastWritten.isSome())
            @Assert(ledgerSameCommand(p.lastWritten.getOrThrow(),
                ledgerCommand(id: previous.id, action: VpnAction.Stop)))
            writeListenerGenerationCommand(ports, next)
            @Assert(ledgerStateSequence(s) == 2)
            @Assert(s.command.isSome())
            @Assert((s.command.getOrThrow()).id == next.id)
        }
    }

    // 10. active-history recovery rejects a live VPN, an unknown snapshot, a stop failure,
    //     or a VPN appearing again
    @TestCase
    func activeHistoryRecoveryRejectsLiveVpnUnknownSnapshotStopFailureOrReappearingVpn() {
        let previous = ledgerCommand()
        let samples = [
            LedgerReconcileSample([Some(false)], false, ["snapshot"]),
            LedgerReconcileSample([Some(true), Some(false)], false, ["snapshot", "snapshot"]),
            LedgerReconcileSample([Some(true), None], false, ["snapshot", "snapshot"]),
            LedgerReconcileSample([Some(true), Some(true)], true, ["snapshot", "snapshot", "journal",
                "signal", "extension"]),
            LedgerReconcileSample([Some(true), Some(true), Some(false)], false, ["snapshot", "snapshot",
                "journal", "signal", "extension", "snapshot"])
        ]
        for (sample in samples) {
            let log = LaunchEventLog()
            let p = LedgerReconcilePorts(log)
            p.useSnapshotQueue = true
            p.snapshotQueue = sample.snapshots
            p.commandValue = Some(previous)
            p.statusValue = Some(VpnControlStatus(previous.id, VpnControlPhase.Active))
            p.stopExtensionThrows = sample.stopFails
            @Assert(!reconcilePriorVpnStart(p))
            @Assert(launchSameEvents(log.snapshot(), sample.expected))
            if (p.lastWritten.isSome()) {
                @Assert(ledgerSameCommand(p.lastWritten.getOrThrow(),
                    ledgerCommand(id: previous.id, action: VpnAction.Stop)))
            }
        }
    }

    // 11. prior-start reconciliation cannot replace a mismatched, malformed or unconfirmed journal
    @TestCase
    func priorStartReconciliationCannotReplaceMismatchedMalformedOrUnconfirmedJournal() {
        let previous = ledgerCommand()
        let missing = LedgerReconcilePorts(LaunchEventLog())
        missing.logSnapshot = false
        missing.commandValue = Some(previous)
        @Assert(!reconcilePriorVpnStart(missing))
        @Assert(missing.log.snapshot().size == 0)
        let malformed = LedgerReconcilePorts(LaunchEventLog())
        malformed.logSnapshot = false
        malformed.commandValue = Some(previous)
        malformed.statusThrows = true // TS 畸形状态对象（多余键）的等价模拟
        @Assert(!reconcilePriorVpnStart(malformed))
        @Assert(malformed.log.snapshot().size == 0)
        let nonceId = ledgerNonce()
        for (phase in [VpnControlPhase.Active, VpnControlPhase.Cancelled]) {
            let p = LedgerReconcilePorts(LaunchEventLog())
            p.logSnapshot = false
            p.commandValue = Some(previous)
            p.statusValue = Some(VpnControlStatus(nonceId, phase))
            @Assert(!reconcilePriorVpnStart(p))
            @Assert(p.log.snapshot().size == 0)
        }
    }

    // 12. malformed state and sequence exhaustion reject instead of resetting history
    @TestCase
    func malformedStateAndSequenceExhaustionRejectInsteadOfResettingHistory() {
        let s = LedgerStorage()
        let ports = LedgerStoragePorts(s)
        let c = ledgerCommand()
        let bads = [
            "{}",
            "{\"version\":1,\"version\":1}",
            "{\"version\":1,\"sequence\":0,\"phase\":\"terminal\",\"challenge\":\"\",\"command\":{}}"
        ]
        for (bad in bads) {
            s.state = Some(bad)
            let rej = fourChainExpectRejected({ => writeListenerGenerationCommand(ports, c) })
            @Assert(fourChainRejectedWith(rej, "generation unavailable"))
            @Assert(!challengeListenerGeneration(ports, c, ledgerNonce()))
        }
        // Number.MAX_SAFE_INTEGER（9007199254740991）terminal 旧代：序列耗尽拒绝新 start。
        let maxState = jsonSerialize(JObj([
            ("version", JNum(1.0)),
            ("sequence", JNum(9007199254740991.0)),
            ("phase", JStr("terminal")),
            ("challenge", JStr("")),
            ("command", commandJson(2, c.id, "start", 1, 1000, true))
        ]))
        s.state = Some(maxState)
        let rej = fourChainExpectRejected({ =>
            writeListenerGenerationCommand(ports, ledgerCommand(id: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"))
        })
        @Assert(fourChainRejectedWith(rej, "generation unavailable"))
    }
}
