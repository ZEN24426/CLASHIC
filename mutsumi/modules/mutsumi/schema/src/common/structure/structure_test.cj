package mutsumi_schema.common.structure

import std.collection.{ArrayList, HashMap, HashSet}
import std.unittest.*
import std.unittest.testmacro.{Test, TestCase, Assert}
import mutsumi_schema.common.json
import mutsumi_contract.RuleProviderSpec

class DepthTestNode <: StructureDecodable {
    public var Child: OptVal<DepthTestNode> = OptVal<DepthTestNode>()

    public func DecodeStructure(data: HashMap<String, Any>, dec: Decoder): Unit {
        dec.DecodeFields(data, [
            Field("child", "Child",
                OptField<DepthTestNode>({ _: String, v: Any, d: Decoder =>
                    let sub = DepthTestNode()
                    sub.DecodeStructure(d.AsMap(v), d)
                    return sub
                }),
                { value: Any => this.Child = (value as OptVal<DepthTestNode>).getOrThrow() })
        ], name: "node")
    }
}

func decodeDepthRoot(text: String): DepthTestNode {
    return Unmarshal<DepthTestNode>(text, { v: Any, d: Decoder =>
        let node = DepthTestNode()
        d.Decode(v, node)
        return node
    })
}

func depthTestJson(levels: Int64): String {
    var s = "{}"
    var i: Int64 = 0
    while (i < levels) {
        s = "{\"child\":${s}}"
        i += 1
    }
    return s
}

// ===== rematch 配置镜像（tag 与 outbound/rematch.cj + BasicOption 一致） =====

class BasicMirror {
    public var TFO: Bool = false
    public var Interface: String = ""
    public var RoutingMark: Int64 = 0
    public var ProviderName: String = "untouched"
}

func basicRules(b: BasicMirror): Array<FieldRule> {
    return [
        Field("tfo,omitempty", "TFO", BoolField(), { v: Any => b.TFO = (v as Bool).getOrThrow() }),
        Field("interface-name,omitempty", "Interface", StrField(),
            { v: Any => b.Interface = (v as String).getOrThrow() }),
        Field("routing-mark,omitempty", "RoutingMark", Int64Field(),
            { v: Any => b.RoutingMark = (v as Int64).getOrThrow() }),
        Field("-", "ProviderName", StrField(),
            { v: Any => b.ProviderName = (v as String).getOrThrow() })
    ]
}

class RematchMirror <: StructureDecodable {
    public var Basic: BasicMirror = BasicMirror()
    public var Name: String = ""
    public var TargetRematchName: OptVal<String> = OptVal<String>()
    public var TargetSubRule: OptVal<String> = OptVal<String>()
    public var Extra: HashMap<String, Any> = HashMap<String, Any>()

    public func fieldRules(): Array<FieldRule> {
        return [
            SquashField(basicRules(Basic)),
            Field("name", "Name", StrField(), { v: Any => Name = (v as String).getOrThrow() }),
            Field("target-rematch-name,omitempty", "TargetRematchName",
                OptField<String>({ n: String, d: Any, dec: Decoder => return dec.DecodeString(n, d) }),
                { v: Any => TargetRematchName = (v as OptVal<String>).getOrThrow() }),
            Field("target-sub-rule,omitempty", "TargetSubRule",
                OptField<String>({ n: String, d: Any, dec: Decoder => return dec.DecodeString(n, d) }),
                { v: Any => TargetSubRule = (v as OptVal<String>).getOrThrow() }),
            RemainField("remain", "Extra", AnyMapField(),
                { v: Any => Extra = (v as HashMap<String, Any>).getOrThrow() })
        ]
    }

    public func DecodeStructure(data: HashMap<String, Any>, dec: Decoder): Unit {
        dec.DecodeFields(data, fieldRules(), name: "rematch")
    }
}

// ===== inbound/config 镜像（tag 与 listener/config/anytls.cj 一致） =====

class AnyTLSMirror <: StructureDecodable {
    public var Enable: Bool = false
    public var Listen: String = ""
    public var Users: HashMap<String, String> = HashMap<String, String>()
    public var PrivateKey: String = ""
    public var AllowInsecure: Bool = false
    public var PaddingScheme: String = ""
    public var Note: OptVal<String> = OptVal<String>()
    public var Alpn: ArrayList<String> = ArrayList<String>()

