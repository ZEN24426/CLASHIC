package clashic.subscription

import std.sync.AtomicBool
import std.unittest.*
import std.unittest.testmacro.*

/**
 * ListenerConsentStore 测试（原 tools/region-groups/listener-consent.test.mjs 5 测移植）。
 *
 * 同步模型偏差（相对 TS promise 队列时序）：
 * - 排队顺序由 queueMon 串行保证；TS 微任务时序以「先 spawn 先入队 +
 *   门控 AtomicBool + writeEntered 事件」复现。
 * - 测试 5 中 setApproved 与 load 的排队先后，用 writeEntered 屏障确保
 *   setAccepted 先持有队列后再启动 load 线程。
 */

// ===== 测试基建（subscription 包内） =====

class ConsentErrBox {
    public var err: Option<Exception> = None
}

class ConsentIntBox {
    public var value: Int64 = 0
}

class ConsentBoolOutcome {
    public var err: Option<Exception> = None
    public var value: Bool = false
}

/** 执行 body 并捕获异常（由调用方检查 err）。 */
func consentExpect<T>(body: () -> T): ConsentErrBox {
    let box = ConsentErrBox()
    try {
        let _ = body()
    } catch (e: Exception) {
        box.err = Some(e)
    }
    return box
}

func consentRejectedWith(box: ConsentErrBox, needle: String): Bool {
    if (box.err.isNone()) {
        return false
    }
    return ((box.err.getOrThrow()).message).contains(needle)
}

/** 执行 body 并保留布尔结果或异常（spawn 体内使用，绝不外泄线程异常）。 */
func consentRunBool(body: () -> Bool): ConsentBoolOutcome {
    let outcome = ConsentBoolOutcome()
    try {
        outcome.value = body()
    } catch (e: Exception) {
        outcome.err = Some(e)
    }
    return outcome
}

func consentOptionIs(raw: Option<String>, expected: String): Bool {
    match (raw) {
        case Some(s) => return s == expected
        case None => return false
    }
}

/** 轮询等待谓词为真（30 秒上限，避免测试挂死）。 */
func consentWaitUntil(pred: () -> Bool): Bool {
    var spins: Int64 = 0
    while (!pred() && spins < 30000) {
        sleep(Duration.millisecond)
        spins += 1
    }
    return pred()
}

/** 内存后端：旋钮控制写行为（提交后失败 / 空写），默认提交并更新。 */
class ConsentMemoryBackend <: ListenerConsentBackend {
    public var rawValue: Option<String> = None
    public let writes: ConsentIntBox = ConsentIntBox()
    public var writeFailsAfterCommit: Bool = false
    public var writeIsNoop: Bool = false

    public func read(): Option<String> {
        return this.rawValue
    }

    public func write(value: String): Unit {
        this.writes.value += 1
        if (this.writeIsNoop) {
            return
        }
        this.rawValue = Some(value)
        if (this.writeFailsAfterCommit) {
            throw Exception("late failure")
        }
    }
}

/** 门控写后端：write 置 writeEntered 后阻塞至 release，再提交（测试 5 排队时序）。 */
class ConsentGatedWriteBackend <: ListenerConsentBackend {
    public var rawValue: Option<String> = None
    public let writeEntered: AtomicBool = AtomicBool(false)
    public let release: AtomicBool = AtomicBool(false)

    public func read(): Option<String> {
        return this.rawValue
    }

    public func write(value: String): Unit {
        this.writeEntered.store(true)
        var spins: Int64 = 0
        while (!this.release.load() && spins < 30000) {
            sleep(Duration.millisecond)
            spins += 1
        }
        this.rawValue = Some(value)
    }
}

@Test
class ListenerConsentStoreTests {
    // 1. a missing preference defaults to no approval without writing
    @TestCase
    func missingPreferenceDefaultsToNoApprovalWithoutWriting() {
        let backend = ConsentMemoryBackend()
        let store = ListenerConsentStore(backend)
        @Assert(store.load() == false)
        @Assert(backend.rawValue.isNone())
        @Assert(backend.writes.value == 0)
    }

