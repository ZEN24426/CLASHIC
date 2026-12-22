package kernel_api

import std.unittest.*
import std.unittest.testmacro.*

@Test
class EpochValidationTests {
    @TestCase
    func acceptsCanonicalForms() {
        @Assert(isValidEpoch("0"))
        @Assert(isValidEpoch("1"))
        @Assert(isValidEpoch("9"))
        @Assert(isValidEpoch("10"))
        @Assert(isValidEpoch("18446744073709551615"))
    }

    @TestCase
    func rejectsMalformed() {
        @Assert(!isValidEpoch(""))
        @Assert(!isValidEpoch("01"))
        @Assert(!isValidEpoch("00"))
        @Assert(!isValidEpoch("abc"))
        @Assert(!isValidEpoch("1a"))
        @Assert(!isValidEpoch("-1"))
        @Assert(!isValidEpoch(" 1"))
        @Assert(!isValidEpoch("1 "))
        @Assert(!isValidEpoch("+1"))
        @Assert(!isValidEpoch("1.0"))
    }

    @TestCase
    func rejectsOutOfRange() {
        // 2^64：越界一位即拒绝
        @Assert(!isValidEpoch("18446744073709551616"))
        @Assert(!isValidEpoch("99999999999999999999"))
        // 21 位一律拒绝
        @Assert(!isValidEpoch("100000000000000000000"))
    }
}

@Test
class StubCoreInfoTests {
    @TestCase
    func launchAdvancesEpochAndLifecycle() {
        let core = StubCoreInfo()
        @Assert(!core.isLaunched())
        let rc = core.launchAtEpoch("/data/home", "secret", "7")
        @Assert(rc, 1)
        @Assert(core.isLaunched())
        @Assert(core.lifecycleEpoch(), "7")
    }

    @TestCase
    func stopCheckedReturnsQuiescenceProofWhenLaunched() {
        let core = StubCoreInfo()
        core.launchAtEpoch("/data/home", "s", "3")
        // 0 是协调停止的熄灭证明——CoreStop 唯一接受的成功码
        @Assert(core.stopChecked("3", 5000), 0)
        @Assert(!core.isLaunched())
    }

    @TestCase
    func stopCheckedFailsWhenNotLaunched() {
        let core = StubCoreInfo()
        var failed = false
        try {
            core.stopChecked("3", 5000)
        } catch (_: KernelUnavailableException) {
            failed = true
        }
        @Assert(failed)
    }

    @TestCase
    func healthRequiresLaunchedCore() {
        let core = StubCoreInfo(healthResult: 1)
        var unavailable = false
        try {
            core.checkHealthAtEpoch("1", 0, 1000)
        } catch (_: KernelUnavailableException) {
            unavailable = true
        }
        @Assert(unavailable)
        core.launchAtEpoch("/h", "s", "1")
        @Assert(core.checkHealthAtEpoch("1", 0, 1000), 1)
    }

    @TestCase
    func healthRejectsInvalidRange() {
        let core = StubCoreInfo()
        core.launchAtEpoch("/h", "s", "1")
        var badGroup = false
        try {
            core.checkHealthAtEpoch("1", 256, 1000)
        } catch (_: KernelUnavailableException) {
            badGroup = true
        }
        @Assert(badGroup)
        var badTimeout = false
        try {
            core.checkHealthAtEpoch("1", 1, 0)
        } catch (_: KernelUnavailableException) {
            badTimeout = true
        }
        @Assert(badTimeout)
    }

    @TestCase
    func invalidEpochThrowsArgumentError() {
        let core = StubCoreInfo()
        var rejected = false
        try {
            core.launchAtEpoch("/h", "s", "01")
        } catch (_: KernelArgumentException) {
            rejected = true
        }
        @Assert(rejected)
        @Assert(!core.isLaunched())
    }

    @TestCase
    func callsAreRecordedForAssertions() {
        let core = StubCoreInfo()
        core.goRuntimeVersion()
        core.launchBundleAtEpoch(Array<UInt8>(1, repeat: 0), Array<BundleResource>(),
            None, None, "2", false)
        @Assert(core.calls.size, 2)
        @Assert(core.calls[0], "goRuntimeVersion")
        @Assert(core.calls[1], "launchBundleAtEpoch")
        @Assert(core.goRuntimeVersion(), "stub-1.0")
    }

    @TestCase
    func nodeRuntimeRejectsUnknownOperation() {
        let core = StubCoreInfo()
        core.launchAtEpoch("/h", "s", "1")
        let reply = core.nodeRuntimeAtEpoch("1", 99, Array<UInt8>(), 0)
        @Assert(reply.isNone())
    }
}

@Test
class StubConfigInspectionTests {
    @TestCase
    func returnsConfiguredInspection() {
        let counts = Array<Int64>(70, { i => if (i == 0) { 3 } else { 0 } })
        let inspection = InspectionResult(7, counts, health: Some(2))
        let stub = StubConfigInspection(inspection: inspection)
        let result = stub.check(Array<UInt8>(4, repeat: 0))
        @Assert(result.code, 7)
        @Assert(result.counts.size, 70)
        @Assert(result.counts[0], 3)
        @Assert(result.health ?? -1, 2)
    }

    @TestCase
    func vaultLockIsExclusiveUntilReleased() {
        let stub = StubConfigInspection()
        @Assert(stub.tryVaultLock("/vault"), 0)
        @Assert(stub.isLocked())
        @Assert(stub.tryVaultLock("/vault"), 1)
        @Assert(stub.releaseVaultLock(), 0)
        @Assert(!stub.isLocked())
        @Assert(stub.tryVaultLock("/vault"), 0)
    }

    @TestCase
    func createVaultTempYieldsDistinctFds() {
        let stub = StubConfigInspection()
        let a = stub.createVaultTemp("/vault", "profile", "tok-a")
        let b = stub.createVaultTemp("/vault", "profile", "tok-b")
        @Assert(a >= 0)
        @Assert(b >= 0)
        @Assert(a != b)
    }

    @TestCase
    func preflightReturnsConfiguredStages() {
        let preflight = StartPreflightResult(stage: 3, dnsForms: 16, topCause: 1024)
        let stub = StubConfigInspection(preflight: preflight)
        let result = stub.startPreflight(Array<UInt8>(1, repeat: 0), true)
        @Assert(result.stage, 3)
        @Assert(result.dnsForms, 16)
        @Assert(result.filterCause, 0)
        @Assert(result.policyCause, 0)
        @Assert(result.topCause, 1024)
    }
}

@Test
class KernelExceptionTests {
    @TestCase
    func carriesStageCodeSeparatelyFromMessage() {
        let e = KernelUnavailableException("resources unavailable", stageCode: 182)
        @Assert(e.stageCode, 182)
        @Assert(e.message.contains("unavailable"))
    }
}
