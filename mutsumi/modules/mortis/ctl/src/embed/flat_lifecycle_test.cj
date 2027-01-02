package mortis_ctl.embed

import std.collection.HashMap
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_schema.common.json.{Parse as JsonParse}

@Test
class FlatNodeAndLifecycleTests {
    private func flatSample(proto: String): String {
        if (proto == "hysteria2") {
            return "{\"protocol\":\"hysteria2\",\"server\":\"example.com\",\"port\":443,\"password\":\"pw-hy2\"}"
        }
        if (proto == "vless") {
            return "{\"protocol\":\"vless\",\"server\":\"example.com\",\"port\":443,\"uuid\":\"11111111-1111-1111-1111-111111111111\",\"tls\":true,\"sni\":\"example.com\"}"
        }
        if (proto == "trojan") {
            return "{\"protocol\":\"trojan\",\"server\":\"example.com\",\"port\":443,\"password\":\"pw-trojan\",\"sni\":\"example.com\"}"
        }
        if (proto == "vmess") {
            return "{\"protocol\":\"vmess\",\"server\":\"example.com\",\"port\":443,\"uuid\":\"22222222-2222-2222-2222-222222222222\",\"alterId\":0,\"cipher\":\"auto\",\"network\":\"ws\",\"path\":\"/ws\"}"
        }
        if (proto == "shadowsocks") {
            return "{\"protocol\":\"shadowsocks\",\"server\":\"example.com\",\"port\":8388,\"cipher\":\"aes-256-gcm\",\"password\":\"pw-ss\"}"
        }
        return "{\"protocol\":\"tuic\",\"server\":\"example.com\",\"port\":443,\"uuid\":\"33333333-3333-3333-3333-333333333333\",\"password\":\"pw-tuic\",\"sni\":\"example.com\"}"
    }

    @TestCase
    func flatJsonConvertsSixProtocolsToMinimalSafeYaml() {
        let protos = ["hysteria2", "vless", "trojan", "vmess", "shadowsocks", "tuic"]
        for (p in protos) {
            let (yaml, err) = ParseFlatNodeJson(flatSample(p))
            @Expect(err, "")
            @Expect(yaml.contains("proxies:"), true)
            @Expect(yaml.contains("type: ${p}"), true)
            @Expect(yaml.contains("server: example.com"), true)
            @Expect(yaml.contains("allow-lan: false"), true)
            @Expect(yaml.contains("rules:"), true)
            @Expect(yaml.contains("MATCH,PROXY"), true)
            @Expect(yaml.contains("mixed-port:"), false)
        }

        let withOpts = "{\"protocol\":\"hysteria2\",\"server\":\"example.com\",\"port\":443,\"password\":\"pw\",\"mixedPort\":27895,\"socksPort\":27896,\"logLevel\":\"warning\",\"dns\":\"1.1.1.1,8.8.8.8\",\"routingMode\":\"global\"}"
        let (yaml, err) = ParseFlatNodeJson(withOpts)
        @Expect(err, "")
        @Expect(yaml.contains("mixed-port: 27895"), true)
        @Expect(yaml.contains("socks-port: 27896"), true)
        @Expect(yaml.contains("log-level: warning"), true)
        @Expect(yaml.contains("mode: global"), true)
        @Expect(yaml.contains("dns:"), true)
        @Expect(yaml.contains("- 1.1.1.1"), true)
        @Expect(yaml.contains("- 8.8.8.8"), true)
        @Expect(yaml.contains("password: pw"), true)

        let dnsArr = "{\"protocol\":\"trojan\",\"server\":\"example.com\",\"port\":443,\"password\":\"pw\",\"dns\":[\"9.9.9.9\"]}"
        let (yamlArr, errArr) = ParseFlatNodeJson(dnsArr)
        @Expect(errArr, "")
        @Expect(yamlArr.contains("- 9.9.9.9"), true)
    }

