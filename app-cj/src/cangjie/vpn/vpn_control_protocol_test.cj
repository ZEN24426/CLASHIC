package clashic.vpn

import std.unittest.*
import std.unittest.testmacro.*

@Test
class JsonCoreTests {
    @TestCase
    func parsesAndSerializesCanonicalForms() {
        @Assert(jsonSerialize(JNull), "null")
        @Assert(jsonSerialize(JBool(true)), "true")
        @Assert(jsonSerialize(JBool(false)), "false")
        @Assert(jsonSerialize(JNum(5000.0)), "5000")
        @Assert(jsonSerialize(JNum(0.0)), "0")
        @Assert(jsonSerialize(JStr("abc")), "\"abc\"")
        @Assert(jsonSerialize(JArr([JNum(1.0), JNum(2.0)])), "[1,2]")
        @Assert(jsonSerialize(JObj([("k", JStr("v"))])), "{\"k\":\"v\"}")
    }

    @TestCase
    func escapesControlCharsAndQuotes() {
        @Assert(jsonSerialize(JStr("a\"b")), "\"a\\\"b\"")
        @Assert(jsonSerialize(JStr("a\\b")), "\"a\\\\b\"")
        @Assert(jsonSerialize(JStr("a\nb")), "\"a\\nb\"")
        @Assert(jsonSerialize(JStr("a\tb")), "\"a\\tb\"")
        @Assert(jsonSerialize(JStr("a\rb")), "\"a\\rb\"")
        // 非转义斜杠
        @Assert(jsonSerialize(JStr("a/b")), "\"a/b\"")
        // 控制字符 \u00XX
        @Assert(jsonSerialize(JStr("a\u{1}b")), "\"a\\u0001b\"")
    }

    @TestCase
    func parsesEscapesAndUnicode() {
        match (jsonParse("\"a\\nb\\u00e9中\"")) {
            case Some(JStr(s)) => @Assert(s, "a\nbé中")
            case _ => @Assert(false)
        }
        // 代理对
        match (jsonParse("\"\\ud83d\\ude00\"")) {
            case Some(JStr(s)) => @Assert(s, "\u{1F600}")
            case _ => @Assert(false)
        }
        // 孤立高代理：拒绝
        @Assert(jsonParse("\"\\ud83d\"").isNone())
    }

    @TestCase
    func roundTripsThroughParseAndSerialize() {
        let cases = ["null", "true", "false", "0", "5000", "[1,2,3]",
            "{\"version\":2,\"id\":\"x\"}", "{\"a\":{\"b\":[true,null]}}"]
        for (text in cases) {
            match (jsonParse(text)) {
                case Some(v) => @Assert(jsonSerialize(v), text)
                case None => @Assert(false)
            }
        }
    }

    @TestCase
    func rejectsMalformedDocuments() {
        @Assert(jsonParse("").isNone())
        @Assert(jsonParse("{").isNone())
        @Assert(jsonParse("[1,]").isNone())
        @Assert(jsonParse("{\"a\":}").isNone())
        @Assert(jsonParse("01").isNone())
        @Assert(jsonParse("1.").isNone())
        @Assert(jsonParse(".5").isNone())
        @Assert(jsonParse("+1").isNone())
        @Assert(jsonParse("\"unterminated").isNone())
        @Assert(jsonParse("nulls").isNone())
        @Assert(jsonParse("1 trailing").isNone())
        @Assert(jsonParse("nul").isNone())
    }

    @TestCase
    func jsonGetFindsKeysInObjects() {
        let v = jsonParse("{\"k\":42,\"nested\":{\"deep\":true}}").getOrThrow()
        match (jsonGet(v, "k")) {
            case Some(JNum(n)) => @Assert(n, 42.0)
            case _ => @Assert(false)
        }
        let nested = jsonGet(v, "nested").getOrThrow()
        match (jsonGet(nested, "deep")) {
            case Some(JBool(b)) => @Assert(b)
            case _ => @Assert(false)
        }
        @Assert(jsonGet(v, "missing").isNone())
    }
}

let TEST_ID = "1234567890abcdef1234567890abcdef"

func canonicalCommandText(): String {
    return "{\"version\":2,\"id\":\"" + TEST_ID +
        "\",\"action\":\"start\",\"groupIndex\":1,\"timeoutMs\":1000,\"listenerConsent\":false}"
}

func canonicalLegacyText(): String {
    return "{\"version\":1,\"id\":\"" + TEST_ID +
        "\",\"action\":\"start\",\"groupIndex\":1,\"timeoutMs\":1000}"
}

func assertCommand(command: VpnControlCommand, action: VpnAction, listenerConsent: Bool): Unit {
    @Assert(command.id, TEST_ID)
    @Assert(command.action == action)
    @Assert(command.groupIndex, 1)
    @Assert(command.timeoutMs, 1000)
    @Assert(command.listenerConsent, listenerConsent)
}

