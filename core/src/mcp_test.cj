package clashiccore

// 工单 C-31b 的单测面：闸门 / 脱敏 / 编码 / 协议分发 / 双闸重载。
// 红线：零网络。控制器一律用 59099（从未监听），且只喂短路路径（本地闸门、进程内预检）。

import std.collection.{ArrayList, HashMap}
import std.unittest.*
import std.unittest.testmacro.*
import mutsumi_schema.common.json

let tBadYaml = """
mixed-document: 'true'
port: 17890
password: Sup3rS3cr3tPassw0rd
proxies: [{name: a
"""

let tGoodYaml = """
port: 17890
mixed-port: 17891
allow-lan: false
mode: rule
log-level: info
"""

let tToolNames: Array<String> = [
    "clashic_get_status", "clashic_list_proxies", "clashic_delay_test",
    "clashic_list_connections", "clashic_tail_logs", "clashic_get_raana_report",
    "clashic_validate_config", "clashic_select_proxy", "clashic_set_mode",
    "clashic_close_connections", "clashic_reload_config",
    "clashic_match_rule", "clashic_group_delay_test", "clashic_diagnose"
]

func tUpper(s: String): String {
    let bytes = s.toArray()
    let out = Array<Byte>(bytes.size, repeat: 0)
    for (i in 0..bytes.size) {
        let b = bytes[i]
        out[i] = if (b >= 0x61 && b <= 0x7A) { b - 0x20 } else { b }
    }
    return String.fromUtf8(out)
}

func tCtx(allowReload: Bool): McpContext {
    let (opt, _) = newMcpContext("http://127.0.0.1:59099", "unit-secret-xyz", allowReload)
    return opt.getOrThrow()
}

func tMarshal(v: Any): String {
    try {
        return json.MarshalNoEscapeHTML(v)
    } catch (_: Exception) {
        return "<encode-failed>"
    }
}

// 取响应帧里的 content[0].text；无帧时返回空串。
func tToolText(line: String, ctx: McpContext): (String, Bool) {
    let frameOpt = handleRpcLine(line, ctx)
    if (frameOpt.isNone()) {
        return ("", false)
    }
    let frame = frameOpt.getOrThrow()
    var rootAny: Option<Any> = None
    try {
        rootAny = Some(json.Parse(frame))
    } catch (_: Exception) {
        rootAny = None
    }
    let root = (rootAny ?? json.Null) as HashMap<String, Any> ?? HashMap<String, Any>()
    let res = ((root.get("result") ?? json.Null) as HashMap<String, Any>) ?? HashMap<String, Any>()
    let content = ((res.get("content") ?? json.Null) as ArrayList<Any>) ?? ArrayList<Any>()
    var text = ""
    if (content.size > 0) {
        let item = (content[0] as HashMap<String, Any>) ?? HashMap<String, Any>()
        text = (item.get("text") ?? json.Null) as String ?? ""
    }
    let isErr = (res.get("isError") ?? json.Null) as Bool ?? false
    return (text, isErr)
}

func tCallText(tool: String, argsJson: String, ctx: McpContext): (String, Bool) {
    let head = "{\"jsonrpc\":\"2.0\",\"id\":\"call-1\",\"method\":\"tools/call\",\"params\":{\"name\":\"${tool}\",\"arguments\":"
    return tToolText("${head}${argsJson}}}", ctx)
}

@Test class McpGateTests {
    @TestCase func testLoopbackAccept() {
        let (a, ea) = validateLoopbackController("http://127.0.0.1:9090")
        @Assert(ea == "", true)
        @Assert(a.isSome(), true)
        let ta = a.getOrThrow()
        @Assert(ta.ip, "127.0.0.1")
        @Assert(ta.port, Int64(9090))
        @Assert(ta.hostHeader, "127.0.0.1:9090")

        let (b, eb) = validateLoopbackController("http://localhost:9090")
        @Assert(eb == "", true)
        @Assert(b.isSome(), true)
        let tb = b.getOrThrow()
        @Assert(tb.ip, "127.0.0.1")
        @Assert(tb.hostHeader, "127.0.0.1:9090")

        let (c, ec) = validateLoopbackController("http://[::1]:9090")
        @Assert(ec == "", true)
        @Assert(c.isSome(), true)
        let tc = c.getOrThrow()
        @Assert(tc.ip, "::1")
        @Assert(tc.hostHeader, "[::1]:9090")

        let (d, ed) = validateLoopbackController("http://127.0.0.1")
        @Assert(ed == "", true)
        @Assert(d.getOrThrow().port, Int64(80))

        // 回环段内任意地址（127/8 不止 127.0.0.1）
        let (e, ee) = validateLoopbackController("http://127.2.3.4:9097")
        @Assert(ee == "", true)
        @Assert(e.getOrThrow().ip, "127.2.3.4")
    }

