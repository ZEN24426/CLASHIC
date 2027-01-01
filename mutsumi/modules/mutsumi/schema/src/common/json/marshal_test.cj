package mutsumi_schema.common.json

import std.collection.{ArrayList, HashMap, HashSet}
import std.unittest.*
import std.unittest.testmacro.{Test, TestCase, Assert}

class SampleSerializable <: JsonSerializable {
    private let name: String
    private let count: Int64
    private let emptyTag: String

    init(name: String, count: Int64, emptyTag: String) {
        this.name = name
        this.count = count
        this.emptyTag = emptyTag
    }

    public func WriteJson(sb: StringBuilder, escapeHTML: Bool): Unit {
        sb.append("{\"name\":")
        WriteEscapedString(sb, name, escapeHTML)
        sb.append(",\"count\":${count}")
        if (!IsJSONEmpty(emptyTag)) {
            sb.append(",\"tag\":")
            WriteEscapedString(sb, emptyTag, escapeHTML)
        }
        sb.append("}")
    }
}

class FakeOpt <: OptionalJsonValue {
    private let inner: Option<Any>

    init(inner: Option<Any>) {
        this.inner = inner
    }

    public func OptionalJsonItem(): Option<Any> {
        return inner
    }
}

@Test
class MarshalExplicitTests {
    @TestCase
    func testHtmlEscapeKeyOrderAndSerializable() {
        // HTML 字符默认转义；NoEscapeHTML 不转义 <>&，但仍转义控制字符与 U+2028。
        let raw = "<b>&\"\\</b>\u{2028}"
        @Assert(Marshal(raw) == "\"\\u003cb\\u003e\\u0026\\\"\\\\\\u003c/b\\u003e\\u2028\"")
        @Assert(MarshalNoEscapeHTML(raw) == "\"<b>&\\\"\\\\</b>\\u2028\"")

        let m = HashMap<String, Any>()
        m.add("z", Int64(1))
        m.add("<k>", Int64(2))
        m.add("a", "x<y")
        @Assert(Marshal(m) == "{\"<k>\":2,\"a\":\"x\\u003cy\",\"z\":1}"
            .replace("<k>", "\\u003ck\\u003e"))
        @Assert(MarshalNoEscapeHTML(m) == "{\"<k>\":2,\"a\":\"x<y\",\"z\":1}")

        let item = SampleSerializable("<v>", 7, "")
        @Assert(Marshal(item) == "{\"name\":\"\\u003cv\\u003e\",\"count\":7}")
        let arr = ArrayList<SampleSerializable>()
        arr.add(item)
        arr.add(SampleSerializable("b", 2, "T"))
        @Assert(MarshalList(arr) == "[{\"name\":\"\\u003cv\\u003e\",\"count\":7},{\"name\":\"b\",\"count\":2,\"tag\":\"T\"}]")
    }

    @TestCase
    func testOptionalBridgeCollectionsAndFloat() {
        let unset: OptionalJsonValue = FakeOpt(None)
        let someV: OptionalJsonValue = FakeOpt(Some("ok"))
        @Assert(Marshal(unset) == "null")
        @Assert(Marshal(someV) == "\"ok\"")

        let sArr = ArrayList<String>()
        sArr.add("a")
        sArr.add("<b>")
        @Assert(Marshal(sArr) == "[\"a\",\"\\u003cb\\u003e\"]")

        let typed = ArrayList<HashMap<String, Any>>()
        let row = HashMap<String, Any>()
        row.add("id", UInt16(9))
        row.add("raw", RawJson("[1,2]"))
        row.add("null", Null)
        typed.add(row)
        @Assert(Marshal(typed) == "[{\"id\":9,\"null\":null,\"raw\":[1,2]}]")

        let u16m = HashMap<String, UInt16>()
        u16m.add("b", UInt16(2))
        u16m.add("a", UInt16(1))
        @Assert(Marshal(u16m) == "{\"a\":1,\"b\":2}")
        let sm = HashMap<String, String>()
        sm.add("k", "v")
        @Assert(MarshalMap(sm) == "{\"k\":\"v\"}")

        let strArr = ["x", "y"]
        @Assert(Marshal(strArr) == "[\"x\",\"y\"]")
        let hs = HashSet<String>()
        hs.add("p")
        hs.add("q")
        @Assert(Marshal(hs) == "[\"p\",\"q\"]")

        @Assert(Marshal(Float64(1.0)) == "1")
        @Assert(Marshal(-0.0) == "-0")
        @Assert(Marshal(Float32(1.5)) == "1.5")
        var nanThrew = false
        try {
            let _ = Marshal(Float64.NaN)
        } catch (_: IllegalArgumentException) {
            nanThrew = true
        }
        @Assert(nanThrew)

        @Assert(IsJSONEmpty(""))
        @Assert(!IsJSONEmpty("x"))
        @Assert(IsJSONEmpty(Int64(0)))
        @Assert(!IsJSONEmpty(Int64(1)))
        @Assert(IsJSONEmpty(unset))
        @Assert(!IsJSONEmpty(someV))

        let jm = JsonMapping()
        jm.Put("type", "Direct")
        jm.Put("history", ArrayList<Any>())
        jm.Put("type", "Reject")
        let sb = StringBuilder()
        jm.WriteTo(sb)
        @Assert(sb.toString() == "{\"history\":[],\"type\":\"Reject\"}")
        @Assert(String.fromUtf8(jm.Bytes()) == sb.toString())

        // Parse → Marshal 往返保持动态树结构等价（键排序规范化）。
        let roundTrip = Parse("{\"b\":[1,true,null],\"a\":\"s\"}")
        @Assert(Marshal(roundTrip) == "{\"a\":\"s\",\"b\":[1,true,null]}")
    }
}
