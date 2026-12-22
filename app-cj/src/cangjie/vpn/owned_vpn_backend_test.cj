package clashic.vpn

import std.sync.AtomicBool
import std.unittest.*
import std.unittest.testmacro.*

/**
 * OwnedVpnBackend 测试（原 owned-vpn-backend.test.mjs 20 测移植，19 测）。
 *
 * OVB14（SystemTunConnection .ets 源码动态加载追踪）跳过：依赖 Node
 * stripTypeScriptTypes 动态求值 .ets 源文件，仓颉无对应机制；其核心
 * 断言（invalid TUN fd after successful create 证明保留）已由 OVB5
 * 同路径覆盖。
 *
 * 同步模型偏差（相对 TS 微任务时序）：
 * - TS 中 stop()/close() 的同步前段（closed 标记 + invalidate）先于
 *   pending 门控放行；本模型通过等待 'backend-invalidate' 事件
 *  （fixture 的 onInvalidate 钩子）再放行门控来固化同一顺序。
 */

/** 自有 VPN 连接测试桩：override 完全接管（含日志），默认路径打日志。 */
class OvbTestConnection <: OwnedVpnConnection {
    public let log: LaunchEventLog
    public var protectOverride: Option<() -> Unit> = None
    public var generateOverride: Option<() -> String> = None
    public var createOverride: Option<(OwnedVpnConfig) -> Int64> = None
    public var destroyOverride: Option<(String) -> Unit> = None

    public init(log: LaunchEventLog) {
        this.log = log
    }

    public func protectProcessNet(): Unit {
        match (this.protectOverride) {
            case Some(f) => f()
            case None => this.log.push("protect")
        }
    }

    public func generateVpnId(): String {
        match (this.generateOverride) {
            case Some(f) => return f()
            case None =>
                this.log.push("id")
                return "vpn-test-id"
        }
    }

    public func create(config: OwnedVpnConfig): Int64 {
        match (this.createOverride) {
            case Some(f) => return f(config)
            case None =>
                this.log.push("create:${config.vpnId}")
                return 9
        }
    }

    public func destroy(vpnId: String): Unit {
        match (this.destroyOverride) {
            case Some(f) => f(vpnId)
            case None => this.log.push("destroy:${vpnId}")
        }
    }
}

/** 自有 VPN 引擎测试桩：默认 prepare 打 'prepare' 并保护 fixture 后端。 */
class OvbTestEngine <: PacketEngine {
    public let log: LaunchEventLog
    public let backend: OwnedVpnBackend
    public var prepareOverride: Option<() -> Unit> = None
    public var stopOverride: Option<() -> Unit> = None

    public init(log: LaunchEventLog, backend: OwnedVpnBackend) {
        this.log = log
        this.backend = backend
    }

    public func prepare(): Unit {
        match (this.prepareOverride) {
            case Some(f) => f()
            case None =>
                this.log.push("prepare")
                this.backend.prepareProtection({ conn => conn.protectProcessNet() })
        }
    }

    public func attach(fd: Int64): Unit {
        this.log.push("attach:${fd}")
    }

    public func requestCancel(): Unit {
        this.log.push("cancel")
    }

    public func stop(): Unit {
        match (this.stopOverride) {
            case Some(f) => f()
            case None => this.log.push("stop")
        }
    }
}

class OvbFixture {
    public let log: LaunchEventLog
    public let connection: OvbTestConnection
    public let backend: OwnedVpnBackend
    public let tun: TunConnection
    public let engine: OvbTestEngine
    public let session: VpnSession

    public init() {
        let log = LaunchEventLog()
        let connection = OvbTestConnection(log)
        let backend = OwnedVpnBackend({ =>
            log.push("connection")
            connection
        }, { id => OwnedVpnConfig(id) }, onInvalidate: Some({ => log.push("backend-invalidate") }))
        let tun = TunConnection({ => () }, backend)
        let engine = OvbTestEngine(log, backend)
        let session = VpnSession(tun, engine: Some(engine))
        this.log = log
        this.connection = connection
        this.backend = backend
        this.tun = tun
        this.engine = engine
        this.session = session
    }
}

