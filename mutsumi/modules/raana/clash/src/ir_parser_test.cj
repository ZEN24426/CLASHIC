package raana_clash

import std.collection.ArrayList
import std.time.MonoTime
import std.unittest.*
import std.unittest.testmacro.*

@Test
public class ClashIRParserTests {
    @TestCase
    public func testFullFieldsAndLegacyAliases() {
        let yamlText = """
mixed_port: 7890
port: 7891
socks-port: 7892
allow_lan: true
bind-address: "127.0.0.1"
mode: Rule
log_level: Warning
ipv6: false
unified-delay: true
tcp-concurrent: true
external_controller: "127.0.0.1:9090"
secret: "s3cr3t"
dns:
  enable: true
  ipv6: false
  listen: 0.0.0.0:1053
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  default-nameserver:
    - 223.5.5.5
    - 119.29.29.29
  nameserver:
    - https://dns.alidns.com/dns-query
  fallback: [1.1.1.1, 8.8.8.8]
  fake-ip-filter:
    - "*.lan"
tun:
  enable: true
  stack: mixed
  device: Meta
  auto-route: true
  mtu: 1500
  strict-route: true
  dns-hijack:
    - any:53
sniffer:
  enable: true
  force-dns-mapping: true
  parse-pure-ip: true
  override-destination: true
  force-domain:
    - "+.v2ex.com"
  skip-domain:
    - "Mijia Cloud"
hosts:
  "router.lan": "192.168.1.1"
Proxy:
  - name: "ok-ss"
    type: ss
    server: 1.2.3.4
    port: 443
    cipher: aes-128-gcm
    password: secret
    udp: true
  - name: "dirty-xhttp"
    type: vless
    server: 5.6.7.8
    port: 443
    uuid: 00000000-0000-0000-0000-000000000000
    network: xhttp
    xhttp-opts:
      mode: stream-up
Proxy Group:
  - name: "MAIN"
    type: select
    proxies:
      - ok-ss
      - dirty-xhttp
  - name: "FAST"
    type: url-test
    url: http://www.gstatic.com/generate_204
    interval: 300
    tolerance: 50
    lazy: true
    proxies:
      - ok-ss
      - dirty-xhttp
  - name: "FB"
    type: fallback
    interval: 600
    proxies:
      - dirty-xhttp
  - name: "LB"
    type: load-balance
    strategy: round-robin
    proxies: [ok-ss, dirty-xhttp]
Rule:
  - DOMAIN-SUFFIX,google.com,MAIN
  - MATCH,FAST
"""
        let (irOpt, errOpt) = parseClashIR(yamlText.toArray())
        @Expect(errOpt.isNone(), true)
        let ir = irOpt.getOrThrow()

        // General + aliases
        @Expect(ir.general.mixedPort, 7890)
        @Expect(ir.general.port, 7891)
        @Expect(ir.general.socksPort, 7892)
        @Expect(ir.general.allowLan, true)
        @Expect(ir.general.bindAddress, "127.0.0.1")
        @Expect(ir.general.mode, "rule")
        @Expect(ir.general.logLevel, "warning")
        @Expect(ir.general.ipv6, false)
        @Expect(ir.general.unifiedDelay, true)
        @Expect(ir.general.tcpConcurrent, true)
        @Expect(ir.general.externalController, "127.0.0.1:9090")
        @Expect(ir.general.secret, "s3cr3t")
        @Expect(ir.normalizedAliases.size >= 7, true)

        // DNS
        @Expect(ir.dns.enable, true)
        @Expect(ir.dns.listen, "0.0.0.0:1053")
        @Expect(ir.dns.enhancedMode, "fake-ip")
        @Expect(ir.dns.defaultNameserver.size, 2)
        @Expect(ir.dns.nameserver.size, 1)
        @Expect(ir.dns.fallback.size, 2)
        @Expect(ir.dns.fakeIpFilter.size, 1)

        // TUN & Sniffer & Hosts
        @Expect(ir.tun.enable, true)
        @Expect(ir.tun.stack, "mixed")
        @Expect(ir.tun.mtu, 1500)
        @Expect(ir.tun.dnsHijack.size, 1)
        @Expect(ir.sniffer.enable, true)
        @Expect(ir.sniffer.forceDomain.size, 1)
        @Expect(ir.sniffer.skipDomain.size, 1)
        @Expect(ir.hosts.size, 1)
        @Expect(ir.hosts[0].domain, "router.lan")
        @Expect(ir.hosts[0].value, "192.168.1.1")

        // Proxies & skip
        @Expect(ir.proxies.size, 1)
        @Expect(ir.proxies[0].name, "ok-ss")
        @Expect(ir.skippedProxyNames.contains("dirty-xhttp"), true)

        // Proxy groups (4 types, pruned & DIRECT fallback)
        @Expect(ir.proxyGroups.size, 4)
        @Expect(ir.proxyGroups[0].groupType, "select")
        @Expect(ir.proxyGroups[0].proxies.size, 1)
        @Expect(ir.proxyGroups[0].proxies[0], "ok-ss")

        @Expect(ir.proxyGroups[1].groupType, "url-test")
        @Expect(ir.proxyGroups[1].interval, 300)
        @Expect(ir.proxyGroups[1].tolerance, UInt16(50))
        @Expect(ir.proxyGroups[1].lazy, true)
        @Expect(ir.proxyGroups[1].proxies.size, 1)

        @Expect(ir.proxyGroups[2].groupType, "fallback")
        @Expect(ir.proxyGroups[2].proxies.size, 1)
        @Expect(ir.proxyGroups[2].proxies[0], "DIRECT")

        @Expect(ir.proxyGroups[3].groupType, "load-balance")
        @Expect(ir.proxyGroups[3].strategy, "round-robin")
        @Expect(ir.proxyGroups[3].proxies.size, 1)

        // Rules
        @Expect(ir.rules.size, 2)
        @Expect(ir.rules[0], "DOMAIN-SUFFIX,google.com,MAIN")
        @Expect(ir.rules[1], "MATCH,FAST")
    }

