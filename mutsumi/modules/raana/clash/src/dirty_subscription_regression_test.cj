package raana_clash

import std.collection.ArrayList
import std.unittest.*
import std.unittest.testmacro.*

@Test
public class DirtySubscriptionRegressionTests {
    @TestCase
    public func testBomCrlfCommentsAndMixedAliases() {
        let bom: Array<Byte> = [0xEF, 0xBB, 0xBF]
        let body = "# Airport generated subscription\r\n" +
            "\r\n" +
            "---\r\n" +
            "mixed_port: \"7890\" # string port\r\n" +
            "allow_lan: YeS # mixed-case bool\r\n" +
            "ipv6: OFF\r\n" +
            "log_level: DEBUG\r\n" +
            "external_controller: \"127.0.0.1:9090\"\r\n" +
            "\r\n" +
            "Proxy:\r\n" +
            "  - name: \"HK-1\"\r\n" +
            "    type: SS\r\n" +
            "    server: hk.example.test\r\n" +
            "    port: \"8388\"\r\n" +
            "    cipher: aes-128-gcm\r\n" +
            "    password: \"pw\"\r\n" +
            "    udp: TRUE\r\n" +
            "  - name: \"JP-XHTTP\"\r\n" +
            "    type: VLESS\r\n" +
            "    server: jp.example.test\r\n" +
            "    port: 443\r\n" +
            "    uuid: 00000000-0000-0000-0000-000000000001\r\n" +
            "    network: XHTTP\r\n" +
            "    xhttp-opts:\r\n" +
            "      mode: stream-up\r\n" +
            "  - name: \"US-SPLIT\"\r\n" +
            "    type: vless\r\n" +
            "    server: us.example.test\r\n" +
            "    port: 443\r\n" +
            "    uuid: 00000000-0000-0000-0000-000000000002\r\n" +
            "    network: splithttp\r\n" +
            "    xhttp-opts:\r\n" +
            "      download-settings:\r\n" +
            "        path: /dl\r\n" +
            "\r\n" +
            "Proxy Group:\r\n" +
            "  - name: \"AUTO\"\r\n" +
            "    type: URL-TEST\r\n" +
            "    proxies:\r\n" +
            "      - HK-1\r\n" +
            "      - JP-XHTTP\r\n" +
            "      - US-SPLIT\r\n" +
            "  - name: \"MAIN\"\r\n" +
            "    type: select\r\n" +
            "    proxies:\r\n" +
            "      - AUTO\r\n" +
            "      - DIRECT\r\n" +
            "  - name: \"ALL-DIRTY\"\r\n" +
            "    type: select\r\n" +
            "    proxies:\r\n" +
            "      - JP-XHTTP\r\n" +
            "      - US-SPLIT\r\n" +
            "\r\n" +
            "Rule:\r\n" +
            "  - MATCH,MAIN\r\n"

        let buf = ArrayList<Byte>()
        for (b in bom) { buf.add(b) }
        for (b in body.toArray()) { buf.add(b) }

        let (irOpt, errOpt) = parseClashIR(buf.toArray())
        @Expect(errOpt.isNone(), true)
        let ir = irOpt.getOrThrow()

        // General normalization
        @Expect(ir.general.mixedPort, 7890)
        @Expect(ir.general.allowLan, true)
        @Expect(ir.general.ipv6, false)
        @Expect(ir.general.logLevel, "debug")
        @Expect(ir.general.externalController, "127.0.0.1:9090")

        // Proxy skipping
        @Expect(ir.report.totalProxies, 3)
        @Expect(ir.report.acceptedProxies, 1)
        @Expect(ir.report.skippedProxies.size, 2)
        @Expect(ir.proxies[0].name, "HK-1")
        @Expect(ir.proxies[0].proxyType, "ss")
        @Expect(ir.proxies[0].port, 8388)
        @Expect(ir.proxies[0].udp, true)

        // Nested group preserved, mixed group pruned, all-dirty group falls back to DIRECT
        @Expect(ir.proxyGroups.size, 3)
        @Expect(ir.proxyGroups[0].groupType, "url-test")
        @Expect(ir.proxyGroups[0].proxies.size, 1)
        @Expect(ir.proxyGroups[0].proxies[0], "HK-1")

        @Expect(ir.proxyGroups[1].proxies.size, 2)
        @Expect(ir.proxyGroups[1].proxies[0], "AUTO")
        @Expect(ir.proxyGroups[1].proxies[1], "DIRECT")

        @Expect(ir.proxyGroups[2].proxies.size, 1)
        @Expect(ir.proxyGroups[2].proxies[0], "DIRECT")
        @Expect(ir.report.prunedGroups.size, 2)
        @Expect(ir.report.prunedGroups[1].fallbackDirect, true)

        // Rules preserved
        @Expect(ir.rules.size, 1)
        @Expect(ir.rules[0], "MATCH,MAIN")
    }