    public func DecodeStructure(data: HashMap<String, Any>, dec: Decoder): Unit {
        dec.DecodeFields(data, [
            Field("enable", "Enable", BoolField(), { v: Any => Enable = (v as Bool).getOrThrow() }),
            Field("listen", "Listen", StrField(), { v: Any => Listen = (v as String).getOrThrow() }),
            Field("users,omitempty", "Users",
                MapField<String>({ n: String, d: Any, dec: Decoder => return dec.DecodeString(n, d) }),
                { v: Any => Users = (v as HashMap<String, String>).getOrThrow() }),
            Field("private-key,omitempty", "PrivateKey", StrField(),
                { v: Any => PrivateKey = (v as String).getOrThrow() }),
            Field("allow-insecure,omitempty", "AllowInsecure", BoolField(),
                { v: Any => AllowInsecure = (v as Bool).getOrThrow() }),
            Field("padding-scheme,omitempty", "PaddingScheme", StrField(),
                { v: Any => PaddingScheme = (v as String).getOrThrow() }),
            Field("note,omitempty", "Note",
                OptField<String>({ n: String, d: Any, dec: Decoder => return dec.DecodeString(n, d) }),
                { v: Any => Note = (v as OptVal<String>).getOrThrow() }),
            Field("alpn,omitempty", "Alpn",
                ListField<String>({ n: String, d: Any, dec: Decoder => return dec.DecodeString(n, d) }),
                { v: Any => Alpn = (v as ArrayList<String>).getOrThrow() })
        ], name: "anytls")
    }
}

func mapOf(pairs: Array<(String, Any)>): HashMap<String, Any> {
    let m = HashMap<String, Any>()
    for ((k, v) in pairs) {
        m.add(k, v)
    }
    return m
}

@Test
class SchemaDepthTests {
    @TestCase
    func recursiveDecodeRejectsExcessiveNestingAndRecovers() {
        let shallow = decodeDepthRoot(depthTestJson(2))
        @Assert(shallow.Child.isSet())
        let next = shallow.Child.get()
        @Assert(next.Child.isSet())

        let sharedDec = NewDecoder(DecodeOption(JSONMode: true))
        var threw = false
        try {
            let bad = json.Parse(depthTestJson(80))
            let node = DepthTestNode()
            sharedDec.Decode(bad, node)
        } catch (e: Exception) {
            threw = true
            @Assert(e.message.contains("decode nesting too deep"))
        }
        @Assert(threw)

        // 同一 Decoder 实例在抛错后正常深度的解码仍可用（深度计数由 finally 恢复）。
        let after = DepthTestNode()
        sharedDec.Decode(json.Parse(depthTestJson(1)), after)
        @Assert(after.Child.isSet())
    }
}

@Test
class StructureExplicitDecodeTests {
    @TestCase
    func testInboundConfigSampleAndOptionalSemantics() {
        // inbound/config 真实样例：anytls-server 开启鉴权与可选 private-key。
        let text = "{\"enable\":true,\"listen\":\"0.0.0.0\",\"users\":{\"alice\":\"s3cr3t\",\"bob\":\"pw2\"}," +
            "\"private-key\":\"/etc/anytls/server.key\",\"alpn\":[\"h2\",\"http/1.1\"]}"
        let node = Unmarshal<AnyTLSMirror>(text, { v: Any, d: Decoder =>
            let n = AnyTLSMirror()
            d.Decode(v, n)
            return n
        })
        @Assert(node.Enable)
        @Assert(node.Listen == "0.0.0.0")
        @Assert(node.Users.size == 2)
        @Assert(node.Users.get("alice") == Some("s3cr3t"))
        @Assert(node.PrivateKey == "/etc/anytls/server.key")
        @Assert(!node.AllowInsecure)
        @Assert(!node.Note.isSet())
        @Assert(node.Alpn.size == 2)

        // 空数组与 null 集合：显式解码为空集合；JsonNull 标量与 OptVal 不覆盖既有值。
        let pre = AnyTLSMirror()
        pre.Note.set("keep-me")
        pre.Listen = "127.0.0.1"
        let m2 = mapOf([
            ("listen", json.Null),
            ("alpn", ArrayList<Any>()),
            ("users", json.Null),
            ("note", json.Null)
        ])
        pre.DecodeStructure(m2, NewDecoder(DecodeOption(JSONMode: true)))
        @Assert(pre.Listen == "127.0.0.1")
        @Assert(pre.Alpn.size == 0)
        @Assert(pre.Users.size == 0)
        @Assert(pre.Note.isSet() && pre.Note.get() == "keep-me")
    }