    @TestCase
    func flatJsonRejectsInvalidInputWithStructuredInvalidConfig() {
        let (yaml1, err1) = ParseFlatNodeJson("{\"protocol\":\"vless\"")
        @Expect(yaml1, "")
        @Expect(err1.contains("\"code\":1002"), true)

        let (yaml2, err2) = ParseFlatNodeJson("{\"server\":\"example.com\",\"port\":443}")
        @Expect(yaml2, "")
        @Expect(err2.contains("\"code\":1002"), true)
        @Expect(err2.contains("protocol"), true)

        let (yaml3, err3) = ParseFlatNodeJson("{\"protocol\":\"vless\",\"port\":443,\"uuid\":\"u\"}")
        @Expect(yaml3, "")
        @Expect(err3.contains("\"code\":1002"), true)
        @Expect(err3.contains("server"), true)

        let (yaml4, err4) = ParseFlatNodeJson("{\"protocol\":\"hysteria2\",\"server\":\"example.com\",\"port\":0,\"password\":\"TOP-SECRET-XYZ\"}")
        @Expect(yaml4, "")
        @Expect(err4.contains("\"code\":1002"), true)
        @Expect(err4.contains("port"), true)
        @Expect(err4.contains("TOP-SECRET-XYZ"), false)

        let (yaml5, err5) = ParseFlatNodeJson("{\"protocol\":\"hysteria2\",\"server\":\"example.com\",\"port\":70000,\"password\":\"TOP-SECRET-XYZ\"}")
        @Expect(yaml5, "")
        @Expect(err5.contains("\"code\":1002"), true)
        @Expect(err5.contains("TOP-SECRET-XYZ"), false)

        let (yaml6, err6) = ParseFlatNodeJson("{\"protocol\":\"unknown-proto\",\"server\":\"example.com\",\"port\":443}")
        @Expect(yaml6, "")
        @Expect(err6.contains("\"code\":1002"), true)
        @Expect(err6.contains("unsupported protocol"), true)

        let (yaml7, err7) = ParseFlatNodeJson("{\"protocol\":\"hysteria2\",\"server\":\"example.com\",\"port\":443,\"password\":\"TOP-SECRET-XYZ\",\"mixedPort\":-1}")
        @Expect(yaml7, "")
        @Expect(err7.contains("\"code\":1002"), true)
        @Expect(err7.contains("TOP-SECRET-XYZ"), false)

        let (yaml8, err8) = ParseFlatNodeJson("[]")
        @Expect(yaml8, "")
        @Expect(err8.contains("\"code\":1002"), true)

        let (yaml9, err9) = ParseFlatNodeJson("{\"protocol\":\"hysteria2\",\"server\":\"example.com\",\"port\":443}")
        @Expect(yaml9, "")
        @Expect(err9.contains("\"code\":1002"), true)
        @Expect(err9.contains("password"), true)
    }

    @TestCase
    func lifecycleStateMachineAcceptsOnlyWhitelistedTransitions() {
        let m = LifecycleStateMachine()
        @Expect(LifecycleStateName(m.Current()), "STOPPED")
        @Expect(m.Transition(LifecycleState.RUNNING), false)
        @Expect(m.Transition(LifecycleState.RELOADING), false)
        @Expect(m.Transition(LifecycleState.STOPPING), false)
        @Expect(m.Transition(LifecycleState.STARTING), true)
        @Expect(m.Transition(LifecycleState.STARTING), false)
        @Expect(m.Transition(LifecycleState.RELOADING), false)
        @Expect(m.Transition(LifecycleState.RUNNING), true)
        @Expect(m.Transition(LifecycleState.STARTING), false)
        @Expect(m.Transition(LifecycleState.RELOADING), true)
        @Expect(m.Transition(LifecycleState.STOPPING), false)
        @Expect(m.Transition(LifecycleState.RELOADING), false)
        @Expect(m.Transition(LifecycleState.RUNNING), true)
        @Expect(m.Transition(LifecycleState.STOPPING), true)
        @Expect(m.Transition(LifecycleState.STARTING), false)
        @Expect(m.Transition(LifecycleState.RELOADING), false)
        @Expect(m.Transition(LifecycleState.STOPPED), true)

        let m2 = LifecycleStateMachine()
        @Expect(m2.Transition(LifecycleState.STARTING), true)
        @Expect(m2.Transition(LifecycleState.FAILED), true)
        @Expect(m2.Transition(LifecycleState.RUNNING), false)
        @Expect(m2.Transition(LifecycleState.STARTING), true)
        @Expect(m2.Transition(LifecycleState.FAILED), true)
        @Expect(m2.Transition(LifecycleState.STOPPING), true)
        @Expect(m2.Transition(LifecycleState.FAILED), true)
    }