    @TestCase func testLoopbackReject() {
        let rejected: Array<String> = [
            "",
            "http://0.0.0.0:9090",
            "http://[::]:9090",
            "http://1.1.1.1:9090",
            "http://localhost.evil.com:9090",
            "https://127.0.0.1:9090",
            "http://*:9090",
            "http://192.168.1.10:9090",
            "http://example.com:9090",
            "socks5://127.0.0.1:9090"
        ]
        for (raw in rejected) {
            let (opt, err) = validateLoopbackController(raw)
            @Assert(err != "", true)
            @Assert(opt.isNone(), true)
        }
        // 拒因只回显 hostname，绝不回显整串 URL（userinfo 内可能带凭据）。
        let (_, leakErr) = validateLoopbackController("http://u:P@1.1.1.1:9090")
        @Assert(leakErr.contains("P@1.1.1.1"), false)
    }

    @TestCase func testPercentEncode() {
        @Assert(percentEncodeSegment("节点选择"), "%E8%8A%82%E7%82%B9%E9%80%89%E6%8B%A9")
        @Assert(percentEncodeSegment("a b/c"), "a%20b%2Fc")
        @Assert(percentEncodeQuery("a b/c"), "a%20b/c")
        @Assert(percentEncodeSegment("raw-._~Xz9"), "raw-._~Xz9")
        @Assert(percentEncodeSegment("🌟"), "%F0%9F%8C%9F")
        @Assert(percentEncodeSegment("?&=%\""), "%3F%26%3D%25%22")
        @Assert(percentEncodeQuery("https://www.gstatic.com/generate_204"), "https%3A//www.gstatic.com/generate_204")
    }

    @TestCase func testLogLevelNormalize() {
        @Assert(mcpNormalizeLogLevel("warn"), "warning")
        @Assert(mcpNormalizeLogLevel("WARN"), "warning")
        @Assert(mcpNormalizeLogLevel("fatal"), "error")
        @Assert(mcpNormalizeLogLevel("panic"), "error")
        @Assert(mcpNormalizeLogLevel("trace"), "debug")
        @Assert(mcpNormalizeLogLevel(" Info "), "info")
        @Assert(mcpNormalizeLogLevel("silent"), "silent")
        @Assert(mcpNormalizeLogLevel("bogus"), "")
        @Assert(mcpNormalizeLogLevel(""), "")
    }

    @TestCase func testArgParsing() {
        let (dOpt, dErr) = parseMcpArgs(["mcp"])
        @Assert(dErr.isNone(), true)
        let d = dOpt.getOrThrow()
        @Assert(d.controller, mcpDefaultController)
        @Assert(d.secret == "", true)
        @Assert(d.allowReload, false)

        let (sOpt, sErr) = parseMcpArgs([
            "mcp", "--controller", "http://127.0.0.1:19097", "--secret", "tok1", "--allow-reload"
        ])
        @Assert(sErr.isNone(), true)
        let s = sOpt.getOrThrow()
        @Assert(s.controller, "http://127.0.0.1:19097")
        @Assert(s.secret, "tok1")
        @Assert(s.allowReload, true)

        let (eOpt, eErr) = parseMcpArgs([
            "mcp", "--controller=http://localhost:19098", "--secret=tok2"
        ])
        @Assert(eErr.isNone(), true)
        let e = eOpt.getOrThrow()
        @Assert(e.controller, "http://localhost:19098")
        @Assert(e.secret, "tok2")
        @Assert(e.allowReload, false)

        let (_, missErr) = parseMcpArgs(["mcp", "--controller"])
        @Assert(missErr.isSome(), true)
        let (_, badFlag) = parseMcpArgs(["mcp", "--nope"])
        @Assert(badFlag.isSome(), true)
        let (_, gateErr) = parseMcpArgs(["mcp", "--controller", "http://1.1.1.1:9090"])
        @Assert(gateErr.isSome(), true)
    }
}

