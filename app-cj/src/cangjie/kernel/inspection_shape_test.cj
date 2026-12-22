package clashic.kernel

import kernel_api.InspectionResult
import std.unittest.*
import std.unittest.testmacro.*

/** 固定一致契约：两个代理、一个 url-test 分组、两条 MATCH 规则、无 provider。
 * 索引对应内核的类别布局。 */
func sampleCounts(): Array<Int64> {
    let c = Array<Int64>(70, repeat: 0)
    c[0] = 2
    c[1] = 1
    c[2] = 2
    c[3] = 1
    c[28] = 1
    c[40] = 2
    return c
}

func makeResult(code: Int64, counts: Array<Int64>, health: Option<Int64>): InspectionResult {
    return InspectionResult(code, counts, health: health)
}

@Test
class InspectionShapeTests {
    @TestCase
    func acceptsIndexOnlyForCompleteResultWithHealthGroup() {
        let value = makeResult(7, sampleCounts(), Some(0))
        @Assert(validInspection(value))
        @Assert(healthGroupOf(value), 0)
    }

    @TestCase
    func acceptsDocumentWithoutHealthGroupAsNoIndex() {
        let c = sampleCounts()
        c[1] = 0
        c[28] = 0
        c[40] = 2
        let value = makeResult(7, c, Some(NO_HEALTH_GROUP))
        @Assert(validInspection(value))
        @Assert(healthGroupOf(value), NO_HEALTH_GROUP)
    }

    @TestCase
    func rejectsIndexTheCoreDidNotReport() {
        // health 缺失（None）即拒绝——与原 TS 语义一致（undefined 拒绝）
        let value = InspectionResult(7, sampleCounts(), health: None)
        @Assert(!validInspection(value))
        @Assert(healthGroupOf(value), NO_HEALTH_GROUP)
    }

    @TestCase
    func rejectsIndexContradictingGroupTypeCounts() {
        let c = sampleCounts()
        c[28] = 0
        let value = makeResult(7, c, Some(0))
        @Assert(!validInspection(value))
        @Assert(healthGroupOf(value), NO_HEALTH_GROUP)
    }

    @TestCase
    func rejectsIndexOutsideAbiRangeOrReportedForAnotherCode() {
        // [7, 256], [7, -2], [3, 0], [4, 1], [0, 0] 全部拒绝
        for (pair in [(7, 256), (7, -2), (3, 0), (4, 1), (0, 0)]) {
            let value = makeResult(pair[0], sampleCounts(), Some(pair[1]))
            @Assert(!validInspection(value))
            @Assert(healthGroupOf(value), NO_HEALTH_GROUP)
        }
    }

    @TestCase
    func keepsSeventyCountStructuralContract() {
        // 69 项：拒绝
        let shortCounts = Array<Int64>(69, repeat: 0)
        @Assert(!validInspection(makeResult(7, shortCounts, Some(-1))))
        // 单项越界（10001）：拒绝
        let outOfRange = sampleCounts()
        outOfRange[0] = 10001
        @Assert(!validInspection(makeResult(7, outOfRange, Some(NO_HEALTH_GROUP))))
        // 和约束破坏：拒绝
        let brokenSum = sampleCounts()
        brokenSum[1] = 3
        @Assert(!validInspection(makeResult(7, brokenSum, Some(NO_HEALTH_GROUP))))
    }

    @TestCase
    func rejectedStructureNeverCarriesIndexEvenWhenPresent() {
        let value = makeResult(3, sampleCounts(), Some(NO_HEALTH_GROUP))
        @Assert(validInspection(value))
        @Assert(healthGroupOf(value), NO_HEALTH_GROUP)
    }
}

@Test
class EpochGuardTests {
    @TestCase
    func stopEpochAcceptsCanonicalU64() {
        @Assert(isValidStopEpoch("0"))
        @Assert(isValidStopEpoch("1"))
        @Assert(isValidStopEpoch("18446744073709551615"))
    }

    @TestCase
    func stopEpochRejectsOverflowAndMalformed() {
        @Assert(!isValidStopEpoch(""))
        @Assert(!isValidStopEpoch("01"))
        @Assert(!isValidStopEpoch("abc"))
        @Assert(!isValidStopEpoch("18446744073709551616"))
        @Assert(!isValidStopEpoch("100000000000000000000"))
    }

    @TestCase
    func healthEpochAllowsTwentyDigitsMax() {
        @Assert(isValidHealthEpoch("0"))
        @Assert(isValidHealthEpoch("1"))
        @Assert(isValidHealthEpoch("99999999999999999999"))
        @Assert(!isValidHealthEpoch("100000000000000000000"))
        @Assert(!isValidHealthEpoch("01"))
        @Assert(!isValidHealthEpoch("1a"))
        @Assert(!isValidHealthEpoch(""))
    }
}
