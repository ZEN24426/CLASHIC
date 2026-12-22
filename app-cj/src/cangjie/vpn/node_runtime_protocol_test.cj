package clashic.vpn

import clashic.kernel.isValidStopEpoch
import std.collection.HashMap
import std.sync.{AtomicBool, AtomicInt64}
import std.unittest.*
import std.unittest.testmacro.*

func repeated(ch: UInt8, count: Int64): String {
    return String.fromUtf8(Array<UInt8>(count, repeat: ch))
}

let NR_SESSION = repeated(0x61, 32)
let NR_ID = repeated(0x62, 32)
let NR_PROFILE = repeated(0x63, 64)

func assertSameDelays(actual: Array<Int64>, expected: Array<Int64>): Bool {
    if (actual.size != expected.size) {
        return false
    }
    for (i in 0..actual.size) {
        if (actual[i] != expected[i]) {
            return false
        }
    }
    return true
}

@Test
class NodeRuntimeProtocolTests {
    @TestCase
    func nodeRequestsCarryExactSessionProfileBoundedIndexAndExpiry() {
        // SELECT + index 0 合法
        let selected = "{\"session\":\"" + NR_SESSION + "\",\"profile\":\"" + NR_PROFILE +
            "\",\"id\":\"" + NR_ID + "\",\"operation\":3,\"index\":0,\"expires\":1000}"
        let parsed = parseNodeRequest(selected)
        @Assert(parsed.isSome())
        let request = parsed.getOrThrow()
        @Assert(request.session, NR_SESSION)
        @Assert(request.profile, NR_PROFILE)
        @Assert(request.id, NR_ID)
        @Assert(request.operation, NODE_SELECT)
        @Assert(request.index, 0)
        @Assert(request.expires, 1000)
        @Assert(serializeNodeRequest(request), selected)
        // index 越界
        @Assert(parseNodeRequest("{\"session\":\"" + NR_SESSION + "\",\"profile\":\"" + NR_PROFILE +
            "\",\"id\":\"" + NR_ID + "\",\"operation\":3,\"index\":1000,\"expires\":1000}").isNone())
        // expires 为负
        @Assert(parseNodeRequest("{\"session\":\"" + NR_SESSION + "\",\"profile\":\"" + NR_PROFILE +
            "\",\"id\":\"" + NR_ID + "\",\"operation\":3,\"index\":0,\"expires\":-1}").isNone())
        // 多余键（节点名不得进进程边界）
        @Assert(parseNodeRequest("{\"session\":\"" + NR_SESSION + "\",\"profile\":\"" + NR_PROFILE +
            "\",\"id\":\"" + NR_ID + "\",\"operation\":3,\"index\":0,\"expires\":1000,\"nodeName\":\"private\"}").isNone())
        // AUTOMATIC + index -1 合法
        let automatic = parseNodeRequest("{\"session\":\"" + NR_SESSION + "\",\"profile\":\"" + NR_PROFILE +
            "\",\"id\":\"" + NR_ID + "\",\"operation\":4,\"index\":-1,\"expires\":1000}")
        @Assert(automatic.isSome())
        @Assert(automatic.getOrThrow().operation, NODE_AUTOMATIC)
        @Assert(automatic.getOrThrow().index, -1)
    }

