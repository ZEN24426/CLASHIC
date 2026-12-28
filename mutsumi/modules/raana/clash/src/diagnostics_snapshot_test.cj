package raana_clash

import std.fs
import std.time.MonoTime
import std.unittest.*
import std.unittest.testmacro.*

@Test
public class DiagnosticsAndSnapshotTests {
    @TestCase
    public func testRedactSensitiveTextAndDiagnosticBundle() {
        let raw = """
proxies:
  - name: "节点A™ 🚀"
    type: vless
    server: secret-node.example-airport.test
    port: 443
    uuid: 11111111-2222-3333-4444-555555555555
    password: "super-secret-password"
    servername: sni.hidden-cdn.test
    host: edge.hidden-cdn.test
    sni: tls.hidden-cdn.test
    network: xhttp
    ws-opts:
      path: /ws/abcdef123456?token=xyz999
    reality-opts:
      public-key: pubkey_SECRET_987654
      short-id: deadbeef01
    token: bearer-secret-tok
    private-key: privkey-secret-pem
    psk: psk-secret-val
    auth: auth-secret-val
  - name: "ip-check"
    type: ss
    server: 203.0.113.42
    port: 8388
error at line 12: dial 2001:db8::99:443 failed for 198.51.100.7 (127.0.0.1 ok)
"""
        let red = redactSensitiveText(raw)
        // Sensitive values must be masked
        @Expect(!red.contains("11111111-2222-3333-4444-555555555555"), true)
        @Expect(!red.contains("super-secret-password"), true)
        @Expect(!red.contains("secret-node.example-airport.test"), true)
        @Expect(!red.contains("sni.hidden-cdn.test"), true)
        @Expect(!red.contains("edge.hidden-cdn.test"), true)
        @Expect(!red.contains("tls.hidden-cdn.test"), true)
        @Expect(!red.contains("abcdef123456"), true)
        @Expect(!red.contains("xyz999"), true)
        @Expect(!red.contains("pubkey_SECRET_987654"), true)
        @Expect(!red.contains("deadbeef01"), true)
        @Expect(!red.contains("bearer-secret-tok"), true)
        @Expect(!red.contains("privkey-secret-pem"), true)
        @Expect(!red.contains("psk-secret-val"), true)
        @Expect(!red.contains("auth-secret-val"), true)
        @Expect(!red.contains("203.0.113.42"), true)
        @Expect(!red.contains("198.51.100.7"), true)
        @Expect(!red.contains("2001:db8::99"), true)

        // Structure, protocol, port, line number, loopback, and UTF-8 must remain intact
        @Expect(red.contains("type: vless"), true)
        @Expect(red.contains("network: xhttp"), true)
        @Expect(red.contains("port: 443"), true)
        @Expect(red.contains("line 12"), true)
        @Expect(red.contains("127.0.0.1"), true)
        @Expect(red.contains("节点A™ 🚀"), true)
        @Expect(red.contains("/ws/<redacted-path>?<redacted>"), true)

        // Diagnostic bundle JSON on malformed YAML with tab indent
        let badYaml = "mixed-port: 7890\npassword: my-real-pw\n\tbad_tab: true\n"
        let (_, errOpt) = parseClashIR(badYaml.toArray())
        @Expect(errOpt.isSome(), true)
        let errMsg = errOpt.getOrThrow().message
        @Expect(errMsg.contains("yaml_parse"), true)
        @Expect(errMsg.contains("line 3"), true)

        let repJson = GetLatestReportJson()
        @Expect(repJson.contains("\"diagnostic\":{"), true)
        @Expect(repJson.contains("\"format_version\":\"1.0\""), true)
        @Expect(repJson.contains("\"stage\":\"yaml_parse\""), true)
        @Expect(repJson.contains("\"location\":\"line 3\""), true)
        @Expect(!repJson.contains("my-real-pw"), true)
    }