    @TestCase
    func testRematchConfigSampleSquashRemainDashAndOptVal() {
        // rematch 真实样例：Basic squash（tfo/interface-name）+ OptVal 目标 + remain 余量 + "-" 字段。
        let text = "{\"name\":\"re-match\",\"target-rematch-name\":\"final-target\",\"tfo\":true," +
            "\"interface-name\":\"eth0\",\"routing-mark\":512,\"ProviderName\":\"injected\"," +
            "\"extra-key\":\"extra-val\"}"
        let dec = NewDecoder(DecodeOption(JSONMode: true))
        let node = RematchMirror()
        dec.Decode(json.Parse(text), node)
        @Assert(node.Name == "re-match")
        @Assert(node.TargetRematchName.isSet() && node.TargetRematchName.get() == "final-target")
        @Assert(!node.TargetSubRule.isSet())
        @Assert(node.Basic.TFO)
        @Assert(node.Basic.Interface == "eth0")
        @Assert(node.Basic.RoutingMark == 512)
        @Assert(node.Basic.ProviderName == "untouched")
        @Assert(node.Extra.size == 2)
        @Assert(node.Extra.contains("extra-key") && node.Extra.contains("ProviderName"))

        // 只给 target-sub-rule 时 TargetRematchName 保持未设置。
        let node2 = RematchMirror()
        dec.Decode(json.Parse("{\"name\":\"r2\",\"target-sub-rule\":\"sub1\"}"), node2)
        @Assert(!node2.TargetRematchName.isSet())
        @Assert(node2.TargetSubRule.isSet() && node2.TargetSubRule.get() == "sub1")

        // OptVal 的 JSON 序列化桥接：未 set 输出 null，已 set 输出内部值。
        @Assert(json.Marshal(node2.TargetRematchName) == "null")
        @Assert(json.Marshal(node2.TargetSubRule) == "\"sub1\"")
    }

    @TestCase
    func testRuleProviderConfigSampleWeakTypeAndMaps() {
        // rules/provider 真实 YAML 形态样例（interval 字符串、header map<string, list<string>>、payload 内联规则）。
        let header = HashMap<String, Any>()
        let ua = ArrayList<Any>()
        ua.add("mihomo/1.18")
        header.add("User-Agent", ua)
        let payload = ArrayList<Any>()
        payload.add("DOMAIN-SUFFIX,example.com,Policy")
        payload.add("IP-CIDR,10.0.0.0/8,DIRECT")
        let raw = mapOf([
            ("type", "http"),
            ("behavior", "domain"),
            ("url", "https://example.com/ruleset.txt"),
            ("interval", "3600"),
            ("size_limit", 1048576),
            ("header", header),
            ("payload", payload)
        ])
        let dec = NewDecoder(DecodeOption(WeaklyTypedInput: true, KeyReplacer: DefaultKeyReplacer, JSONMode: true))
        let spec = RuleProviderSpec()
        dec.DecodeFields(raw, [
            Field("type", "providerType", StrField(),
                { v: Any => spec.providerType = (v as String).getOrThrow() }),
            Field("behavior", "behavior", StrField(),
                { v: Any => spec.behavior = (v as String).getOrThrow() }),
            Field("url", "url", StrField(),
                { v: Any => spec.url = (v as String).getOrThrow() }),
            Field("interval", "interval", Int64Field(),
                { v: Any => spec.interval = (v as Int64).getOrThrow() }),
            Field("size-limit", "sizeLimit", Int64Field(),
                { v: Any => spec.sizeLimit = (v as Int64).getOrThrow() }),
            Field("header", "header",
                MapField<ArrayList<String>>({ n: String, d: Any, dec: Decoder =>
                    return dec.DecodeList<String>(n, d, { n2: String, e: Any, dec2: Decoder =>
                        return dec2.DecodeString(n2, e)
                    })
                }),
                { v: Any => spec.header = (v as HashMap<String, ArrayList<String>>).getOrThrow() }),
            Field("payload", "payload",
                ListField<String>({ n: String, d: Any, dec: Decoder => return dec.DecodeString(n, d) }),
                { v: Any => spec.payload = (v as ArrayList<String>).getOrThrow() })
        ])
        @Assert(spec.providerType == "http")
        @Assert(spec.behavior == "domain")
        @Assert(spec.interval == 3600)
        @Assert(spec.sizeLimit == 1048576)
        @Assert(spec.header.get("User-Agent").getOrThrow().size == 1)
        @Assert(spec.payload.size == 2)

        // WeaklyTypedInput 数值进制与 Bool 转换、GoYamlMode 标量互收。
        let weak = NewDecoder(DecodeOption(WeaklyTypedInput: true, GoYamlMode: true))
        @Assert(weak.DecodeInt64("p", "0x10") == 16)
        @Assert(weak.DecodeInt64("p", "010") == 8)
        @Assert(weak.DecodeBool("b", "yes"))
        @Assert(!weak.DecodeBool("b", "off"))
        @Assert(weak.DecodeString("s", Int64(42)) == "42")
        @Assert(weak.DecodeString("s", true) == "true")
    }