    @TestCase
    func extensionConvertsCoreTelemetryToIndexOnlyRecordInProfileOrder() {
        let native = "{\"effective\":\"节点乙\",\"manual\":\"节点乙\",\"nodes\":[" +
            "{\"name\":\"节点乙\",\"status\":\"measured\",\"delayMs\":93,\"selectable\":true}," +
            "{\"name\":\"节点丁\",\"status\":\"unreachable\",\"delayMs\":0,\"selectable\":false}," +
            "{\"name\":\"节点甲\",\"status\":\"disabled\",\"delayMs\":0,\"selectable\":true}]}"
        let names = ["节点甲", "节点乙", "节点丙", "节点丁"]
        let rosterOpt = indexNativeNodeRoster(names)
        @Assert(rosterOpt.isSome())
        let roster = rosterOpt.getOrThrow()
        let telemetry = parseNativeNodeSnapshot(native, roster)
        @Assert(telemetry.isSome())
        let snapshot = telemetry.getOrThrow()
        @Assert(snapshot.effective, 1)
        @Assert(snapshot.manual, 1)
        @Assert(assertSameDelays(snapshot.delays, [NODE_DISABLED, 93, NODE_UNTESTED, NODE_UNREACHABLE]))
        @Assert(snapshot.selectable, "0100")
        @Assert(snapshot.startupPending.isNone())
        // 状态日志不含节点名
        let status = NodeStatus(NR_SESSION, NR_PROFILE, NR_ID, 1, snapshot.effective, snapshot.manual,
            snapshot.delays, snapshot.selectable, snapshot.startupPending)
        let journalText = serializeNodeStatus(status)
        @Assert(!journalText.contains("节点"))
        let reparsed = parseNodeStatus(journalText)
        @Assert(reparsed.isSome())
        let round = reparsed.getOrThrow()
        @Assert(round.session, NR_SESSION)
        @Assert(round.profile, NR_PROFILE)
        @Assert(round.request, NR_ID)
        @Assert(round.result, 1)
        @Assert(round.effective, 1)
        @Assert(round.manual, 1)
        @Assert(assertSameDelays(round.delays, snapshot.delays))
        @Assert(round.selectable, "0100")
        // 花名册重名 → None
        @Assert(indexNativeNodeRoster(["节点甲", "节点甲"]).isNone())
        // 花名册不匹配 → None
        let otherRoster = indexNativeNodeRoster(["其他配置"]).getOrThrow()
        @Assert(parseNativeNodeSnapshot(native, otherRoster).isNone())
        // 原生应答节点重复 → None
        let duplicated = "{\"effective\":\"节点乙\",\"manual\":\"节点乙\",\"nodes\":[" +
            "{\"name\":\"节点乙\",\"status\":\"measured\",\"delayMs\":93,\"selectable\":true}," +
            "{\"name\":\"节点乙\",\"status\":\"measured\",\"delayMs\":94,\"selectable\":true}]}"
        @Assert(parseNativeNodeSnapshot(duplicated, roster).isNone())
        // effective 越界 → None
        @Assert(parseNodeStatus("{\"session\":\"" + NR_SESSION + "\",\"profile\":\"" + NR_PROFILE +
            "\",\"request\":\"" + NR_ID + "\",\"result\":1,\"effective\":5,\"manual\":1," +
            "\"delays\":[-3,93,-1,-2],\"selectable\":\"0100\"}").isNone())
    }

    @TestCase
    func maximumPositiveLatencySnapshotFitsPrivateJournalBound() {
        let maxDelays = Array<Int64>(1000, repeat: NODE_DELAY_MAX_MS)
        let text = "{\"session\":\"" + NR_SESSION + "\",\"profile\":\"" + NR_PROFILE +
            "\",\"request\":\"" + NR_ID + "\",\"result\":1,\"effective\":999,\"manual\":999," +
            "\"delays\":[" + delaysText(maxDelays) + "],\"selectable\":\"" + repeated(0x31, 1000) + "\"}"
        let parsed = parseNodeStatus(text)
        @Assert(parsed.isSome())
        @Assert(parsed.getOrThrow().delays.size, 1000)
    }

    @TestCase
    func batchUsesNoNodeIndexAndPublishesRequestScopedRunningStatus() {
        let request = "{\"session\":\"" + NR_SESSION + "\",\"profile\":\"" + NR_PROFILE +
            "\",\"id\":\"" + NR_ID + "\",\"operation\":5,\"index\":-1,\"expires\":1000}"
        let parsed = parseNodeRequest(request)
        @Assert(parsed.isSome())
        @Assert(parsed.getOrThrow().operation, NODE_PROBE_ALL)
        @Assert(parseNodeRequest("{\"session\":\"" + NR_SESSION + "\",\"profile\":\"" + NR_PROFILE +
            "\",\"id\":\"" + NR_ID + "\",\"operation\":5,\"index\":0,\"expires\":1000}").isNone())
        let running = "{\"session\":\"" + NR_SESSION + "\",\"profile\":\"" + NR_PROFILE +
            "\",\"request\":\"" + NR_ID + "\",\"result\":3,\"effective\":0,\"manual\":-1," +
            "\"delays\":[93],\"selectable\":\"1\"}"
        let runningParsed = parseNodeStatus(running)
        @Assert(runningParsed.isSome())
        @Assert(runningParsed.getOrThrow().result, 3)
        // 空请求必须对应 result 0
        @Assert(parseNodeStatus("{\"session\":\"" + NR_SESSION + "\",\"profile\":\"" + NR_PROFILE +
            "\",\"request\":\"\",\"result\":3,\"effective\":0,\"manual\":-1," +
            "\"delays\":[93],\"selectable\":\"1\"}").isNone())
    }