@Test class McpRedactTests {
    @TestCase func testSecretKeyCoverage() {
        @Assert(mcpSecretKeys.size, Int64(28))
        for (k in mcpSecretKeys) {
            @Assert(isMcpSecretKey(k), true)
            @Assert(isMcpSecretKey(tUpper(k)), true)
            let mixed = "${tUpper(k[0..1])}${k[1..k.size]}"
            @Assert(isMcpSecretKey(mixed), true)
        }
        let benign: Array<String> = ["", "name", "port", "type", "group", "server", "cipher", "nodes", "proxies"]
        for (b in benign) {
            @Assert(isMcpSecretKey(b), false)
        }
    }

    @TestCase func testNestedValueRedaction() {
        let inner = HashMap<String, Any>()
        inner.add("UUID", "leak-B")
        let deep = HashMap<String, Any>()
        deep.add("token", "leak-C")
        inner.add("secret", deep)
        let arr = ArrayList<Any>()
        let e1 = HashMap<String, Any>()
        e1.add("private-key", "leak-D")
        let e2 = HashMap<String, Any>()
        e2.add("X-Api-Key", "leak-E")
        arr.add(e1)
        arr.add(e2)
        let root = HashMap<String, Any>()
        root.add("password", "leak-A")
        root.add("inner", inner)
        root.add("list", arr)
        root.add("name", "keep-me")
        root.add("port", Int64(7890))

        let text = tMarshal(redactJsonValue(root))
        @Assert(text.contains("leak-"), false)
        @Assert(text.contains("keep-me"), true)
        @Assert(text.contains(mcpRedacted), true)
        var hits: Int64 = 0
        var from: Int64 = 0
        while (true) {
            let at = text.indexOf(mcpRedacted, from)
            if (at.isNone()) {
                break
            }
            hits += 1
            from = at.getOrThrow() + mcpRedacted.size
        }
        @Assert(hits, Int64(5))
    }

    @TestCase func testEmbeddedSecretValues() {
        let m = HashMap<String, Any>()
        m.add("note", "peer 8.8.8.8 uuid 3f2a1b8c-9d4e-4f60-8a2b-1c3d5e7f9a0b up")
        m.add("lan", "keep 10.5.4.3 and 127.0.0.1 and 192.168.0.7")
        let text = tMarshal(redactJsonValue(m))
        @Assert(text.contains("8.8.8.8"), false)
        @Assert(text.contains("3f2a1b8c"), false)
        @Assert(text.contains("<redacted-ip>"), true)
        @Assert(text.contains("<redacted-uuid>"), true)
        @Assert(text.contains("10.5.4.3"), true)
        @Assert(text.contains("127.0.0.1"), true)
        @Assert(text.contains("192.168.0.7"), true)
    }

    @TestCase func testConnectionMetadataStrip() {
        let md = HashMap<String, Any>()
        md.add("inboundUser", "zen")
        md.add("processPath", "/usr/bin/secret-app")
        md.add("host", "kept.example.test")
        let conn = HashMap<String, Any>()
        conn.add("metadata", md)
        conn.add("id", "conn-1")
        let list = ArrayList<Any>()
        list.add(conn)
        let stripped = stripConnectionMetadata(list)
        let text = tMarshal(redactJsonValue(stripped))
        @Assert(text.contains("inboundUser"), false)
        @Assert(text.contains("processPath"), false)
        @Assert(text.contains("secret-app"), false)
        @Assert(text.contains("kept.example.test"), true)
        @Assert(text.contains("conn-1"), true)
    }