    @TestCase
    public func testSpecialCharsChineseQuotesAndBackslashInSkippedNode() {
        let yamlText = """
mixed-port: 7890
proxies:
  - name: "香港节点-\\"特殊\\\\测试"
    type: vless
    server: special.example.test
    port: 443
    uuid: 00000000-0000-0000-0000-000000000003
    network: xhttp
    xhttp-opts:
      mode: stream-up
  - name: "normal-node"
    type: ss
    server: ok.example.test
    port: 443
    cipher: aes-256-gcm
    password: secret
proxy-groups:
  - name: "选择"
    type: select
    proxies:
      - normal-node
rules:
  - MATCH,选择
"""
        let (irOpt, errOpt) = parseClashIR(yamlText.toArray())
        @Expect(errOpt.isNone(), true)
        let ir = irOpt.getOrThrow()
        @Expect(ir.report.totalProxies, 2)
        @Expect(ir.report.acceptedProxies, 1)
        @Expect(ir.report.skippedProxies.size, 1)

        let js = ir.report.toJson()
        @Expect(js.contains("\"total_proxies\":2"), true)
        @Expect(js.contains("\"accepted_proxies\":1"), true)
        @Expect(js.contains("xhttp"), true)
        // Must contain properly escaped quotes/backslashes and no raw newline inside JSON string
        @Expect(!js.contains("\n"), true)
    }

    @TestCase
    public func testSyntaxErrorsAndAgeArmorFailClosed() {
        let (_, emptyErr) = parseClashIR(Array<Byte>(0, repeat: 0))
        @Expect(emptyErr.isSome(), true)

        let (_, unclosedErr) = parseClashIR("mixed-port: [7890\n".toArray())
        @Expect(unclosedErr.isSome(), true)

        let (_, badLineErr) = parseClashIR(":::\n".toArray())
        @Expect(badLineErr.isSome(), true)

        let (_, ageErr) = parseClashIR("${AgeArmorHeader}\npayload".toArray())
        @Expect(ageErr.isSome(), true)
    }