    @TestCase
    func startupReadinessPreservesUntestedNodesAndExposesBoundedFlag() {
        let native = "{\"effective\":\"ready\",\"manual\":\"\",\"startupPending\":true," +
            "\"nodes\":[{\"name\":\"ready\",\"status\":\"measured\",\"delayMs\":38,\"selectable\":true}]}"
        let roster = indexNativeNodeRoster(["ready", "later"]).getOrThrow()
        let telemetry = parseNativeNodeSnapshot(native, roster)
        @Assert(telemetry.isSome())
        let snapshot = telemetry.getOrThrow()
        @Assert(snapshot.effective, 0)
        @Assert(snapshot.manual, -1)
        @Assert(assertSameDelays(snapshot.delays, [38, NODE_UNTESTED]))
        @Assert(snapshot.selectable, "10")
        @Assert(snapshot.startupPending, Some(true))
        let journal = "{\"session\":\"" + NR_SESSION + "\",\"profile\":\"" + NR_PROFILE +
            "\",\"request\":\"\",\"result\":0,\"effective\":0,\"manual\":-1," +
            "\"delays\":[38,-1],\"selectable\":\"10\",\"startupPending\":true}"
        let journalParsed = parseNodeStatus(journal)
        @Assert(journalParsed.isSome())
        @Assert(journalParsed.getOrThrow().startupPending, Some(true))
        // startupPending 类型错
        @Assert(parseNodeStatus("{\"session\":\"" + NR_SESSION + "\",\"profile\":\"" + NR_PROFILE +
            "\",\"request\":\"\",\"result\":0,\"effective\":0,\"manual\":-1," +
            "\"delays\":[38,-1],\"selectable\":\"10\",\"startupPending\":\"yes\"}").isNone())
        // 外来键
        @Assert(parseNodeStatus("{\"session\":\"" + NR_SESSION + "\",\"profile\":\"" + NR_PROFILE +
            "\",\"request\":\"\",\"result\":0,\"effective\":0,\"manual\":-1," +
            "\"delays\":[38,-1],\"selectable\":\"10\",\"startupPending\":true,\"foreign\":true}").isNone())
        // 原生 startupPending 为 null → 拒绝
        @Assert(parseNativeNodeSnapshot(
            "{\"effective\":\"ready\",\"manual\":\"\",\"startupPending\":null," +
            "\"nodes\":[{\"name\":\"ready\",\"status\":\"measured\",\"delayMs\":38,\"selectable\":true}]}",
            roster).isNone())
    }

    @TestCase
    func telemetryEqualityIgnoresAcknowledgementsAndRetainsReadings() {
        let initial = NodeStatus(NR_SESSION, NR_PROFILE, "", 0, 0, -1, [38, 0, -2], "110", None)
        let ack = NodeStatus(NR_SESSION, NR_PROFILE, NR_ID, 3, 0, -1, [38, 0, -2], "110", Some(false))
        @Assert(sameNodeTelemetry(snapshotOf(initial), snapshotOf(ack)))
        @Assert(sameNodeReadings(snapshotOf(initial), NodeSnapshot(1, 1, [38, 0, -2], "110", Some(true))))
        @Assert(!sameNodeReadings(snapshotOf(initial), NodeSnapshot(0, -1, [38, 0, -2], "100", None)))
        @Assert(!sameNodeReadings(snapshotOf(initial), NodeSnapshot(0, -1, [0, 38, -2], "110", None)))
        @Assert(!sameNodeTelemetry(snapshotOf(initial), NodeSnapshot(1, -1, [38, 0, -2], "110", None)))
        @Assert(!sameNodeTelemetry(snapshotOf(initial), NodeSnapshot(0, 0, [38, 0, -2], "110", None)))
        @Assert(!sameNodeTelemetry(snapshotOf(initial), NodeSnapshot(0, -1, [38, 0, -2], "110", Some(true))))
        @Assert(!sameNodeTelemetry(snapshotOf(initial), NodeSnapshot(0, -1, [38, 0, -2], "100", None)))
        @Assert(!sameNodeTelemetry(snapshotOf(initial), NodeSnapshot(0, -1, [0, 38, -2], "110", None)))
        @Assert(!sameNodeTelemetry(snapshotOf(initial), NodeSnapshot(0, -1, [38, 0, -1], "110", None)))
        @Assert(!sameNodeTelemetry(snapshotOf(initial), NodeSnapshot(0, -1, [38, 0], "110", None)))
    }
}