/** 伪造证明后端：create 抛出他人的证明，destroy 仅计数。 */
class OvbFakeProofBackend <: TunBackend {
    public let proof: Exception
    public let destroys: FourChainIntBox = FourChainIntBox()

    public init(proof: Exception) {
        this.proof = proof
    }

    public func create(): Int64 {
        throw this.proof
    }

    public func destroy(): Unit {
        this.destroys.value += 1
    }

    public func invalidate(): Unit {
        ()
    }

    public func consumeCreateNotDispatchedProof(error: Exception): Bool {
        return false
    }

    public func consumeDestroyUncertainProof(error: Exception): Bool {
        return false
    }
}

/** OvbReplayConnection 与其后端的循环引用盒。 */
class OvbReplayConnBox {
    public var backend: Option<OwnedVpnBackend> = None
}

/** 重放用连接：首次 generate 抛出；create 内检查旧证明是否仍有效后重抛。 */
class OvbReplayConnection <: OwnedVpnConnection {
    public let connBox: OvbReplayConnBox
    public let proofBox: FourChainErrBox
    public let attempt: FourChainIntBox = FourChainIntBox()
    public let dispatched: FourChainIntBox = FourChainIntBox()
    public let validAfterDispatch: FourChainBoolBox = FourChainBoolBox()

    public init(connBox: OvbReplayConnBox, proofBox: FourChainErrBox) {
        this.connBox = connBox
        this.proofBox = proofBox
    }

    public func protectProcessNet(): Unit {
        ()
    }

    public func generateVpnId(): String {
        this.attempt.value += 1
        if (this.attempt.value == 1) {
            throw Exception("first failed")
        }
        return "id"
    }

    public func create(config: OwnedVpnConfig): Int64 {
        this.dispatched.value += 1
        let proof = (this.proofBox.err).getOrThrow()
        let backend = (this.connBox.backend).getOrThrow()
        this.validAfterDispatch.value = isOwnedVpnCreateNotDispatchedFor(proof, backend)
        throw proof
    }

    public func destroy(vpnId: String): Unit {
        throw Exception("must not destroy")
    }
}

@Test
class OwnedVpnBackendTests {
    // 1. real session ordering uses one generated identity and destroys only that identity
    @TestCase
    func realSessionOrderingUsesOneGeneratedIdentityAndDestroysOnlyThatIdentity() {
        let f = OvbFixture()
        f.session.start()
        @Assert(f.session.state == SessionState.Active)
        @Assert(launchSameEvents(f.log.snapshot(), [
            "prepare",
            "connection",
            "protect",
            "id",
            "create:vpn-test-id",
            "attach:9"
        ]))
        f.session.stop()
        let events = f.log.snapshot()
        @Assert(fourChainIndexOf(events, "stop") < fourChainIndexOf(events, "destroy:vpn-test-id"))
        @Assert(fourChainCount(events, "destroy:vpn-test-id") == 1)
        @Assert(f.tun.state == TunState.Closed)
        @Assert(f.backend.state == OwnedVpnBackendState.Closed)
        @Assert(f.session.state == SessionState.Closed)
        let box = fourChainExpectRejected({ => f.session.start() })
        @Assert(fourChainRejectedWith(box, "not idle"))
    }

    // 2. generation failure is proved pre-dispatch and cannot trigger destroy
    @TestCase
    func generationFailureIsProvedPreDispatchAndCannotTriggerDestroy() {
        let f = OvbFixture()
        f.connection.generateOverride = Some({ =>
            f.log.push("id-failed")
            throw Exception("private detail")
        })
        let box = fourChainExpectRejected({ => f.session.start() })
        @Assert(fourChainRejectedWith(box, "not dispatched"))
        @Assert(f.tun.state == TunState.Idle)
        @Assert(f.session.state == SessionState.Idle)
        let events = f.log.snapshot()
        @Assert(fourChainCount(events, "stop") == 1)
        @Assert(fourChainCountPrefix(events, "create:") == 0)
        @Assert(fourChainCountPrefix(events, "destroy:") == 0)
    }