    @TestCase func testInlineKeyValueSecrets() {
        let m = HashMap<String, Any>()
        m.add("note", "vless handshake failed for 203.0.113.66:443 (password: InlinedPassw0rd, uuid 3f2a1b8c-9d4e-4f60-8a2b-1c3d5e7f9a0b)")
        m.add("raw", "upstream said token=InlinedTokenValue and psk='InlinedPskValue' then done")
        m.add("jsonish", "{\"authorization\":\"Bearer InlinedBearerVal\",\"x-api-key\":\"InlinedApiKeyVal\"}")
        m.add("keep", "group=节点选择 nodes=3 latency=88ms")
        let text = tMarshal(redactJsonValue(m))
        @Assert(text.contains("InlinedPassw0rd"), false)
        @Assert(text.contains("InlinedTokenValue"), false)
        @Assert(text.contains("InlinedPskValue"), false)
        @Assert(text.contains("InlinedBearerVal"), false)
        @Assert(text.contains("InlinedApiKeyVal"), false)
        @Assert(text.contains("203.0.113.66"), false)
        @Assert(text.contains("3f2a1b8c"), false)
        @Assert(text.contains("password: " + mcpRedacted), true)
        @Assert(text.contains("节点选择"), true)
        @Assert(text.contains("latency=88ms"), true)
        // 键名前缀不得误伤：tokenize / authentication-like 词只在命中 28 键时打值。
        let m2 = HashMap<String, Any>()
        m2.add("note", "tokenizer output: nothing to see")
        let t2 = tMarshal(redactJsonValue(m2))
        @Assert(t2.contains("tokenizer output: nothing to see"), true)
    }

    @TestCase func testSecretLiteralScrub() {
        let leaked = mcpScrub("header Authorization: Bearer unit-secret-xyz seen", "unit-secret-xyz")
        @Assert(leaked.contains("unit-secret-xyz"), false)
        @Assert(mcpScrub("", "unit-secret-xyz") == "", true)
    }
}

@Test class McpProtocolTests {
    @TestCase func testInitializeAndPing() {
        let ctx = tCtx(false)
        let initFrame = tFrameOf("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{}}", ctx)
        @Assert(initFrame.contains("\"protocolVersion\":\"2024-11-05\""), true)
        @Assert(initFrame.contains("\"capabilities\""), true)
        @Assert(initFrame.contains("\"serverInfo\""), true)
        @Assert(initFrame.contains(mcpServerName), true)
        @Assert(initFrame.contains("\"jsonrpc\":\"2.0\""), true)
        let ping = tFrameOf("{\"jsonrpc\":\"2.0\",\"id\":\"p1\",\"method\":\"ping\"}", ctx)
        @Assert(ping.contains("\"result\":{}"), true)
        @Assert(ping.contains("\"id\":\"p1\""), true)
    }

    @TestCase func testNotificationGetsNoReply() {
        let ctx = tCtx(false)
        @Assert(handleRpcLine("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}", ctx).isNone(), true)
        @Assert(handleRpcLine("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\"}", ctx).isNone(), true)
        @Assert(handleRpcLine("   ", ctx).isNone(), true)
    }

    @TestCase func testToolsListShape() {
        let ctx = tCtx(false)
        let frame = tFrameOf("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}", ctx)
        let root = tRoot(frame)
        let res = ((root.get("result") ?? json.Null) as HashMap<String, Any>) ?? HashMap<String, Any>()
        let tools = ((res.get("tools") ?? json.Null) as ArrayList<Any>) ?? ArrayList<Any>()
        @Assert(tools.size, Int64(14))
        var seen = 0
        for (name in tToolNames) {
            var found = false
            for (tAny in tools) {
                let t = (tAny as HashMap<String, Any>) ?? HashMap<String, Any>()
                let tn = (t.get("name") ?? json.Null) as String ?? ""
                if (tn == name) {
                    found = true
                    let desc = (t.get("description") ?? json.Null) as String ?? ""
                    let schema = ((t.get("inputSchema") ?? json.Null) as HashMap<String, Any>) ?? HashMap<String, Any>()
                    @Assert(desc.size > 0, true)
                    @Assert((schema.get("type") ?? json.Null) as String ?? "", "object")
                    @Assert(schema.get("properties").isSome(), true)
                }
            }
            @Assert(found, true)
            if (found) {
                seen += 1
            }
        }
        @Assert(seen, 14)
    }

    @TestCase func testProtocolErrors() {
        let ctx = tCtx(false)
        let unknown = tFrameOf("{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"bogus/method\"}", ctx)
        @Assert(unknown.contains("-32601"), true)
        @Assert(unknown.contains("\"result\""), false)
        let badJson = tFrameOf("{not-json", ctx)
        @Assert(badJson.contains("-32700"), true)
        let notObj = tFrameOf("[1,2]", ctx)
        @Assert(notObj.contains("-32700"), true)
        let noMethod = tFrameOf("{\"jsonrpc\":\"2.0\",\"id\":4}", ctx)
        @Assert(noMethod.contains("-32600"), true)
        let noName = tFrameOf("{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{}}", ctx)
        @Assert(noName.contains("-32602"), true)
        // id 原样回显（整型不转字符串）
        @Assert(unknown.contains("\"id\":3"), true)
    }