@Test
class VpnControlProtocolTests {
    @TestCase
    func acceptsCanonicalCommand() {
        match (parseVpnCommand(canonicalCommandText())) {
            case Some(command) => assertCommand(command, VpnAction.Start, false)
            case None => @Assert(false)
        }
    }

    @TestCase
    func rejectsDuplicateKeys() {
        let duplicated = canonicalCommandText().replace("\"version\":2,", "\"version\":2,\"version\":2,")
        @Assert(parseVpnCommand(duplicated).isNone())
    }

    @TestCase
    func rejectsAlternateOrdering() {
        // 键序不同 → 规范化往返失败
        let reordered = "{\"id\":\"" + TEST_ID +
            "\",\"version\":1,\"action\":\"start\",\"groupIndex\":1,\"timeoutMs\":1000}"
        @Assert(parseVpnCommand(reordered).isNone())
    }

    @TestCase
    func parsesCanonicalStatus() {
        let text = "{\"version\":1,\"id\":\"" + TEST_ID + "\",\"phase\":\"active\"}"
        let parsed = parseVpnStatus(text)
        @Assert(parsed.isSome())
        let status = parsed.getOrThrow()
        @Assert(status.id, TEST_ID)
        @Assert(status.phase == VpnControlPhase.Active)
        @Assert(serializeVpnStatus(status), text)
        @Assert(parseVpnStatus("{\"version\":1,\"id\":\"" + TEST_ID + "\",\"phase\":\"not-real\"}").isNone())
    }

    @TestCase
    func legacyJournalIsReadAsExplicitFalse() {
        match (parseVpnCommand(canonicalLegacyText())) {
            case Some(command) => assertCommand(command, VpnAction.Start, false)
            case None => @Assert(false)
        }
        // 旧日志里的重复键：拒绝
        let duplicated = canonicalLegacyText().replace("\"version\":1,", "\"version\":1,\"version\":1,")
        @Assert(parseVpnCommand(duplicated).isNone())
        // 旧日志里多出监听字段：拒绝
        let withConsent = "{\"version\":1,\"id\":\"" + TEST_ID +
            "\",\"action\":\"start\",\"groupIndex\":1,\"timeoutMs\":1000,\"listenerConsent\":true}"
        @Assert(parseVpnCommand(withConsent).isNone())
        // 监听字段类型错（字符串 'true'）：拒绝
        let wrongType = "{\"version\":2,\"id\":\"" + TEST_ID +
            "\",\"action\":\"start\",\"groupIndex\":1,\"timeoutMs\":1000,\"listenerConsent\":\"true\"}"
        @Assert(parseVpnCommand(wrongType).isNone())
    }

    @TestCase
    func serializeIsCanonicalRoundTrip() {
        let command = parseVpnCommand(canonicalCommandText()).getOrThrow()
        @Assert(serializeVpnCommand(command), canonicalCommandText())
    }

    @TestCase
    func requestIdMustBe32LowercaseHex() {
        @Assert(validVpnRequestId(TEST_ID))
        @Assert(!validVpnRequestId(""))
        @Assert(!validVpnRequestId(TEST_ID + "a"))
        @Assert(!validVpnRequestId("1234567890abcdef1234567890abcde"))
        @Assert(!validVpnRequestId("1234567890ABCDEF1234567890ABCDEF"))
        @Assert(!validVpnRequestId("1234567890abcdef1234567890abcdeg"))
    }

    @TestCase
    func boundsRejectOutOfRangeValues() {
        // groupIndex 越界
        let badGroup = "{\"version\":2,\"id\":\"" + TEST_ID +
            "\",\"action\":\"start\",\"groupIndex\":256,\"timeoutMs\":1000,\"listenerConsent\":false}"
        @Assert(parseVpnCommand(badGroup).isNone())
        // timeoutMs 为 0
        let badTimeout = "{\"version\":2,\"id\":\"" + TEST_ID +
            "\",\"action\":\"start\",\"groupIndex\":1,\"timeoutMs\":0,\"listenerConsent\":false}"
        @Assert(parseVpnCommand(badTimeout).isNone())
        // 整数位出现小数
        let fractional = "{\"version\":2,\"id\":\"" + TEST_ID +
            "\",\"action\":\"start\",\"groupIndex\":1.5,\"timeoutMs\":1000,\"listenerConsent\":false}"
        @Assert(parseVpnCommand(fractional).isNone())
        // 未知动作
        let badAction = "{\"version\":2,\"id\":\"" + TEST_ID +
            "\",\"action\":\"pause\",\"groupIndex\":1,\"timeoutMs\":1000,\"listenerConsent\":false}"
        @Assert(parseVpnCommand(badAction).isNone())
        // 空串与超长
        @Assert(parseVpnCommand("").isNone())
        @Assert(parseVpnStatus("").isNone())
    }
}