    // 3. invalid ID or mismatched config fails before system create
    @TestCase
    func invalidIdOrMismatchedConfigFailsBeforeSystemCreate() {
        var longId = ""
        while (longId.size < 257) {
            longId += "a"
        }
        let badIds = ["", " ", longId]
        for (bad in badIds) {
            let f = OvbFixture()
            f.connection.generateOverride = Some({ => bad })
            let box = fourChainExpectRejected({ => f.session.start() })
            @Assert(fourChainRejectedWith(box, "not dispatched"))
            let events = f.log.snapshot()
            @Assert(fourChainCountPrefix(events, "create:") == 0)
            @Assert(fourChainCountPrefix(events, "destroy:") == 0)
        }
        // config 闭包返回的 vpnId 与生成的 ID 不匹配：create 不得分发。
        let called = FourChainBoolBox()
        let connM = OvbTestConnection(LaunchEventLog())
        connM.generateOverride = Some({ => "expected" })
        connM.createOverride = Some({ _ =>
            called.value = true
            9
        })
        let backendM = OwnedVpnBackend({ => connM }, { _ => OwnedVpnConfig("different") })
        backendM.prepareProtection({ c => c.protectProcessNet() })
        let tunM = TunConnection({ => () }, backendM)
        let boxM = fourChainExpectRejected({ => tunM.create() })
        @Assert(fourChainRejectedWith(boxM, "not dispatched"))
        @Assert(called.value == false)
    }

    // 4. system create rejection retains unknown ownership and never blindly destroys
    @TestCase
    func systemCreateRejectionRetainsUnknownOwnershipAndNeverBlindlyDestroys() {
        let f = OvbFixture()
        f.connection.createOverride = Some({ cfg =>
            f.log.push("create:${cfg.vpnId}")
            throw Exception("could include config")
        })
        let box = fourChainExpectRejected({ => f.session.start() })
        @Assert(fourChainRejectedWith(box, "cleanup is required"))
        @Assert(f.tun.state == TunState.Uncertain)
        @Assert(f.backend.state == OwnedVpnBackendState.Uncertain)
        @Assert(fourChainCountPrefix(f.log.snapshot(), "destroy:") == 0)
        let destroyBox = fourChainExpectRejected({ => f.tun.destroy() })
        @Assert(fourChainRejectedWith(destroyBox, "ownership"))
    }

    // 5. resolved invalid fd is owned; engine stops before the exact-ID destroy
    @TestCase
    func resolvedInvalidFdIsOwnedAndEngineStopsBeforeExactIdDestroy() {
        let f = OvbFixture()
        f.connection.createOverride = Some({ cfg =>
            f.log.push("create:${cfg.vpnId}")
            -1
        })
        let box = fourChainExpectRejected({ => f.session.start() })
        @Assert(fourChainRejectedWith(box, "invalid TUN fd"))
        let events = f.log.snapshot()
        @Assert(fourChainIndexOf(events, "stop") < fourChainIndexOf(events, "destroy:vpn-test-id"))
        @Assert(fourChainCount(events, "destroy:vpn-test-id") == 1)
    }

