package mortis_ctl.embed

import mortis_ctl.config
import std.unittest.*
import std.unittest.testmacro.*

@Test
class SkipUnsupportedProxyTest {
    @TestCase
    func testSkipVlessXhttpAndPruneGroupRefs() {
        let yaml = """
mixed-port: 17890
mode: rule
log-level: warning
proxies:
  - name: "ok-ss"
    type: ss
    server: 127.0.0.1
    port: 8388
    cipher: aes-128-gcm
    password: "secret"
  - name: "bad-xhttp"
    type: vless
    server: example.com
    port: 443
    uuid: 00000000-0000-0000-0000-000000000000
    network: xhttp
    tls: true
    xhttp-opts:
      mode: stream-up
proxy-groups:
  - name: "PROXY"
    type: select
    proxies:
      - "bad-xhttp"
      - "ok-ss"
      - "DIRECT"
  - name: "ONLY-BAD"
    type: select
    proxies:
      - "bad-xhttp"
rules:
  - MATCH,PROXY
"""
        let (cfgOpt, errOpt) = config.Parse(yaml.toArray())
        if (let Some(e) <- errOpt) {
            println("UNEXPECTED PARSE ERR: ${e.message}")
        }
        @Assert(errOpt.isNone(), true)
        let cfg = cfgOpt.getOrThrow()
        @Assert(cfg.Proxies.contains("ok-ss"), true)
        @Assert(cfg.Proxies.contains("bad-xhttp"), false)
        @Assert(cfg.Proxies.contains("PROXY"), true)
        @Assert(cfg.Proxies.contains("ONLY-BAD"), true)

        let s = createSession()
        let st = s.statusJson()
        @Assert(st.contains("\"skipped_proxies\":1"), true)
        @Assert(st.contains("\"pruned_groups\":2"), true)
        s.destroy()
    }

    @TestCase
    func testBareDashEndToEndStartAndUtf8StatusJson() {
        let esc = jsonEsc("🌟 原生家宽优选 组A™-优选 \"ok\"")
        @Assert(esc.contains("🌟 原生家宽优选"), true)
        @Assert(esc.contains("组A™-优选"), true)
        @Assert(esc.contains("\\\"ok\\\""), true)

        let yaml = """
mixed-port: 17891
external-controller: 127.0.0.1:19091
mode: rule
log-level: warning
proxies:
  -
    name: 'Node-SS-1'
    type: ss
    server: 127.0.0.1
    port: 8388
    cipher: aes-128-gcm
    password: 'dummy'
  -
    name: 'Node-XHTTP-1'
    type: vless
    server: x1.example.test
    port: 443
    uuid: 00000000-0000-0000-0000-000000000001
    network: xhttp
    xhttp-opts:
      path: /xhttp
  -
    name: 'Node-VLESS-WS'
    type: vless
    server: '2403:4fc0:0:201::248'
    port: 443
    uuid: 00000000-0000-0000-0000-000000000002
    tls: true
    network: ws
    flow: null
    ws-opts:
      path: /ws
      headers:
        Host: ws.example.test
proxy-groups:
  -
    name: '组A™-优选'
    type: select
    proxies:
      - 'Auto-Select'
      - 'Node-SS-1'
      - 'Node-XHTTP-1'
      - 'Ghost-Missing'
  -
    name: 'Auto-Select'
    type: url-test
    proxies:
      - 'Node-SS-1'
    url: 'https://www.gstatic.com/generate_204'
    interval: 300
  -
    name: 'Select-1'
    type: select
    proxies:
      - '组A™-优选'
  -
    name: 'Select-2'
    type: select
    proxies:
      - '组A™-优选'
  -
    name: 'Select-3'
    type: select
    proxies:
      - '组A™-优选'
  -
    name: 'Select-4'
    type: select
    proxies:
      - '组A™-优选'
  -
    name: '🌟 原生家宽优选'
    type: url-test
    proxies:
      - 'Node-SS-1'
    url: 'https://www.gstatic.com/generate_204'
rules:
  - 'MATCH,组A™-优选'
"""
        let s = createSession()
        let rc = s.start(yaml.toArray(), 1)
        if (rc != 0) {
            println("UNEXPECTED START ERR: ${s.statusJson()}")
        }
        @Assert(rc, 0)
        let _ = s.stop(2, 1000)
        s.destroy()
    }

    @TestCase
    func testBuildTimeBadNodeSkippedAndGroupFallback() {
        let yaml = """
mixed-port: 17892
external-controller: 127.0.0.1:19092
mode: rule
log-level: warning
proxies:
  - name: "ok-node"
    type: ss
    server: 127.0.0.1
    port: 8388
    cipher: aes-128-gcm
    password: "secret"
  - name: "bad-cipher-node"
    type: ss
    server: 127.0.0.1
    port: 8389
    cipher: nonexistent-cipher-xyz
    password: "secret"
proxy-groups:
  - name: "MIXED-GRP"
    type: select
    proxies:
      - "bad-cipher-node"
      - "ok-node"
  - name: "ONLY-BAD-BUILD"
    type: select
    proxies:
      - "bad-cipher-node"
rules:
  - MATCH,MIXED-GRP
"""
        let s = createSession()
        let rc = s.start(yaml.toArray(), 1)
        if (rc != 0) {
            println("UNEXPECTED BUILD-TOLERANCE ERR: ${s.statusJson()}")
        }
        @Assert(rc, 0)
        let st = s.statusJson()
        @Assert(st.contains("\"skipped_proxies\":1"), true)
        let _ = s.stop(2, 1000)
        s.destroy()
    }
}