    @TestCase
    public func testFlowMapJsonStyleAndNestedOptions() {
        let yamlText = """
%YAML 1.2
---
mixed-port: 7890
geodata-mode: true
profile:
  store-selected: true
proxy-providers:
  sub1:
    type: http
    url: https://example.com/sub
rule-providers:
  reject:
    type: http
    behavior: domain
sub-rules:
  custom:
    - MATCH,DIRECT
proxies:
  - {name: "🇭🇰 [HK] 1:1", type: vless, server: a.example.com, port: 443, tls: true, network: ws, ws-opts: {path: "/ws?ed=2048", headers: {Host: "cdn.example.com"}}, alpn: ["h2", "http/1.1"]}
  - {"name":"JP-JSON","type":"ss","server":"2001:db8::1","port":8388,"cipher":"aes-128-gcm","password":"pw:1"}
  - name: "US-BLOCK"
    type: vless
    server: us.example.com
    port: 443
    uuid: 00000000-0000-0000-0000-000000000009
    tls: true
    network: ws
    alpn:
      - h2
      - http/1.1
    ws-opts:
      path: "/vless-ws"
      headers:
        Host: us-cdn.example.com
    reality-opts:
      public-key: pub123
      short-id: abcd
    client-fingerprint: null
  - {name: "SG-XHTTP", type: vless, server: sg.example.com, port: 443, network: xhttp, xhttp-opts: {mode: stream-up}}
proxy-groups:
  - {name: "FLOW-GRP", type: select, proxies: ["🇭🇰 [HK] 1:1", "JP-JSON", "US-BLOCK", "SG-XHTTP"]}
rules:
  - MATCH,FLOW-GRP
"""
        let (irOpt, errOpt) = parseClashIR(yamlText.toArray())
        @Expect(errOpt.isNone(), true)
        let ir = irOpt.getOrThrow()

        @Expect(ir.report.totalProxies, 4)
        @Expect(ir.report.acceptedProxies, 3)
        @Expect(ir.report.skippedProxies.size, 1)

        // Flow-map proxy with emoji, brackets, colon, nested ws-opts & alpn
        let hk = ir.proxies[0]
        @Expect(hk.name, "🇭🇰 [HK] 1:1")
        @Expect(hk.proxyType, "vless")
        @Expect(hk.port, 443)
        @Expect(hk.tls.enabled, true)
        @Expect(hk.network, "ws")
        @Expect(hk.ws.present, true)
        @Expect(hk.ws.path, "/ws?ed=2048")
        @Expect(hk.ws.headers.get("Host") ?? "", "cdn.example.com")
        @Expect(hk.tls.alpn.size, 2)

        // JSON-style flow-map proxy without spaces after colon + IPv6 server + colon in password
        let jp = ir.proxies[1]
        @Expect(jp.name, "JP-JSON")
        @Expect(jp.server, "2001:db8::1")
        @Expect(jp.port, 8388)
        @Expect(jp.password, "pw:1")

        // Block-style proxy with nested ws-opts, reality-opts, alpn list, and null scalar
        let us = ir.proxies[2]
        @Expect(us.name, "US-BLOCK")
        @Expect(us.ws.present, true)
        @Expect(us.ws.path, "/vless-ws")
        @Expect(us.ws.headers.get("Host") ?? "", "us-cdn.example.com")
        @Expect(us.tls.reality.present, true)
        @Expect(us.tls.reality.publicKey, "pub123")
        @Expect(us.tls.reality.shortId, "abcd")
        @Expect(us.tls.alpn.size, 2)
        @Expect(us.tls.clientFingerprint, "")

        // Flow-style proxy group pruned SG-XHTTP
        @Expect(ir.proxyGroups.size, 1)
        @Expect(ir.proxyGroups[0].name, "FLOW-GRP")
        @Expect(ir.proxyGroups[0].proxies.size, 3)
        @Expect(ir.rules.size, 1)
    }

    @TestCase
    public func testExtensionSectionsAndSingleQuotes() {
        let yamlText = """
mixed-port: 7890
proxies:
  - name: 'It''s [TW] 1:2'
    type: ss
    server: tw.example.com
    port: 443
    cipher: aes-256-gcm
    password: 'p''w#notcomment' # real comment
    extra-url: https://example.com/a:b/c
proxy-groups:
  - name: 'Main'
    type: select
    proxies:
      - 'It''s [TW] 1:2'
rules:
  - MATCH,Main
"""
        let (irOpt, errOpt) = parseClashIR(yamlText.toArray())
        @Expect(errOpt.isNone(), true)
        let ir = irOpt.getOrThrow()
        @Expect(ir.proxies.size, 1)
        @Expect(ir.proxies[0].name, "It's [TW] 1:2")
        @Expect(ir.proxies[0].password, "p'w#notcomment")
    }