    @TestCase
    public func testLargeSubscription200Nodes3000RulesBenchmark() {
        let sb = StringBuilder()
        sb.append("mixed-port: 7890\n")
        sb.append("external-controller: 127.0.0.1:9090\n")
        sb.append("mode: rule\n")
        sb.append("proxies:\n")
        var i: Int64 = 0
        while (i < 200) {
            if (i % 10 == 0) {
                sb.append("  - name: \"xhttp-${i}\"\n")
                sb.append("    type: vless\n")
                sb.append("    server: 198.51.100.${(i % 250) + 1}\n")
                sb.append("    port: 443\n")
                sb.append("    uuid: 00000000-0000-0000-0000-000000000001\n")
                sb.append("    network: xhttp\n")
            } else {
                sb.append("  - name: \"node-${i}\"\n")
                sb.append("    type: ss\n")
                sb.append("    server: 203.0.113.${(i % 250) + 1}\n")
                sb.append("    port: ${10000 + i}\n")
                sb.append("    cipher: aes-256-gcm\n")
                sb.append("    password: \"pass-${i}\"\n")
            }
            i += 1
        }
        sb.append("proxy-groups:\n")
        var gi: Int64 = 0
        while (gi < 10) {
            sb.append("  - name: \"GROUP-${gi}\"\n")
            sb.append("    type: select\n")
            sb.append("    proxies:\n")
            if (gi == 9) {
                sb.append("      - xhttp-0\n")
                sb.append("      - xhttp-10\n")
            } else {
                sb.append("      - node-${gi * 10 + 1}\n")
                sb.append("      - xhttp-${gi * 10}\n")
            }
            gi += 1
        }
        sb.append("rules:\n")
        var ri: Int64 = 0
        while (ri < 3000) {
            sb.append("  - DOMAIN-SUFFIX,sub${ri}.example-benchmark-domain.test,GROUP-${ri % 9}\n")
            ri += 1
        }
        sb.append("  - MATCH,GROUP-0\n")

        let bytes = sb.toString().toArray()
        let t0 = MonoTime.now()
        let (irOpt, errOpt) = parseClashIR(bytes)
        let elapsedMs = (MonoTime.now() - t0).toMilliseconds()
        @Expect(errOpt.isNone(), true)
        let ir = irOpt.getOrThrow()
        println("[raana bench] size=${bytes.size} bytes, proxies=200 (20 xhttp), groups=10, rules=3001, skipped=${ir.report.skippedProxies.size} => parseClashIR elapsed=${elapsedMs}ms")
        @Expect(ir.proxies.size, 200)
        @Expect(ir.skippedProxyNames.size, 0)
        @Expect(ir.proxyGroups.size, 10)
        @Expect(ir.proxyGroups[9].proxies.size, 2)
        @Expect(ir.proxyGroups[9].proxies[0], "xhttp-0")
        @Expect(ir.rules.size, 3001)
        @Expect(ir.report.totalProxies, 200)
        @Expect(ir.report.acceptedProxies, 200)
        @Expect(ir.report.skippedProxies.size, 0)
        @Expect(ir.report.prunedGroups.size, 0)
    }

    @TestCase
    public func testTranslationReportJsonEscaping() {
        let rep = TranslationReport()
        rep.totalProxies = 3
        rep.acceptedProxies = 2
        rep.skippedProxies.add(SkippedProxyReport(1, "bad\"name\\x\n", "vless", "err\t\"quote\""))
        rep.prunedGroups.add(PrunedGroupReport("G\"1", 1, true))
        rep.warnings.add("warn\r\n\"test\"")
        rep.parseDurationUs = 42

        let js = rep.toJson()
        @Expect(js.contains("\"total_proxies\":3"), true)
        @Expect(js.contains("\"accepted_proxies\":2"), true)
        @Expect(js.contains("\"name\":\"bad\\\"name\\\\x\\n\""), true)
        @Expect(js.contains("\"reason\":\"err\\t\\\"quote\\\"\""), true)
        @Expect(js.contains("\"group_name\":\"G\\\"1\""), true)
        @Expect(js.contains("\"fallback_direct\":true"), true)
        @Expect(js.contains("\"parse_duration_us\":42"), true)
    }
}