    @TestCase func testSetModeRejectsInvalidLocally() {
        let ctx = tCtx(false)
        let (text, isErr) = tCallText("clashic_set_mode", "{\"mode\":\"invalid\"}", ctx)
        @Assert(isErr, true)
        @Assert(text.contains("only rule|global|direct"), true)
        // 零请求：绝不应出现 REST 失败串（59099 从未监听）
        @Assert(text.contains("request failed"), false)
        @Assert(text.contains("Connection refused"), false)
    }

    @TestCase func testReloadGateOne() {
        let ctx = tCtx(false)
        let (text, isErr) = tCallText("clashic_reload_config", "{\"yaml\":\"port: 17890\"}", ctx)
        @Assert(isErr, true)
        @Assert(text.contains("reload disabled: start clashic-core mcp with --allow-reload"), true)
        @Assert(text.contains("preflight"), false)
        @Assert(text.contains("request failed"), false)
    }

    @TestCase func testReloadGateTwoPreflight() {
        let ctx = tCtx(true)
        let args = "{\"yaml\":${tJsonString(tBadYaml)}}"
        let (text, isErr) = tCallText("clashic_reload_config", args, ctx)
        @Assert(isErr, true)
        @Assert(text.contains("preflight failed"), true)
        @Assert(text.contains("Sup3rS3cr3tPassw0rd"), false)
        @Assert(text.contains("request failed"), false)
    }

    @TestCase func testValidateConfig() {
        let ctx = tCtx(false)
        let (okText, okErr) = tCallText("clashic_validate_config", "{\"yaml\":${tJsonString(tGoodYaml)}}", ctx)
        @Assert(okErr, false)
        @Assert(okText.contains("\"valid\":true"), true)
        @Assert(okText.contains("\"report\""), true)

        let (badText, badErr) = tCallText("clashic_validate_config", "{\"yaml\":${tJsonString(tBadYaml)}}", ctx)
        @Assert(badErr, false)
        @Assert(badText.contains("\"valid\":false"), true)
        @Assert(badText.contains("Sup3rS3cr3tPassw0rd"), false)

        // 参数面：path 与 yaml 二选一，二者皆无 / 皆有都是结构化拒绝（仍 isError:false）
        let (noneText, noneErr) = tCallText("clashic_validate_config", "{}", ctx)
        @Assert(noneErr, false)
        @Assert(noneText.contains("either path or yaml is required"), true)
        let (bothText, _) = tCallText(
            "clashic_validate_config",
            "{\"path\":\"/tmp/x.yaml\",\"yaml\":\"port: 17890\"}",
            ctx
        )
        @Assert(bothText.contains("mutually exclusive"), true)
        let (relText, _) = tCallText("clashic_validate_config", "{\"path\":\"relative.yaml\"}", ctx)
        @Assert(relText.contains("path must be absolute"), true)
    }

    @TestCase func testUnknownToolAndEmptyArgs() {
        let ctx = tCtx(false)
        let (text, isErr) = tCallText("clashic_no_such_tool", "{}", ctx)
        @Assert(isErr, true)
        @Assert(text.contains("unknown tool: clashic_no_such_tool"), true)
    }

    @TestCase func testMatchRuleParamValidation() {
        let ctx = tCtx(false)

        let (t1, e1) = tCallText("clashic_match_rule", "{}", ctx)
        @Assert(e1, true)
        @Assert(t1.contains("host or dst_ip is required"), true)

        let (t2, e2) = tCallText("clashic_match_rule", "{\"host\":\"example.com\",\"network\":\"icmp\"}", ctx)
        @Assert(e2, true)
        @Assert(t2.contains("invalid network"), true)

        let (t3, e3) = tCallText("clashic_match_rule", "{\"host\":\"example.com\",\"dst_port\":70000}", ctx)
        @Assert(e3, true)
        @Assert(t3.contains("invalid dst_port"), true)

        let (t4, e4) = tCallText("clashic_match_rule", "{\"host\":\"example.com\",\"dst_port\":-1}", ctx)
        @Assert(e4, true)
        @Assert(t4.contains("invalid dst_port"), true)
    }