    @TestCase
    func testTypeConversionAndErrorAggregation() {
        let jm = NewDecoder(DecodeOption(JSONMode: true))
        // JSONMode：整数型浮点可转整，带小数部分拒绝。
        @Assert(jm.DecodeInt64("n", 3.0) == 3)
        var fracThrew = false
        try {
            let _ = jm.DecodeInt64("n", 3.5)
        } catch (e: Exception) {
            fracThrew = e.message.contains("got unconvertible type 'float64'")
        }
        @Assert(fracThrew)

        // 非 WeaklyTypedInput：String 转 Int64 报错。
        var strIntThrew = false
        try {
            let _ = NewDecoder(DecodeOption()).DecodeInt64("p", "80")
        } catch (e: Exception) {
            strIntThrew = e.message.contains("'p' expected type 'Int64'")
        }
        @Assert(strIntThrew)

        // 非 JSONMode：缺失非 omitempty 字段按排序汇总报 has unset fields；tag omitempty 不报错。
        var missingMsg = ""
        try {
            NewDecoder(DecodeOption()).DecodeFields(mapOf([("b", Int64(1))]), [
                Field("b", "b", Int64Field(), { _: Any => () }),
                Field("a", "a", StrField(), { _: Any => () }),
                Field("opt,omitempty", "opt", StrField(), { _: Any => () }),
                Field("c", "c", StrField(), { _: Any => () })
            ])
        } catch (e: Exception) {
            missingMsg = e.message
        }
        @Assert(missingMsg == "'' has unset fields: a, c")
        NewDecoder(DecodeOption()).DecodeFields(HashMap<String, Any>(), [
            Field("opt,omitempty", "opt", StrField(), { _: Any => () })
        ])

        // 多字段错误以英文逗号聚合。
        var agg = ""
        try {
            NewDecoder(DecodeOption()).DecodeFields(mapOf([("x", "bad"), ("y", "also-bad")]), [
                Field("x", "x", Int64Field(), { _: Any => () }),
                Field("y", "y", Int64Field(), { _: Any => () })
            ])
        } catch (e: Exception) {
            agg = e.message
        }
        @Assert(agg == "'x' expected type 'Int64', got unconvertible type 'string','y' expected type 'Int64', got unconvertible type 'string'")

        // 空列表与 Set 去重；非 slice 与非 map 错误文案。
        let emptyL = jm.DecodeList<Int64>("l", ArrayList<Any>(), { n: String, d: Any, dec: Decoder =>
            return dec.DecodeInt64(n, d)
        })
        @Assert(emptyL.size == 0)
        let arr2 = ArrayList<Any>()
        arr2.add(Int64(1))
        arr2.add(Int64(1))
        let st = jm.DecodeSet<Int64>("s", arr2, { n: String, d: Any, dec: Decoder =>
            return dec.DecodeInt64(n, d)
        })
        @Assert(st.size == 1)
        var sliceErr = ""
        try {
            let _ = jm.DecodeList<String>("lst", "not-list", { n: String, d: Any, dec: Decoder =>
                return dec.DecodeString(n, d)
            })
        } catch (e: Exception) {
            sliceErr = e.message
        }
        @Assert(sliceErr == "'lst' is not a slice")
        var mapErr = ""
        try {
            let _ = jm.DecodeAnyMap("mp", "not-map")
        } catch (e: Exception) {
            mapErr = e.message
        }
        @Assert(mapErr == "'mp' expected a map, got 'string'")

        // UnmarshalInto 顶层非对象错误。
        var topErr = ""
        try {
            UnmarshalInto("[1,2]", AnyTLSMirror())
        } catch (e: Exception) {
            topErr = e.message
        }
        @Assert(topErr == "UnmarshalInto: top-level JSON must be an object")

        // 文本解码器注册：全限定名优先，简单名兜底。
        RegisterTextDecoder("demo.Mode", { s: String => return "Q:" + s })
        RegisterTextDecoder("OnlySimple", { s: String => return "S:" + s })
        let dec = NewDecoder(DecodeOption())
        @Assert((dec.DecodeText("demo.Mode", "Mode", "mode", "fast") as String).getOrThrow() == "Q:fast")
        @Assert((dec.DecodeText("pkg.OnlySimple", "OnlySimple", "mode", "slow") as String).getOrThrow() == "S:slow")
    }
}
