package raana_clash

import std.fs
import std.unittest.*
import std.unittest.testmacro.*
import mutsumi_contract.{decodeYamlProxySpecs, decodeYamlRulePayload}

@Test
public class BatchBTypedSpecsTests {
    @TestCase
    public func testTypedHooksProxySpecsAndRulePayload() {
        registerProviderCodecs()
        let proxyYaml = """
proxies:
  - name: "Sub-SS"
    type: ss
    server: 198.51.100.10
    port: 8388
    cipher: aes-128-gcm
    password: secret
    udp: true
"""
        let opt = decodeYamlProxySpecs(proxyYaml)
        @Expect(opt.isSome(), true)
        let list = opt.getOrThrow()
        @Expect(list.size, 1)
        @Expect(list[0].name, "Sub-SS")
        @Expect(list[0].proxyType, "ss")
        @Expect(list[0].port, 8388)
        @Expect(list[0].udp, true)

        let noProxiesYaml = "mixed-port: 7890\n"
        @Expect(decodeYamlProxySpecs(noProxiesYaml).isNone(), true)

        let ruleYaml = """
rules:
  - DOMAIN,fallback.example.test
payload:
  - DOMAIN-SUFFIX,preferred.example.test
  - IP-CIDR,192.0.2.0/24
"""
        let items = decodeYamlRulePayload(ruleYaml)
        @Expect(items.size, 2)
        @Expect(items[0], "DOMAIN-SUFFIX,preferred.example.test")
        @Expect(items[1], "IP-CIDR,192.0.2.0/24")

        let rulesOnlyYaml = "rules:\n  - DOMAIN,only-rules.example.test\n"
        let items2 = decodeYamlRulePayload(rulesOnlyYaml)
        @Expect(items2.size, 1)
        @Expect(items2[0], "DOMAIN,only-rules.example.test")
    }

    @TestCase
    public func testProvidersListenersAndSsConfigSnapshotV2Roundtrip() {
        let cachePath = "/tmp/raana_clash_batch_b_v2_test.json"
        try { if (fs.exists(cachePath)) { fs.remove(cachePath) } } catch (_: Exception) {}
        try {
            let yaml = """
mixed-port: 7890
ss-config: '{"enable":true,"listen":":18388","cipher":"aes-128-gcm","password":"ss-pw","udp":true,"simple-obfs":{"enable":true,"mode":"http"}}'
proxy-providers:
  p_inline:
    type: inline
    filter: "HK"
    exclude-type: "ssr"
    dialer-proxy: "relay-1"
    health-check:
      enable: true
      url: "https://www.gstatic.com/generate_204"
      interval: 120
      lazy: false
    override:
      additional-prefix: "[PRE] "
      additional-suffix: " [SUF]"
      tfo: true
      udp: true
      skip-cert-verify: true
      proxy-name:
        - pattern: "HK-([0-9]+)"
          target: "HongKong-$1"
    header:
      User-Agent:
        - "clash-test/1.0"
    payload:
      - name: "HK-01"
        type: ss
        server: 198.51.100.20
        port: 8388
        cipher: aes-128-gcm
        password: pw1
rule-providers:
  r_inline:
    type: inline
    behavior: domain
    format: yaml
    interval: 300
    payload:
      - "+.example.test"
      - "+.sub.example.test"
listeners:
  - name: "mixed-in"
    type: mixed
    listen: 127.0.0.1
    port: "17890"
    udp: true
    users:
      - username: u1
        password: p1
  - name: "tunnel-in"
    type: tunnel
    listen: 127.0.0.1
    port: "17891"
    network:
      - tcp
      - udp
    target: 192.0.2.1:443
  - name: "vless-in"
    type: vless
    listen: 127.0.0.1
    port: "17892"
    users:
      - username: vu
        uuid: 00000000-0000-0000-0000-000000000002
        flow: xtls-rprx-vision
    reality-config:
      dest: example.test:443
      private-key: priv
      short-id: ["abcd"]
      server-names: ["example.test"]
  - name: "ss-in"
    type: shadowsocks
    listen: 127.0.0.1
    port: "17893"
    cipher: aes-128-gcm
    password: pw2
    udp: true
    simple-obfs:
      enable: true
      mode: tls
"""
            let bytes = yaml.toArray()
            let (cfg1, err1, hit1) = UnmarshalClashConfigWithCache(bytes, cachePath)
            @Expect(err1.isNone(), true)
            @Expect(hit1, false)
            @Expect(cfg1.ProxyProvider.contains("p_inline"), true)
            @Expect(cfg1.RuleProvider.contains("r_inline"), true)
            @Expect(cfg1.Listeners.size, 4)
            @Expect(cfg1.ShadowSocksSpec.isSome(), true)

            let (cfg2, err2, hit2) = UnmarshalClashConfigWithCache(bytes, cachePath)
            @Expect(err2.isNone(), true)
            @Expect(hit2, true)

            let pp = cfg2.ProxyProvider.get("p_inline").getOrThrow()
            @Expect(pp.providerType, "inline")
            @Expect(pp.filter, "HK")
            @Expect(pp.dialerProxy, "relay-1")
            @Expect(pp.healthCheck.enable, true)
            @Expect(pp.healthCheck.interval, 120)
            @Expect(pp.healthCheck.lazy, false)
            @Expect(pp.overrideSpec.additionalPrefix.getOrThrow(), "[PRE] ")
            @Expect(pp.overrideSpec.additionalSuffix.getOrThrow(), " [SUF]")
            @Expect(pp.overrideSpec.tfo.getOrThrow(), true)
            @Expect(pp.overrideSpec.proxyName.size, 1)
            @Expect(pp.overrideSpec.proxyName[0].target, "HongKong-$1")
            @Expect(pp.payload.size, 1)
            @Expect(pp.payload[0].name, "HK-01")
            @Expect(pp.header.get("User-Agent").getOrThrow()[0], "clash-test/1.0")

            let rp = cfg2.RuleProvider.get("r_inline").getOrThrow()
            @Expect(rp.providerType, "inline")
            @Expect(rp.behavior, "domain")
            @Expect(rp.format, "yaml")
            @Expect(rp.payload.size, 2)

            @Expect(cfg2.Listeners.size, 4)
            @Expect(cfg2.Listeners[0].listenerType, "mixed")
            @Expect(cfg2.Listeners[0].authUsers.size, 1)
            @Expect(cfg2.Listeners[1].listenerType, "tunnel")
            @Expect(cfg2.Listeners[1].network.size, 2)
            @Expect(cfg2.Listeners[2].listenerType, "vless")
            @Expect(cfg2.Listeners[2].typedUsers[0].flow, "xtls-rprx-vision")
            @Expect(cfg2.Listeners[2].realityConfig.serverNames[0], "example.test")
            @Expect(cfg2.Listeners[3].listenerType, "shadowsocks")
            @Expect(cfg2.Listeners[3].simpleObfs.mode, "tls")

            let ssSpec = cfg2.ShadowSocksSpec.getOrThrow()
            @Expect(ssSpec.enable, true)
            @Expect(ssSpec.listen, ":18388")
            @Expect(ssSpec.simpleObfs.mode, "http")
        } finally {
            try { if (fs.exists(cachePath)) { fs.remove(cachePath) } } catch (_: Exception) {}
            try { if (fs.exists("${cachePath}.tmp")) { fs.remove("${cachePath}.tmp") } } catch (_: Exception) {}
        }
    }
}