    @TestCase func testGroupDelayTestParamValidationAndEncoding() {
        let ctx = tCtx(false)

        let (t1, e1) = tCallText("clashic_group_delay_test", "{}", ctx)
        @Assert(e1, true)
        @Assert(t1.contains("missing required argument: name"), true)

        let (t2, e2) = tCallText("clashic_group_delay_test", "{\"name\":\"   \"}", ctx)
        @Assert(e2, true)
        @Assert(t2.contains("missing required argument: name"), true)

        @Assert(percentEncodeSegment("香港节点"), "%E9%A6%99%E6%B8%AF%E8%8A%82%E7%82%B9")
    }
}

@Test class McpDiagnoseTests {
    @TestCase func testDiagnoseNormalSummaryFromMockData() {
        let memLines = ArrayList<String>()
        memLines.add("{\"inuse\":0,\"oslimit\":2048}")
        memLines.add("{\"inuse\":134217728,\"oslimit\":2048}")
        let proxiesBody = "{\"proxies\":{\"PROXY\":{\"type\":\"Selector\",\"now\":\"A\",\"all\":[\"A\",\"B\"],\"history\":[]},\"A\":{\"type\":\"Shadowsocks\",\"history\":[{\"time\":\"t1\",\"delay\":40},{\"time\":\"t2\",\"delay\":88}]},\"B\":{\"type\":\"Direct\",\"history\":[]},\"DIRECT\":{\"type\":\"Direct\",\"history\":[{\"time\":\"t3\",\"delay\":1}]}}}"
        let connsBody = "{\"downloadTotal\":4096,\"uploadTotal\":1024,\"connections\":[{\"id\":\"c1\",\"metadata\":{\"host\":\"example.com\",\"inboundUser\":\"alice\",\"processPath\":\"/bin/x\"}},{\"id\":\"c2\",\"metadata\":{\"host\":\"example.org\"}}],\"memory\":134217728}"
        let ruleBody = "{\"mode\":\"rule\",\"matched\":true,\"rule_type\":\"Domain\",\"rule_payload\":\"example.com\",\"adapter\":\"PROXY\",\"chain\":[\"PROXY\",\"A\"]}"
        let target = HashMap<String, Any>()
        target.add("host", "example.com")
        target.add("dst_port", Int64(443))
        target.add("network", "tcp")
        let summary = buildDiagnoseSummary(
            McpDiagPart(true, "{\"version\":\"2.2.0\",\"host_version\":\"2.2.0\"}", "", ArrayList<String>()),
            McpDiagPart(true, "", "", memLines),
            McpDiagPart(true, proxiesBody, "", ArrayList<String>()),
            McpDiagPart(true, connsBody, "", ArrayList<String>()),
            McpDiagPart(true, ruleBody, "", ArrayList<String>()),
            target
        )
        let text = mcpToolText(summary, "unit-secret-xyz")
        @Assert(text.contains("\"ok\":true"), true)
        @Assert(text.contains("\"status\":\"ok\""), true)
        @Assert(text.contains("\"version\":\"2.2.0\""), true)
        @Assert(text.contains("\"memory_inuse_bytes\":134217728"), true)
        @Assert(text.contains("\"now\":\"A\""), true)
        @Assert(text.contains("\"now_delay\":88"), true)
        @Assert(text.contains("\"delays\":[40,88]"), true)
        @Assert(text.contains("\"active\":2"), true)
        @Assert(text.contains("\"download_total\":4096"), true)
        @Assert(text.contains("\"upload_total\":1024"), true)
        @Assert(text.contains("\"adapter\":\"PROXY\""), true)
        @Assert(text.contains("\"flags\":[]"), true)
        // 连接明细（含 inboundUser/processPath）不进入诊断摘要
        @Assert(text.contains("alice"), false)
        @Assert(text.contains("processPath"), false)
    }