    @TestCase
    public func testIrSnapshotCacheHitMissAndCorruptionFallback() {
        let cachePath = "/tmp/raana_clash_ir_snapshot_unit_test.json"
        try { if (fs.exists(cachePath)) { fs.remove(cachePath) } } catch (_: Exception) {}
        try {
            let yaml = """
mixed-port: 7890
allow-lan: true
external-controller: 127.0.0.1:9090
dns:
  enable: true
  enhanced-mode: fake-ip
  nameserver: [223.5.5.5]
tun:
  enable: true
  stack: mixed
  mtu: 1500
proxies:
  - name: "节点-SS"
    type: ss
    server: 198.51.100.1
    port: 8388
    cipher: aes-128-gcm
    password: pw1
  - name: "bad-xhttp"
    type: vless
    server: 198.51.100.2
    port: 443
    uuid: 00000000-0000-0000-0000-000000000001
    network: xhttp
    xhttp-opts:
      download-settings:
        path: /dl
proxy-groups:
  - name: "MAIN"
    type: select
    proxies: ["节点-SS", "bad-xhttp"]
rules:
  - DOMAIN-SUFFIX,example.test,MAIN
  - MATCH,MAIN
"""
            let bytes = yaml.toArray()
            // 1. Cold miss -> writes snapshot
            let (cfg1, err1, hit1) = UnmarshalClashConfigWithCache(bytes, cachePath)
            @Expect(err1.isNone(), true)
            @Expect(hit1, false)
            @Expect(fs.exists(cachePath), true)
            @Expect(cfg1.MixedPort, 7890)
            @Expect(cfg1.Proxy.size, 1)
            @Expect(cfg1.Rule.size, 2)

            // 2. Warm hit -> skips YAML parse, exact equivalence
            let (cfg2, err2, hit2) = UnmarshalClashConfigWithCache(bytes, cachePath)
            @Expect(err2.isNone(), true)
            @Expect(hit2, true)
            @Expect(cfg2.MixedPort, cfg1.MixedPort)
            @Expect(cfg2.AllowLan, true)
            @Expect(cfg2.DNS.Enable, true)
            @Expect(cfg2.DNS.EnhancedMode, "fake-ip")
            @Expect(cfg2.Tun.Enable, true)
            @Expect(cfg2.Tun.MTU, UInt32(1500))
            @Expect(cfg2.Proxy.size, 1)
            @Expect(cfg2.Proxy[0].name, "节点-SS")
            @Expect(cfg2.Proxy[0].cipher, "aes-128-gcm")
            @Expect(cfg2.ProxyGroup.size, 1)
            @Expect(cfg2.ProxyGroup[0].proxies.size, 1)
            @Expect(cfg2.Rule.size, 2)
            @Expect(GetLatestReport().skippedProxies.size, 1)

            // 3. Single-byte change -> SHA-256 mismatch -> re-parse
            let modified = yaml.replace("7890", "7891").toArray()
            let (cfg3, err3, hit3) = UnmarshalClashConfigWithCache(modified, cachePath)
            @Expect(err3.isNone(), true)
            @Expect(hit3, false)
            @Expect(cfg3.MixedPort, 7891)

            // 4. Legacy schema_version=2 -> safe fallback & atomic rewrite to schema_version=3
            let legacyV2 = String.fromUtf8(fs.File.readFrom(cachePath))
                .replace("\"schema_version\":3", "\"schema_version\":2")
            fs.File.writeTo(cachePath, legacyV2.toArray())
            let (cfg4, err4, hit4) = UnmarshalClashConfigWithCache(modified, cachePath)
            @Expect(err4.isNone(), true)
            @Expect(hit4, false)
            @Expect(cfg4.MixedPort, 7891)
            let rewritten = String.fromUtf8(fs.File.readFrom(cachePath))
            @Expect(rewritten.contains("\"schema_version\":3"), true)

            // 5. Corrupt JSON -> safe fallback without crashing
            fs.File.writeTo(cachePath, "{not-valid-json".toArray())
            let (cfg5, err5, hit5) = UnmarshalClashConfigWithCache(modified, cachePath)
            @Expect(err5.isNone(), true)
            @Expect(hit5, false)
            @Expect(cfg5.MixedPort, 7891)
        } finally {
            try { if (fs.exists(cachePath)) { fs.remove(cachePath) } } catch (_: Exception) {}
            try { if (fs.exists("${cachePath}.tmp")) { fs.remove("${cachePath}.tmp") } } catch (_: Exception) {}
        }
    }

    @TestCase
    public func testLargeSubscription200Nodes3000RulesColdVsCacheBenchmark() {
        let cachePath = "/tmp/raana_clash_ir_bench_snapshot.json"
        try { if (fs.exists(cachePath)) { fs.remove(cachePath) } } catch (_: Exception) {}
        try {
            let sb = StringBuilder()
            sb.append("mixed-port: 7890\nexternal-controller: 127.0.0.1:9090\nmode: rule\nproxies:\n")
            var i: Int64 = 0
            while (i < 200) {
                if (i % 10 == 0) {
                    sb.append("  - name: \"xhttp-${i}\"\n    type: vless\n    server: 198.51.100.${(i % 250) + 1}\n    port: 443\n    uuid: 00000000-0000-0000-0000-000000000001\n    network: xhttp\n")
                } else {
                    sb.append("  - name: \"node-${i}\"\n    type: ss\n    server: 203.0.113.${(i % 250) + 1}\n    port: ${10000 + i}\n    cipher: aes-256-gcm\n    password: \"pass-${i}\"\n")
                }
                i += 1
            }
            sb.append("proxy-groups:\n")
            var gi: Int64 = 0
            while (gi < 10) {
                sb.append("  - name: \"GROUP-${gi}\"\n    type: select\n    proxies:\n      - node-${gi * 10 + 1}\n      - xhttp-${gi * 10}\n")
                gi += 1
            }
            sb.append("rules:\n")
            var ri: Int64 = 0
            while (ri < 3000) {
                sb.append("  - DOMAIN-SUFFIX,sub${ri}.example-benchmark-domain.test,GROUP-${ri % 10}\n")
                ri += 1
            }
            sb.append("  - MATCH,GROUP-0\n")
            let bytes = sb.toString().toArray()

            let tCold0 = MonoTime.now()
            let (c1, e1, h1) = UnmarshalClashConfigWithCache(bytes, cachePath)
            let coldNs = (MonoTime.now() - tCold0).toNanoseconds()

            let tHit0 = MonoTime.now()
            let (c2, e2, h2) = UnmarshalClashConfigWithCache(bytes, cachePath)
            let hitNs = (MonoTime.now() - tHit0).toNanoseconds()

            let snapBytes = fs.File.readFrom(cachePath).size
            println("[ir cache bench] yaml=${bytes.size}B snap=${snapBytes}B skipped=${GetLatestReport().skippedProxies.size} | cold=${coldNs / 1000000}.${(coldNs % 1000000) / 100000}ms | hit=${hitNs / 1000000}.${(hitNs % 1000000) / 100000}ms")
            @Expect(e1.isNone(), true)
            @Expect(h1, false)
            @Expect(e2.isNone(), true)
            @Expect(h2, true)
            @Expect(c2.Proxy.size, 200)
            @Expect(GetLatestReport().skippedProxies.size, 0)
            @Expect(c2.Rule.size, 3001)
        } finally {
            try { if (fs.exists(cachePath)) { fs.remove(cachePath) } } catch (_: Exception) {}
            try { if (fs.exists("${cachePath}.tmp")) { fs.remove("${cachePath}.tmp") } } catch (_: Exception) {}
        }
    }
}