    // 6. extension invalidation during ID generation prevents late system create
    @TestCase
    func extensionInvalidationDuringIdGenerationPreventsLateSystemCreate() {
        let f = OvbFixture()
        let idGate = AtomicBool(false)
        f.connection.generateOverride = Some({ =>
            f.log.push("id")
            launchWaitGate(idGate)
            "vpn-test-id"
        })
        let startBox = FourChainErrBox()
        let startFut = spawn {
            try {
                f.session.start()
                startBox.done = true
            } catch (e: Exception) {
                startBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(f.log, "id"))
        f.tun.invalidate()
        let closeBox = FourChainErrBox()
        let closeFut = spawn {
            try {
                f.session.close()
                closeBox.done = true
            } catch (e: Exception) {
                closeBox.err = Some(e)
            }
        }
        idGate.store(true)
        startFut.get()
        @Assert(fourChainRejectedWith(startBox, "not dispatched"))
        closeFut.get()
        @Assert(fourChainSucceeded(closeBox))
        @Assert(f.tun.state == TunState.Closed)
        let events = f.log.snapshot()
        @Assert(fourChainCountPrefix(events, "create:") == 0)
        @Assert(fourChainCountPrefix(events, "destroy:") == 0)
        @Assert(fourChainCountPrefix(events, "attach") == 0)
    }

    // 7. direct session stop during ID generation also prevents late system create
    @TestCase
    func directSessionStopDuringIdGenerationAlsoPreventsLateSystemCreate() {
        let f = OvbFixture()
        let idGate = AtomicBool(false)
        f.connection.generateOverride = Some({ =>
            f.log.push("id")
            launchWaitGate(idGate)
            "vpn-test-id"
        })
        let startBox = FourChainErrBox()
        let startFut = spawn {
            try {
                f.session.start()
                startBox.done = true
            } catch (e: Exception) {
                startBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(f.log, "id"))
        let stopBox = FourChainErrBox()
        let stopFut = spawn {
            try {
                f.session.stop()
                stopBox.done = true
            } catch (e: Exception) {
                stopBox.err = Some(e)
            }
        }
        // 等待 stop 的同步前段（closed 标记 + invalidate）完成后再放行，
        // 固化 TS 中 stop() 同步段先于 pending 结算的顺序。
        @Assert(launchWaitEvent(f.log, "backend-invalidate"))
        idGate.store(true)
        startFut.get()
        @Assert(fourChainRejectedWith(startBox, "not dispatched"))
        stopFut.get()
        @Assert(fourChainSucceeded(stopBox))
        @Assert(f.tun.state == TunState.Closed)
        @Assert(f.session.state == SessionState.Closed)
        let events = f.log.snapshot()
        @Assert(fourChainCountPrefix(events, "create:") == 0)
        @Assert(fourChainCountPrefix(events, "destroy:") == 0)
        @Assert(fourChainCountPrefix(events, "attach") == 0)
    }

    // 8. late successful create after extension invalidation is destroyed only after engine stops
    @TestCase
    func lateSuccessfulCreateAfterInvalidationDestroyedOnlyAfterEngineStops() {
        let f = OvbFixture()
        let createdGate = AtomicBool(false)
        let stoppedGate = AtomicBool(false)
        f.connection.createOverride = Some({ cfg =>
            f.log.push("create:${cfg.vpnId}")
            launchWaitGate(createdGate)
            9
        })
        f.engine.stopOverride = Some({ =>
            f.log.push("stop")
            launchWaitGate(stoppedGate)
        })
        let startBox = FourChainErrBox()
        let startFut = spawn {
            try {
                f.session.start()
                startBox.done = true
            } catch (e: Exception) {
                startBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(f.log, "create:vpn-test-id"))
        f.tun.invalidate()
        let closeBox = FourChainErrBox()
        let closeFut = spawn {
            try {
                f.session.close()
                closeBox.done = true
            } catch (e: Exception) {
                closeBox.err = Some(e)
            }
        }
        createdGate.store(true)
        @Assert(launchWaitEvent(f.log, "stop"))
        let midEvents = f.log.snapshot()
        @Assert(fourChainCountPrefix(midEvents, "destroy:") == 0)
        @Assert(fourChainCountPrefix(midEvents, "attach") == 0)
        stoppedGate.store(true)
        startFut.get()
        @Assert(fourChainRejectedWith(startBox, "shutdown"))
        closeFut.get()
        @Assert(fourChainSucceeded(closeBox))
        let events = f.log.snapshot()
        @Assert(fourChainCount(events, "destroy:vpn-test-id") == 1)
        @Assert(fourChainIndexOf(events, "stop") < fourChainIndexOf(events, "destroy:vpn-test-id"))
    }

    // 9. failed destruction retains identity and cannot blindly retry an uncertain outcome
    @TestCase
    func failedDestructionRetainsIdentityAndCannotBlindlyRetry() {
        let f = OvbFixture()
        let attempts = FourChainIntBox()
        f.connection.destroyOverride = Some({ id =>
            f.log.push("destroy:${id}")
            attempts.value += 1
            if (attempts.value == 1) {
                throw Exception("private")
            }
        })
        f.session.start()
        let stopBox1 = fourChainExpectRejected({ => f.session.stop() })
        @Assert(fourChainRejectedWith(stopBox1, "cleanup"))
        @Assert(f.tun.state == TunState.Uncertain)
        @Assert(f.backend.state == OwnedVpnBackendState.Uncertain)
        let stopBox2 = fourChainExpectRejected({ => f.session.stop() })
        @Assert(fourChainRejectedWith(stopBox2, "cleanup"))
        @Assert(f.session.state == SessionState.CleanupRequired)
        @Assert(fourChainCount(f.log.snapshot(), "destroy:vpn-test-id") == 1)
    }

    // 10. another backend cannot forge the pre-dispatch ownership proof
    @TestCase
    func anotherBackendCannotForgeThePreDispatchOwnershipProof() {
        let connO = OvbTestConnection(LaunchEventLog())
        connO.generateOverride = Some({ => throw Exception("failed") })
        let backendO = OwnedVpnBackend({ => connO }, { id => OwnedVpnConfig(id) })
        let proofBox = fourChainExpectRejected({ => backendO.create() })
        @Assert(proofBox.err.isSome())
        let fake = OvbFakeProofBackend(proofBox.err.getOrThrow())
        let tunF = TunConnection({ => () }, fake)
        let f = OvbFixture()
        let session = VpnSession(tunF, engine: Some(f.engine))
        let box = fourChainExpectRejected({ => session.start() })
        @Assert(fourChainRejectedWith(box, "cleanup is required"))
        @Assert(tunF.state == TunState.Uncertain)
        @Assert(fake.destroys.value == 0)
    }

    // 11. another VPN adapter cannot reuse a pre-dispatch proof minted for a different adapter
    @TestCase
    func anotherAdapterCannotReuseProofMintedForDifferentAdapter() {
        let f0 = OvbFixture()
        f0.connection.generateOverride = Some({ => throw Exception("failed") })
        let proofBox = fourChainExpectRejected({ => f0.tun.create() })
        @Assert(proofBox.err.isSome())
        let proof = proofBox.err.getOrThrow()
        let f = OvbFixture()
        let system = SessionTestSystem(LaunchEventLog())
        system.createOverride = Some({ => throw proof })
        let destroys = FourChainIntBox()
        system.destroyOverride = Some({ => destroys.value += 1 })
        let session = VpnSession(system, engine: Some(f.engine))
        let box = fourChainExpectRejected({ => session.start() })
        @Assert(fourChainRejectedWith(box, "cleanup is required"))
        @Assert(session.state == SessionState.CleanupRequired)
        @Assert(destroys.value == 0)
    }

    // 12. the same backend cannot replay an old pre-dispatch proof after a system create
    @TestCase
    func sameBackendCannotReplayOldProofAfterSystemCreate() {
        let connBox = OvbReplayConnBox()
        let proofBox = FourChainErrBox()
        let connR = OvbReplayConnection(connBox, proofBox)
        let backendR = OwnedVpnBackend({ => connR }, { id => OwnedVpnConfig(id) })
        connBox.backend = Some(backendR)
        backendR.prepareProtection({ c => c.protectProcessNet() })
        let firstBox = fourChainExpectRejected({ => backendR.create() })
        @Assert(firstBox.err.isSome())
        proofBox.err = firstBox.err
        let tunR = TunConnection({ => () }, backendR)
        let f = OvbFixture()
        let session = VpnSession(tunR, engine: Some(f.engine))
        let box = fourChainExpectRejected({ => session.start() })
        @Assert(fourChainRejectedWith(box, "cleanup is required"))
        @Assert(connR.validAfterDispatch.value == false)
        @Assert(connR.dispatched.value == 1)
        @Assert(tunR.state == TunState.Uncertain)
        @Assert(backendR.state == OwnedVpnBackendState.Uncertain)
    }

    // 13. a competing create cannot mint a no-dispatch proof while ID generation is pending
    @TestCase
    func competingCreateCannotMintNoDispatchProofWhileIdPending() {
        let f = OvbFixture()
        let idGate = AtomicBool(false)
        f.connection.generateOverride = Some({ =>
            f.log.push("id")
            launchWaitGate(idGate)
            "vpn-test-id"
        })
        f.backend.prepareProtection({ c => c.protectProcessNet() })
        let firstBox = FourChainErrBox()
        let firstFd = FourChainIntBox()
        let firstFut = spawn {
            try {
                firstFd.value = f.backend.create()
                firstBox.done = true
            } catch (e: Exception) {
                firstBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(f.log, "id"))
        let secondBox = fourChainExpectRejected({ => f.backend.create() })
        @Assert(secondBox.err.isSome())
        @Assert(isOwnedVpnCreateNotDispatchedFor(secondBox.err.getOrThrow(), f.backend) == false)
        idGate.store(true)
        firstFut.get()
        @Assert(firstBox.err.isNone())
        @Assert(firstFd.value == 9)
        f.backend.destroy()
    }

    // 14. （SystemTunConnection .ets 动态加载追踪）跳过：见文件头注释；OVB5 覆盖核心断言。

    // 15. protection setup proceeds to the platform connection after device evidence
    @TestCase
    func protectionSetupProceedsToPlatformConnectionAfterDeviceEvidence() {
        let connects = FourChainIntBox()
        let backendP = OwnedVpnBackend({ =>
            connects.value += 1
            throw Exception("unexpected")
        }, { id => OwnedVpnConfig(id) })
        let box = fourChainExpectRejected({ =>
            assertProcessProtectionSetupBlocked()
            backendP.prepareProtection({ c => c.protectProcessNet() })
        })
        @Assert(fourChainRejectedWith(box, "VPN protection outcome unavailable"))
        @Assert(connects.value == 1)
        @Assert(backendP.state == OwnedVpnBackendState.Uncertain)
    }

    // 16. backend requires completed protection before generating ID or creating VPN
    @TestCase
    func backendRequiresCompletedProtectionBeforeGeneratingIdOrCreating() {
        let f = OvbFixture()
        let box = fourChainExpectRejected({ => f.tun.create() })
        @Assert(fourChainRejectedWith(box, "not dispatched"))
        @Assert(launchSameEvents(f.log.snapshot(), []))
        @Assert(f.backend.state == OwnedVpnBackendState.Idle)
    }

    // 17. protection promise must settle before create and uses the identical connection
    @TestCase
    func protectionMustSettleBeforeCreateAndUsesIdenticalConnection() {
        let f = OvbFixture()
        let gate = AtomicBool(false)
        f.connection.protectOverride = Some({ =>
            f.log.push("protect")
            launchWaitGate(gate)
        })
        let startBox = FourChainErrBox()
        let startFut = spawn {
            try {
                f.session.start()
                startBox.done = true
            } catch (e: Exception) {
                startBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(f.log, "protect"))
        @Assert(launchSameEvents(f.log.snapshot(), ["prepare", "connection", "protect"]))
        gate.store(true)
        startFut.get()
        @Assert(fourChainSucceeded(startBox))
        let events = f.log.snapshot()
        @Assert(fourChainCount(events, "connection") == 1)
        @Assert(fourChainIndexOf(events, "protect") < fourChainIndexOf(events, "id"))
        let stopBox = fourChainExpectRejected({ => f.session.stop() })
        @Assert(fourChainSucceeded(stopBox))
    }

    // 18. protection rejection never creates or destroys VPN and retains uncertain state
    @TestCase
    func protectionRejectionNeverCreatesOrDestroysAndRetainsUncertain() {
        let f = OvbFixture()
        f.connection.protectOverride = Some({ =>
            f.log.push("protect")
            throw Exception("private")
        })
        let box = fourChainExpectRejected({ => f.session.start() })
        @Assert(fourChainRejectedWith(box, "VPN protection outcome unavailable"))
        @Assert(f.backend.state == OwnedVpnBackendState.Uncertain)
        let events = f.log.snapshot()
        @Assert(fourChainCount(events, "id") == 0)
        @Assert(fourChainCountPrefix(events, "create:") == 0)
        @Assert(fourChainCountPrefix(events, "destroy:") == 0)
        let box2 = fourChainExpectRejected({ => f.backend.prepareProtection({ c => c.protectProcessNet() }) })
        @Assert(fourChainRejectedWith(box2, "unavailable"))
    }

    // 19. cancel during protection does not claim revocation or allow a late VPN create
    @TestCase
    func cancelDuringProtectionDoesNotClaimRevocationOrAllowLateCreate() {
        let f = OvbFixture()
        let gate = AtomicBool(false)
        let protection = ProcessProtection()
        f.connection.protectOverride = Some({ =>
            f.log.push("protect")
            launchWaitGate(gate)
        })
        f.engine.prepareOverride = Some({ =>
            f.backend.prepareProtection({ conn =>
                protection.establish({ => conn.protectProcessNet() })
            })
        })
        let startBox = FourChainErrBox()
        let startFut = spawn {
            try {
                f.session.start()
                startBox.done = true
            } catch (e: Exception) {
                startBox.err = Some(e)
            }
        }
        @Assert(launchWaitEvent(f.log, "protect"))
        f.tun.invalidate()
        protection.close()
        let closeBox = FourChainErrBox()
        let closeFut = spawn {
            try {
                f.session.close()
                closeBox.done = true
            } catch (e: Exception) {
                closeBox.err = Some(e)
            }
        }
        gate.store(true)
        startFut.get()
        @Assert(fourChainRejectedWith(startBox, "protection outcome unavailable"))
        closeFut.get()
        @Assert(fourChainSucceeded(closeBox))
        @Assert(f.backend.state == OwnedVpnBackendState.Uncertain)
        let events = f.log.snapshot()
        @Assert(fourChainCount(events, "id") == 0)
        @Assert(fourChainCountPrefix(events, "create:") == 0)
        @Assert(fourChainCountPrefix(events, "destroy:") == 0)
    }

    // 20. direct session stop closes the process gate while protection is in flight
    @TestCase
    func directSessionStopClosesProcessGateWhileProtectionInFlight() {
        let log = LaunchEventLog()
        let gate = AtomicBool(false)
        let protection = ProcessProtection()
        let creates = FourChainIntBox()
        let closes = FourChainIntBox()
        let conn = OvbTestConnection(log)
        conn.protectOverride = Some({ =>
            log.push("protect")
            launchWaitGate(gate)
        })
        conn.createOverride = Some({ _ =>
            creates.value += 1
            9
        })
        let backend = OwnedVpnBackend({ => conn }, { id => OwnedVpnConfig(id) },
            onInvalidate: Some({ =>
                closes.value += 1
                protection.close()
            }))
        let tun = TunConnection({ => () }, backend)
        let engine = OvbTestEngine(log, backend)
        engine.prepareOverride = Some({ =>
            backend.prepareProtection({ c =>
                protection.establish({ => c.protectProcessNet() })
            })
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
        @Assert(launchWaitEvent(log, "protect"))
        let stopBox = FourChainErrBox()
        let stopFut = spawn {
            try {
                session.stop()
                stopBox.done = true
            } catch (e: Exception) {
                stopBox.err = Some(e)
            }
        }
        @Assert(fourChainWaitUntil({ => closes.value == 1 }))
        @Assert(protection.state == ProtectionState.Closed)
        gate.store(true)
        startFut.get()
        @Assert(fourChainRejectedWith(startBox, "protection outcome unavailable"))
        stopFut.get()
        @Assert(fourChainSucceeded(stopBox))
        @Assert(protection.state == ProtectionState.Closed)
        @Assert(backend.state == OwnedVpnBackendState.Uncertain)
        @Assert(creates.value == 0)
    }
}