    // 2. explicit user choice survives a fresh store and can be withdrawn
    @TestCase
    func explicitUserChoiceSurvivesAFreshStoreAndCanBeWithdrawn() {
        let backend = ConsentMemoryBackend()
        let store = ListenerConsentStore(backend)
        @Assert(store.setApproved(true))
        @Assert(consentOptionIs(backend.rawValue, "{\"version\":1,\"approved\":true}"))
        let restarted = ListenerConsentStore(backend)
        @Assert(restarted.load())
        @Assert(restarted.setApproved(false) == false)
        @Assert(consentOptionIs(backend.rawValue, "{\"version\":1,\"approved\":false}"))
        @Assert(ListenerConsentStore(backend).load() == false)
    }

    // 3. only exact canonical fixed fields can express approval
    @TestCase
    func onlyExactCanonicalFixedFieldsCanExpressApproval() {
        let bad = ["", "true", "{\"approved\":true,\"version\":1}",
            "{\"version\":1,\"approved\":true,\"approved\":false}", "{\"version\":1,\"approved\":1}",
            "{\"version\":1,\"approved\":true,\"extra\":1}"]
        for (input in bad) {
            let box = consentExpect({ => parseListenerConsent(input) })
            @Assert(box.err.isSome())
        }
        @Assert(parseListenerConsent("{\"version\":1,\"approved\":true}"))
        @Assert(parseListenerConsent("{\"version\":1,\"approved\":false}") == false)
    }

    // 4. failed or unconfirmed writes poison this store and cannot authorize a request
    @TestCase
    func failedOrUnconfirmedWritesPoisonThisStoreAndCannotAuthorizeARequest() {
        // 提交后失败的写：结果不确定，绝不报告为成功
        let backend = ConsentMemoryBackend()
        backend.rawValue = Some("{\"version\":1,\"approved\":false}")
        backend.writeFailsAfterCommit = true
        let store = ListenerConsentStore(backend)
        let rejected = consentExpect({ => store.setApproved(true) })
        @Assert(consentRejectedWith(rejected, "listener preference unavailable"))
        let poisoned = consentExpect({ => store.load() })
        @Assert(consentRejectedWith(poisoned, "listener preference unavailable"))
        @Assert(consentOptionIs(backend.rawValue, "{\"version\":1,\"approved\":true}"))
        // 未确认的写（读回不匹配）同样毒化
        let unconfirmedBackend = ConsentMemoryBackend()
        unconfirmedBackend.rawValue = Some("{\"version\":1,\"approved\":false}")
        unconfirmedBackend.writeIsNoop = true
        let unconfirmed = ListenerConsentStore(unconfirmedBackend)
        let rejected2 = consentExpect({ => unconfirmed.setApproved(true) })
        @Assert(consentRejectedWith(rejected2, "listener preference unavailable"))
        let poisoned2 = consentExpect({ => unconfirmed.load() })
        @Assert(consentRejectedWith(poisoned2, "listener preference unavailable"))
    }

    // 5. a snapshot waits for earlier writes, rather than observing an intermediate state
    @TestCase
    func snapshotWaitsForEarlierWritesRatherThanObservingAnIntermediateState() {
        let backend = ConsentGatedWriteBackend()
        let store = ListenerConsentStore(backend)
        let updateFut = spawn {
            consentRunBool({ => store.setApproved(true) })
        }
        @Assert(consentWaitUntil({ => backend.writeEntered.load() }))
        let snapshotFut = spawn {
            consentRunBool({ => store.load() })
        }
        backend.release.store(true)
        let update = updateFut.get()
        @Assert(update.err.isNone())
        @Assert(update.value)
        let snapshot = snapshotFut.get()
        @Assert(snapshot.err.isNone())
        @Assert(snapshot.value)
    }
}