    @TestCase
    public func testProxyGroupDiamondDupAndCycleBreaking() {
        // 1. Diamond DAG + duplicate ref + extension fields -> must succeed with no cycle warnings
        let diamondYaml = """
mixed-port: 7890
proxies:
  - {name: "HK-1", type: ss, server: hk.example.com, port: 443, cipher: aes-128-gcm, password: pw}
proxy-groups:
  - name: "总选择"
    type: select
    proxies:
      - "常规线路优选"
      - "自动选择"
      - "自动选择"
  - name: "常规线路优选"
    type: select
    filter: "HK"
    exclude-filter: "expired"
    proxies:
      - "自动选择"
      - "HK-1"
  - name: "自动选择"
    type: url-test
    url: http://www.gstatic.com/generate_204
    interval: 300
    proxies:
      - "HK-1"
rules:
  - MATCH,总选择
"""
        let (dOpt, dErr) = parseClashIR(diamondYaml.toArray())
        @Expect(dErr.isNone(), true)
        let d = dOpt.getOrThrow()
        @Expect(d.proxyGroups.size, 3)
        // Duplicate "自动选择" deduplicated in 总选择
        @Expect(d.proxyGroups[0].proxies.size, 2)
        @Expect(d.report.prunedGroups.size, 0)

        // 2. Mutually referencing cycle [常规线路优选, 自动选择] + self-reference -> auto-broken
        let cycleYaml = """
mixed-port: 7890
proxies:
  - {name: "HK-1", type: ss, server: hk.example.com, port: 443, cipher: aes-128-gcm, password: pw}
proxy-groups:
  - name: "常规线路优选"
    type: select
    proxies:
      - "自动选择"
      - "常规线路优选"
      - "HK-1"
  - name: "自动选择"
    type: url-test
    proxies:
      - "常规线路优选"
      - "HK-1"
  - name: "自环空组"
    type: select
    proxies:
      - "自环空组"
rules:
  - MATCH,常规线路优选
"""
        let (cOpt, cErr) = parseClashIR(cycleYaml.toArray())
        @Expect(cErr.isNone(), true)
        let c = cOpt.getOrThrow()
        @Expect(c.proxyGroups.size, 3)
        // Self-reference removed from 常规线路优选
        @Expect(!c.proxyGroups[0].proxies.contains("常规线路优选"), true)
        // Back-edge 常规线路优选 removed from 自动选择
        @Expect(!c.proxyGroups[1].proxies.contains("常规线路优选"), true)
        // Empty self-loop group fell back to DIRECT
        @Expect(c.proxyGroups[2].proxies.size, 1)
        @Expect(c.proxyGroups[2].proxies[0], "DIRECT")
        @Expect(c.report.prunedGroups.size >= 3, true)
    }

    @TestCase
    public func testProxyGroup4SpaceIndentAndColonNodeName() {
        let yamlText = """
mixed-port: 7890
proxies:
  - {name: "专线: 香港", type: ss, server: hk.example.com, port: 443, cipher: aes-128-gcm, password: pw}
proxy-groups:
    - name: "常规线路优选"
      type: select
      proxies:
          - "专线: 香港"
          - "自动选择"
    - name: "自动选择"
      type: url-test
      proxies:
          - "专线: 香港"
rules:
  - MATCH,常规线路优选
"""
        let (irOpt, errOpt) = parseClashIR(yamlText.toArray())
        @Expect(errOpt.isNone(), true)
        let ir = irOpt.getOrThrow()
        @Expect(ir.proxyGroups.size, 2)
        @Expect(ir.proxyGroups[0].name, "常规线路优选")
        @Expect(ir.proxyGroups[0].proxies.size, 2)
        @Expect(ir.proxyGroups[1].name, "自动选择")
        @Expect(ir.proxyGroups[1].proxies.size, 1)
    }