    @TestCase
    func embedSessionFlatStartReloadStopStartAndStructuredErrors() {
        let s = createSession()
        let flat = "{\"protocol\":\"hysteria2\",\"server\":\"example.com\",\"port\":443,\"password\":\"pw\",\"mixedPort\":27895,\"logLevel\":\"silent\",\"dns\":\"1.1.1.1\"}"
        let rc1 = s.start(flat.toArray(), 1)
        @Expect(rc1, 0)
        let st1 = s.statusJson()
        @Expect(st1.contains("\"state\":\"running\""), true)
        @Expect(st1.contains("\"lifecycle\":\"RUNNING\""), true)
        @Expect(st1.contains("\"code\":0"), true)
        @Expect(st1.contains("\"mixed_port\":27895"), true)
        let parsed1 = JsonParse(st1) as HashMap<String, Any>
        let stMap1 = parsed1.getOrThrow()
        @Expect(stMap1.contains("state"), true)
        @Expect(stMap1.contains("code"), true)
        @Expect(stMap1.contains("message"), true)
        @Expect(stMap1.contains("lifecycle"), true)

        // 重复 start 必须被状态机拒绝，并给出 E_INVALID_STATE
        let rcDup = s.start(flat.toArray(), 2)
        @Expect(rcDup, -1)
        let stDup = s.statusJson()
        @Expect(stDup.contains("\"code\":1001"), true)
        @Expect(stDup.contains("\"lifecycle\":\"RUNNING\""), true)
        @Expect(stDup.contains("\"message\":\"start requires stopped state"), true)

        // 非法扁平 JSON 重载：保持 running，返回 E_INVALID_CONFIG
        let badFlat = "{\"protocol\":\"vless\",\"server\":\"example.com\",\"port\":70000,\"uuid\":\"TOP-SECRET-UUID\"}"
        let rcBad = s.reload(badFlat.toArray(), 2)
        @Expect(rcBad, -3)
        let stBad = s.statusJson()
        @Expect(stBad.contains("\"code\":1002"), true)
        @Expect(stBad.contains("\"lifecycle\":\"RUNNING\""), true)
        @Expect(stBad.contains("\"state\":\"running\""), true)
        @Expect(stBad.contains("TOP-SECRET-UUID"), false)

        // 合法扁平 JSON 重载：回到 RUNNING 且 code 清零
        let flat2 = "{\"protocol\":\"trojan\",\"server\":\"example.com\",\"port\":443,\"password\":\"pw2\",\"mixedPort\":27895,\"logLevel\":\"silent\"}"
        let rcRel = s.reload(flat2.toArray(), 3)
        @Expect(rcRel, 0)
        let stRel = s.statusJson()
        @Expect(stRel.contains("\"code\":0"), true)
        @Expect(stRel.contains("\"lifecycle\":\"RUNNING\""), true)

        // stop 后回到 STOPPED，再次 start 必须成功（幂等生命周期）
        let rcStop = s.stop(4, 2000)
        @Expect(rcStop, 0)
        let stStop = s.statusJson()
        @Expect(stStop.contains("\"state\":\"stopped\""), true)
        @Expect(stStop.contains("\"lifecycle\":\"STOPPED\""), true)
        @Expect(stStop.contains("\"code\":0"), true)

        // 停止状态下 reload 被拒绝
        let rcRelStopped = s.reload(flat2.toArray(), 5)
        @Expect(rcRelStopped, -1)
        @Expect(s.statusJson().contains("\"code\":1001"), true)

        let rcRestart = s.start(flat2.toArray(), 6)
        @Expect(rcRestart, 0)
        let stRestart = s.statusJson()
        @Expect(stRestart.contains("\"state\":\"running\""), true)
        @Expect(stRestart.contains("\"lifecycle\":\"RUNNING\""), true)

        let rcStop2 = s.stop(7, 2000)
        @Expect(rcStop2, 0)

        // 非法扁平 JSON 启动失败进入 FAILED，之后仍可重试合法配置
        let rcBadStart = s.start(badFlat.toArray(), 8)
        @Expect(rcBadStart, -3)
        let stBadStart = s.statusJson()
        @Expect(stBadStart.contains("\"state\":\"failed\""), true)
        @Expect(stBadStart.contains("\"lifecycle\":\"FAILED\""), true)
        @Expect(stBadStart.contains("\"code\":1002"), true)
        let rcRecover = s.start(flat.toArray(), 9)
        @Expect(rcRecover, 0)
        let rcStop3 = s.stop(10, 2000)
        @Expect(rcStop3, 0)

        // C-57 内存收缩接口可达
        let rep = s.shrinkMemory(false)
        @Expect(rep.usedHeapAfter >= 0, true)
        s.destroy()
        @Expect(s.statusJson().contains("\"state\":\"destroyed\""), true)
    }
}