    @TestCase func testDiagnoseDegradedMissingItemsFromMockData() {
        let connsBody = "{\"downloadTotal\":0,\"uploadTotal\":0,\"connections\":[]}"
        let target = HashMap<String, Any>()
        target.add("dst_port", Int64(443))
        target.add("network", "tcp")
        let summary = buildDiagnoseSummary(
            McpDiagPart(true, "{\"version\":\"2.2.0\"}", "", ArrayList<String>()),
            McpDiagPart(false, "", "read timeout after 2200 ms", ArrayList<String>()),
            McpDiagPart(false, "", "request failed: Connection refused", ArrayList<String>()),
            McpDiagPart(true, connsBody, "", ArrayList<String>()),
            McpDiagPart(false, "", "unexpected http status 500", ArrayList<String>()),
            target
        )
        let text = mcpToolText(summary, "unit-secret-xyz")
        @Assert(text.contains("\"ok\":false"), true)
        @Assert(text.contains("\"status\":\"degraded\""), true)
        @Assert(text.contains("\"memory_unavailable\""), true)
        @Assert(text.contains("\"proxies_unavailable\""), true)
        @Assert(text.contains("\"rule_match_unavailable\""), true)
        @Assert(text.contains("\"version\":\"2.2.0\""), true)
        @Assert(text.contains("\"active\":0"), true)
        @Assert(text.contains("\"errors\""), true)
        // 缺失项仍需降级返回可用段（不抛错、不整段丢）
        @Assert(text.contains("\"connections\""), true)
        @Assert(text.contains("memory: read timeout after 2200 ms"), true)
    }

    @TestCase func testDiagnoseHealthFlags() {
        let memLines = ArrayList<String>()
        memLines.add("{\"inuse\":${600 * 1024 * 1024},\"oslimit\":2048}")
        let sb = StringBuilder()
        sb.append("{\"downloadTotal\":1,\"uploadTotal\":2,\"connections\":[")
        var i: Int64 = 0
        while (i < 1001) {
            if (i > 0) {
                sb.append(",")
            }
            sb.append("{\"id\":\"c${i}\"}")
            i += 1
        }
        sb.append("]}")
        let target = HashMap<String, Any>()
        target.add("dst_port", Int64(443))
        target.add("network", "tcp")
        let summary = buildDiagnoseSummary(
            McpDiagPart(true, "{\"version\":\"2.2.0\"}", "", ArrayList<String>()),
            McpDiagPart(true, "", "", memLines),
            McpDiagPart(true, "{\"proxies\":{}}", "", ArrayList<String>()),
            McpDiagPart(true, sb.toString(), "", ArrayList<String>()),
            McpDiagPart(true, "{\"mode\":\"rule\",\"matched\":true,\"adapter\":\"DIRECT\",\"chain\":[\"DIRECT\"]}", "", ArrayList<String>()),
            target
        )
        let text = mcpToolText(summary, "unit-secret-xyz")
        @Assert(text.contains("\"ok\":true"), true)
        @Assert(text.contains("\"status\":\"warn\""), true)
        @Assert(text.contains("\"no_proxies\""), true)
        @Assert(text.contains("\"high_memory\""), true)
        @Assert(text.contains("\"connection_pileup\""), true)
    }

    @TestCase func testDiagnoseRejectsInvalidArgsLocally() {
        let ctx = tCtx(false)
        let (t1, e1) = tCallText("clashic_diagnose", "{\"network\":\"icmp\"}", ctx)
        @Assert(e1, true)
        @Assert(t1.contains("invalid network"), true)
        let (t2, e2) = tCallText("clashic_diagnose", "{\"dst_port\":70000}", ctx)
        @Assert(e2, true)
        @Assert(t2.contains("invalid dst_port"), true)
        @Assert(t1.contains("request failed"), false)
        @Assert(t2.contains("request failed"), false)
    }
}

func tJsonString(s: String): String {
    let sb = StringBuilder()
    sb.append("\"")
    for (b in s.toArray()) {
        if (b == 0x22) {
            sb.append("\\\"")
        } else if (b == 0x5C) {
            sb.append("\\\\")
        } else if (b == 0x0A) {
            sb.append("\\n")
        } else {
            sb.append(String.fromUtf8([b]))
        }
    }
    sb.append("\"")
    return sb.toString()
}

func tRoot(frame: String): HashMap<String, Any> {
    var v: Option<Any> = None
    try {
        v = Some(json.Parse(frame))
    } catch (_: Exception) {
        v = None
    }
    return (v ?? json.Null) as HashMap<String, Any> ?? HashMap<String, Any>()
}

func tFrameOf(line: String, ctx: McpContext): String {
    let opt = handleRpcLine(line, ctx)
    if (opt.isNone()) {
        return ""
    }
    return opt.getOrThrow()
}