    @TestCase
    public func testBareDashFlowAnchorsNullAndUtf8Json() {
        let yamlText = """
mixed-port: 7890
external-controller: 127.0.0.1:9090
x-common: &common_ws
  tls: true
  network: ws
proxies:
  -
    name: 'Node-VLESS-Reality'
    type: vless
    server: reality.example.test
    port: 443
    uuid: 00000000-0000-0000-0000-000000000010
    tls: true
    network: tcp
    flow: xtls-rprx-vision
    reality-opts:
      public-key: dummy-pub-key
      short-id: 0123abcd
  -
    name: 'Node-VLESS-WS'
    type: vless
    server: '2403:4fc0:0:201::248'
    port: 443
    uuid: 00000000-0000-0000-0000-000000000011
    <<: *common_ws
    flow: null
    ws-opts:
      path: /ws
      headers:
        Host: ws.example.test
    smux:
      enabled: true
  -
    name: 'Node-XHTTP-1'
    type: vless
    server: x1.example.test
    port: 443
    uuid: 00000000-0000-0000-0000-000000000012
    network: xhttp
    xhttp-opts:
      path: /xhttp
      mode: stream-up
  -
    name: 'Node-HY2'
    type: hysteria2
    server: hy2.example.test
    port: 443
    ports: 20000-30000
    hop-interval: 30
    up: 0
    down: 0
    password: dummy
  -
    name: 'Node-AnyTLS'
    type: anytls
    server: any.example.test
    port: 443
    password: dummy
  - {name: "Flow-1", type: vless, server: "a.example", port: 443, ws-opts: {path: "/ws", headers: {Host: "a.example"}}}
proxy-groups:
  -
    name: '组A™-优选'
    type: select
    proxies:
      - 'Auto-Select'
      - 'Node-VLESS-Reality'
      - 'Node-VLESS-WS'
      - 'Node-XHTTP-1'
      - 'Ghost-Missing-Node'
  -
    name: 'Auto-Select'
    type: url-test
    proxies:
      - 'Node-VLESS-Reality'
      - 'Node-VLESS-WS'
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
      - 'Node-VLESS-Reality'
      - 'Node-HY2'
    url: 'https://www.gstatic.com/generate_204'
  - {name: "Flow-Group", type: select, proxies: [Flow-1, DIRECT]}
rules:
  - 'MATCH,组A™-优选'
"""
        let (irOpt, errOpt) = parseClashIR(yamlText.toArray())
        @Expect(errOpt.isNone(), true)
        let ir = irOpt.getOrThrow()

        // 6 total proxies, 1 xhttp skipped -> 5 accepted
        @Expect(ir.report.totalProxies, 6)
        @Expect(ir.report.acceptedProxies, 5)
        @Expect(ir.report.skippedProxies.size, 1)

        // Single-quoted IPv6 preserved; anchor merge applied; flow: null NOT turned into "null"
        let wsNode = ir.proxies[1]
        @Expect(wsNode.name, "Node-VLESS-WS")
        @Expect(wsNode.server, "2403:4fc0:0:201::248")
        @Expect(wsNode.tls.enabled, true)
        @Expect(wsNode.network, "ws")
        @Expect(wsNode.flow, "")
        @Expect(wsNode.ws.present, true)
        @Expect(wsNode.ws.path, "/ws")
        @Expect(wsNode.ws.headers.get("Host") ?? "", "ws.example.test")
        @Expect(wsNode.smux.present, true)
        @Expect(wsNode.smux.enabled, true)

        // Reality node strongly typed
        let realityNode = ir.proxies[0]
        @Expect(realityNode.flow, "xtls-rprx-vision")
        @Expect(realityNode.tls.reality.present, true)
        @Expect(realityNode.tls.reality.publicKey, "dummy-pub-key")
        @Expect(realityNode.tls.reality.shortId, "0123abcd")

        // Hysteria2 ports + hop-interval + defaults strongly typed
        let hy2Node = ir.proxies[2]
        @Expect(hy2Node.name, "Node-HY2")
        @Expect(hy2Node.hysteria2.ports, "20000-30000")
        @Expect(hy2Node.hysteria2.hopInterval, "30")
        @Expect(hy2Node.hysteria2.up, "0")
        @Expect(hy2Node.hysteria2.down, "0")

        // AnyTLS strongly typed
        let anyTlsNode = ir.proxies[3]
        @Expect(anyTlsNode.name, "Node-AnyTLS")
        @Expect(anyTlsNode.anyTls.idleSessionCheckInterval, 30)
        @Expect(anyTlsNode.anyTls.idleSessionTimeout, 30)

        // Flow-1 node parsed with nested ws-opts.headers
        @Expect(ir.proxies[4].name, "Flow-1")
        @Expect(ir.proxies[4].ws.present, true)
        @Expect(ir.proxies[4].ws.headers.get("Host") ?? "", "a.example")

        // All 8 proxy-groups preserved with exact names (zero swallowing/merging)
        @Expect(ir.proxyGroups.size, 8)
        @Expect(ir.proxyGroups[0].name, "组A™-优选")
        @Expect(ir.proxyGroups[1].name, "Auto-Select")
        @Expect(ir.proxyGroups[2].name, "Select-1")
        @Expect(ir.proxyGroups[3].name, "Select-2")
        @Expect(ir.proxyGroups[4].name, "Select-3")
        @Expect(ir.proxyGroups[5].name, "Select-4")
        @Expect(ir.proxyGroups[6].name, "🌟 原生家宽优选")
        @Expect(ir.proxyGroups[7].name, "Flow-Group")

        // Dangling ref & skipped xhttp both pruned from group 0
        @Expect(!ir.proxyGroups[0].proxies.contains("Ghost-Missing-Node"), true)
        @Expect(!ir.proxyGroups[0].proxies.contains("Node-XHTTP-1"), true)
        @Expect(ir.proxyGroups[0].proxies.size, 3)

        // UTF-8 lossless JSON escaping for Chinese, ™, and Emoji
        let js = ir.report.toJson()
        @Expect(js.contains("组A™-优选"), true)
    }