func snapshotOf(status: NodeStatus): NodeSnapshot {
    return NodeSnapshot(status.effective, status.manual, status.delays, status.selectable, status.startupPending)
}

func delaysText(delays: Array<Int64>): String {
    var text = ""
    for (i in 0..delays.size) {
        if (i > 0) {
            text += ","
        }
        text += "${delays[i]}"
    }
    return text
}

@Test
class CoreStopTests {
    @TestCase
    func epochIsCanonicalUint64() {
        for (value in ["0", "1", "9007199254740993", "18446744073709551615"]) {
            @Assert(isValidStopEpoch(value))
        }
        for (value in ["", "00", "-1", "+1", " 1", "1e1", "18446744073709551616"]) {
            @Assert(!isValidStopEpoch(value))
        }
    }

    @TestCase
    func constructorRejectsInvalidEpochAndTimeout() {
        var threwEpoch = false
        try {
            CoreStop("1x", 100) { _, _ => 0 }
        } catch (_) {
            threwEpoch = true
        }
        @Assert(threwEpoch)
        var threwTimeout = false
        try {
            CoreStop("1", 0) { _, _ => 0 }
        } catch (_) {
            threwTimeout = true
        }
        @Assert(threwTimeout)
    }

    @TestCase
    func nonzeroStatusesRemainUnverified() {
        for (code in [1, 2, 3, 4, 5, 6, 7, -1]) {
            let core = CoreStop("5", 100) { _, _ => code }
            var threw = false
            try {
                core.stop()
            } catch (_) {
                threw = true
            }
            @Assert(threw)
            @Assert(core.state == CoreStopState.Unverified)
        }
    }

    @TestCase
    func nativeFailureRemainsUnverifiedAndRetrySucceeds() {
        // 连续两次失败（非零码、回调抛异常）后第三次成功
        let calls = AtomicInt64(0)
        let core = CoreStop("4", 50) { _, _ =>
            let n = calls.fetchAdd(1) + 1
            if (n == 1) {
                return 2
            }
            if (n == 2) {
                throw Exception("native")
            }
            return 0
        }
        var threw1 = false
        try {
            core.stop()
        } catch (_) {
            threw1 = true
        }
        @Assert(threw1)
        @Assert(core.state == CoreStopState.Unverified)
        var threw2 = false
        try {
            core.stop()
        } catch (_) {
            threw2 = true
        }
        @Assert(threw2)
        @Assert(core.state == CoreStopState.Unverified)
        core.stop()
        @Assert(core.state == CoreStopState.Ready)
        @Assert(calls.load(), 3)
    }

    @TestCase
    func invokeReceivesEpochAndTimeout() {
        let seenEpoch = AtomicBool(false)
        let seenTimeout = AtomicBool(false)
        let core = CoreStop("9007199254740993", 50) { epoch, timeout =>
            seenEpoch.store(epoch == "9007199254740993")
            seenTimeout.store(timeout == 50)
            return 0
        }
        core.stop()
        @Assert(seenEpoch.load())
        @Assert(seenTimeout.load())
        @Assert(core.state == CoreStopState.Ready)
    }

    @TestCase
    func pendingCallsCoalesceAndVerifiedResultCompletesBothCallers() {
        let calls = AtomicInt64(0)
        let release = AtomicBool(false)
        let firstOk = AtomicBool(false)
        let secondOk = AtomicBool(false)
        let core = CoreStop("9007199254740993", 50) { _, _ =>
            calls.fetchAdd(1)
            while (!release.load()) {
                sleep(Duration.millisecond)
            }
            return 0
        }
        let first = spawn {
            try {
                core.stop()
                firstOk.store(true)
            } catch (_) {
                firstOk.store(false)
            }
        }
        // 等待在途状态发布
        var spins: Int64 = 0
        while (core.state != CoreStopState.Waiting && spins < 20000) {
            sleep(Duration.millisecond)
            spins += 1
        }
        @Assert(core.state == CoreStopState.Waiting)
        let second = spawn {
            try {
                core.stop()
                secondOk.store(true)
            } catch (_) {
                secondOk.store(false)
            }
        }
        sleep(Duration.millisecond * 20)
        release.store(true)
        first.get()
        second.get()
        @Assert(firstOk.load())
        @Assert(secondOk.load())
        @Assert(core.state == CoreStopState.Ready)
        @Assert(calls.load(), 1)
    }
}