    @TestCase
    public func testStronglyTypedProtocolOptions() {
        let yamlText = """
mixed-port: 7890
proxies:
  - name: "ss-obfs"
    type: ss
    server: ss.example.test
    port: 8388
    cipher: aes-128-gcm
    password: pw
    plugin: obfs
    plugin-opts:
      mode: tls
      host: cdn.example.test
      mux: false
      version: 3
  - name: "trojan-ss"
    type: trojan
    server: tj.example.test
    port: 443
    password: pw
    sni: tj.example.test
    ss-opts:
      enabled: true
      method: aes-128-gcm
      password: ss-pw
  - name: "vmess-grpc"
    type: vmess
    server: vm.example.test
    port: 443
    uuid: 00000000-0000-0000-0000-000000000020
    alterId: 2
    cipher: auto
    network: grpc
    tls: true
    grpc-opts:
      grpc-service-name: svc-a
      ping-interval: 15
    smux:
      enabled: true
      protocol: h2mux
      max-connections: 4
      brutal-opts:
        enabled: true
        up: "50 Mbps"
        down: "200 Mbps"
  - name: "hy2-default-port"
    type: hysteria2
    server: hy.example.test
    password: pw
    ports: 30000-40000
    hop-interval: 15
    obfs: salamander
    obfs-password: obfspw
proxy-groups:
  - name: "G1"
    type: select
    default-selected: "ss-obfs"
    proxies: [ss-obfs, trojan-ss, vmess-grpc, hy2-default-port]
rules:
  - MATCH,G1
"""
        let (irOpt, errOpt) = parseClashIR(yamlText.toArray())
        @Expect(errOpt.isNone(), true)
        let ir = irOpt.getOrThrow()
        @Expect(ir.proxies.size, 4)

        let ss = ir.proxies[0]
        @Expect(ss.plugin, "obfs")
        @Expect(ss.ssPlugin.mode, "tls")
        @Expect(ss.ssPlugin.host, "cdn.example.test")
        @Expect(ss.ssPlugin.mux, false)
        @Expect(ss.ssPlugin.version, 3)

        let tj = ir.proxies[1]
        @Expect(tj.trojanSs.enabled, true)
        @Expect(tj.trojanSs.method, "aes-128-gcm")
        @Expect(tj.trojanSs.password, "ss-pw")

        let vm = ir.proxies[2]
        @Expect(vm.alterId, 2)
        @Expect(vm.grpc.present, true)
        @Expect(vm.grpc.grpcServiceName, "svc-a")
        @Expect(vm.grpc.pingInterval, 15)
        @Expect(vm.smux.enabled, true)
        @Expect(vm.smux.protocol, "h2mux")
        @Expect(vm.smux.maxConnections, 4)
        @Expect(vm.smux.brutal.enabled, true)
        @Expect(vm.smux.brutal.up, "50 Mbps")
        @Expect(vm.smux.brutal.down, "200 Mbps")

        let hy = ir.proxies[3]
        @Expect(hy.hasPort, false)
        @Expect(hy.hasUdp, false)
        @Expect(hy.hysteria2.ports, "30000-40000")
        @Expect(hy.hysteria2.hopInterval, "15")
        @Expect(hy.hysteria2.obfs, "salamander")
        @Expect(hy.hysteria2.obfsPassword, "obfspw")

        @Expect(ir.proxyGroups[0].defaultSelected, "ss-obfs")
    }
}



