package mortis_ctl.hub

import mortis_ctl.hub.route

import std.collection.{ArrayList, HashMap}
import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.net
import mutsumi_base.common.netip
import mutsumi_base.common.utils
import mutsumi_contract.constant
import mutsumi_contract.constant.provider as P
import mutsumi_core.rules.common
import mutsumi_core.rules.wrapper
import mutsumi_core.tunnel
import mutsumi_outbound.adapter
import mutsumi_outbound.adapter.outbound
import mutsumi_outbound.adapter.outboundgroup
import mutsumi_outbound.adapter.provider as OP
import mutsumi_schema.common.json

func newRuleMatchRequest(body: String): route.Request {
    let req = route.Request()
    req.Method = "POST"
    req.Path = "/rules/match"
    req.Body = body.toArray()
    return req
}

func runMatchRule(body: String): (Int64, String) {
    let (serverConn, clientConn) = net.Pipe()
    let w = route.ResponseWriter(serverConn)
    route.HandleRuleMatch(w, newRuleMatchRequest(body))
    let status = w.Status()
    // Read buffered body directly via serverConn or flush into ResponseWriter
    w.Flush()
    try { serverConn.Close() } catch (_: Exception) { () }
    let raw = ArrayList<Byte>()
    let chunk = Array<Byte>(4096, repeat: 0)
    while (true) {
        let (n, err) = clientConn.Read(chunk, 0, chunk.size)
        if (n > 0) {
            for (i in 0..n) {
                raw.add(chunk[i])
            }
        }
        if (err.isSome() || n == 0) {
            break
        }
    }
    try { clientConn.Close() } catch (_: Exception) { () }
    let full = String.fromUtf8(raw.toArray())
    let afterHeaders = match (full.indexOf("\r\n\r\n")) {
        case Some(i) => full[(i + 4)..full.size]
        case None => full
    }
    let bodyText = match ((afterHeaders.indexOf("{"), afterHeaders.lastIndexOf("}"))) {
        case (Some(lo), Some(hi)) => if (hi >= lo) { afterHeaders[lo..(hi + 1)] } else { afterHeaders }
        case _ => afterHeaders
    }
    return (status, bodyText)
}

func makeNamedDirectStub(name: String): constant.Proxy {
    let opt = outboundgroup.GroupCommonOption()
    opt.Name = name
    opt.Type = "select"
    let selOpt = outboundgroup.SelectorOption()
    let direct = adapter.NewProxy(outbound.NewDirect())
    let p: Array<constant.Proxy> = [direct]
    let prov: Array<P.ProxyProvider> = [OP.NewCompatibleProvider("stub", p, OP.NewHealthCheck(p, "", 0, 0, false, utils.NewUInt16Ranges("")))]
    return adapter.NewProxy(outboundgroup.NewSelector(opt, selOpt, direct, prov))
}

func makeSelectorGroup(name: String, fallback: constant.Proxy): constant.Proxy {
    let opt = outboundgroup.GroupCommonOption()
    opt.Name = name
    opt.Type = "select"
    let selOpt = outboundgroup.SelectorOption()
    let p: Array<constant.Proxy> = [fallback]
    let prov: Array<P.ProxyProvider> = [OP.NewCompatibleProvider("sel", p, OP.NewHealthCheck(p, "", 0, 0, false, utils.NewUInt16Ranges("")))]
    return adapter.NewProxy(outboundgroup.NewSelector(opt, selOpt, fallback, prov))
}

@Test
class RulesMatchTests {
    @TestCase
    func testMatchRuleParamValidation() {
        let (s1, _) = runMatchRule("")
        @Expect(s1, 400)

        let (s2, _) = runMatchRule("not-json")
        @Expect(s2, 400)

        let (s3, _) = runMatchRule("{}")
        @Expect(s3, 400)

        let (s4, _) = runMatchRule("{\"host\":\"example.com\",\"network\":\"icmp\"}")
        @Expect(s4, 400)

        let (s5, _) = runMatchRule("{\"host\":\"example.com\",\"dst_port\":65536}")
        @Expect(s5, 400)

        let (s6, _) = runMatchRule("{\"host\":\"example.com\",\"dst_port\":-1}")
        @Expect(s6, 400)

        let (s7, _) = runMatchRule("{\"dst_ip\":\"not-an-ip\"}")
        @Expect(s7, 400)

        let (s8, _) = runMatchRule("{\"host\":\"example.com\",\"src_ip\":\"999.999.1.1\"}")
        @Expect(s8, 400)
    }

    @TestCase
    func testMatchRuleModesDisabledSkipAndChainCycles() {
        let prevMode = tunnel.Mode()
        let prevRules = tunnel.Rules()
        let prevProxies = tunnel.Proxies()
        let prevProviders = tunnel.Providers()
        let prevRuleProviders = tunnel.RuleProviders()
        try {
            let directProxy = adapter.NewProxy(outbound.NewDirect())
            let innerGroup = makeSelectorGroup("InnerGroup", directProxy)
            let outerGroup = makeSelectorGroup("OuterGroup", innerGroup)

            // Self-loop: SelfLoop -> SelfLoop
            let selfStub = makeNamedDirectStub("SelfLoop")
            let selfGroup = makeSelectorGroup("SelfLoop", selfStub)

            // Mutual cycle: CycleA -> CycleB -> CycleA
            let stubB = makeNamedDirectStub("CycleB")
            let stubA = makeNamedDirectStub("CycleA")
            let cycleA = makeSelectorGroup("CycleA", stubB)
            let cycleB = makeSelectorGroup("CycleB", stubA)

            let proxies = HashMap<String, constant.Proxy>()
            proxies.add("DIRECT", directProxy)
            proxies.add("InnerGroup", innerGroup)
            proxies.add("OuterGroup", outerGroup)
            proxies.add("SelfLoop", selfGroup)
            proxies.add("CycleA", cycleA)
            proxies.add("CycleB", cycleB)

            // Deep chain > 16: Deep0 -> Deep1 -> ... -> Deep19 -> DIRECT
            var nextProxy: constant.Proxy = directProxy
            var idx: Int64 = 19
            while (idx >= 0) {
                let gName = "Deep${idx}"
                let g = makeSelectorGroup(gName, nextProxy)
                proxies.add(gName, g)
                nextProxy = g
                idx -= 1
            }
            tunnel.UpdateProxies(proxies, HashMap<String, P.ProxyProvider>())

            let rDisabled = wrapper.NewRuleWrapper(common.Domain("skip.example.com", "REJECT"))
            rDisabled.SetDisabled(true)
            let rules: Array<constant.Rule> = [
                rDisabled,
                common.DomainSuffix("example.com", "OuterGroup"),
                common.MatchRule("DIRECT")
            ]
            tunnel.UpdateRules(rules, HashMap<String, Array<constant.Rule>>(), HashMap<String, P.RuleProvider>())

            // 1. rule mode: skips disabled exact rule, matches DOMAIN-SUFFIX -> OuterGroup -> InnerGroup -> DIRECT
            tunnel.SetMode(constant.TunnelMode.Rule)
            let (stRule, bodyRule) = runMatchRule("{\"host\":\"skip.example.com\",\"dst_port\":443,\"network\":\"tcp\"}")
            @Expect(stRule, 200)
            let parsedRule = (json.Parse(bodyRule) as HashMap<String, Any>).getOrThrow()
            @Expect((parsedRule.get("matched").getOrThrow() as Bool).getOrThrow(), true)
            @Expect((parsedRule.get("rule_type").getOrThrow() as String).getOrThrow(), "DomainSuffix")
            @Expect((parsedRule.get("adapter").getOrThrow() as String).getOrThrow(), "OuterGroup")
            let chainRule = (parsedRule.get("chain").getOrThrow() as ArrayList<Any>).getOrThrow()
            @Expect(chainRule.size, 3)

            // 2. direct mode
            tunnel.SetMode(constant.TunnelMode.Direct)
            let (stDir, bodyDir) = runMatchRule("{\"host\":\"skip.example.com\"}")
            @Expect(stDir, 200)
            @Expect(bodyDir.contains("\"adapter\":\"DIRECT\""), true)
            @Expect(bodyDir.contains("\"rule_payload\":\"direct\""), true)

            // 3. global mode
            tunnel.SetMode(constant.TunnelMode.Global)
            let (stGlob, bodyGlob) = runMatchRule("{\"host\":\"skip.example.com\"}")
            @Expect(stGlob, 200)
            @Expect(bodyGlob.contains("\"adapter\":\"GLOBAL\""), true)
            @Expect(bodyGlob.contains("\"rule_payload\":\"global\""), true)

            // 4. self-cycle & mutual-cycle & depth limit guard (maxDepth=16)
            let selfChain = route.ResolveRuleMatchChain("SelfLoop")
            @Expect(selfChain.size, 1)
            @Expect(selfChain[0], "SelfLoop")

            let mutualChain = route.ResolveRuleMatchChain("CycleA")
            @Expect(mutualChain.size, 2)
            @Expect(mutualChain[0], "CycleA")
            @Expect(mutualChain[1], "CycleB")

            let deepChain = route.ResolveRuleMatchChain("Deep0")
            @Expect(deepChain.size, 16)
        } finally {
            tunnel.SetMode(prevMode)
            tunnel.UpdateRules(prevRules, HashMap<String, Array<constant.Rule>>(), prevRuleProviders)
            tunnel.UpdateProxies(prevProxies, prevProviders)
        }
    }

    @TestCase
    func testTenThousandRulesDryRunBenchmark() {
        let prevMode = tunnel.Mode()
        let prevRules = tunnel.Rules()
        let prevRuleProviders = tunnel.RuleProviders()
        try {
            let totalRules: Int64 = 10000
            let list = ArrayList<constant.Rule>(totalRules)
            var i: Int64 = 0
            while (i < totalRules - 1) {
                let kind = i % 3
                if (kind == 0) {
                    list.add(common.Domain("host-${i}.bench.local", "PROXY_${i}"))
                } else if (kind == 1) {
                    list.add(common.DomainSuffix("suffix-${i}.bench.local", "PROXY_${i}"))
                } else {
                    let b2 = (i / 256) % 256
                    let b3 = i % 256
                    list.add(common.IPCIDR("10.${b2}.${b3}.0/24", "PROXY_${i}", false, true))
                }
                i += 1
            }
            list.add(common.MatchRule("FALLBACK"))
            let rulesArr = list.toArray()
            tunnel.UpdateRules(rulesArr, HashMap<String, Array<constant.Rule>>(), HashMap<String, P.RuleProvider>())
            tunnel.SetMode(constant.TunnelMode.Rule)

            let helper = constant.RuleMatchHelper(None, None, None)

            let metaHead = constant.Metadata()
            metaHead.Host = "host-0.bench.local"
            metaHead.DstPort = UInt16(443)
            metaHead.NetWork = constant.NetWork.TCP

            let metaMid = constant.Metadata()
            metaMid.Host = "www.suffix-4999.bench.local"
            metaMid.DstPort = UInt16(443)
            metaMid.NetWork = constant.NetWork.TCP

            let metaTail = constant.Metadata()
            metaTail.Host = "unmatched.tail.bench.invalid"
            metaTail.DstIP = netip.ParseAddr("203.0.113.99").getOrThrow()
            metaTail.DstPort = UInt16(443)
            metaTail.NetWork = constant.NetWork.TCP

            let startNs = DateTime.now().toUnixTimeStamp().toNanoseconds()
            let iterations: Int64 = 1000
            var it: Int64 = 0
            while (it < iterations) {
                let targetMeta = match (it % 3) {
                    case 0 => metaHead
                    case 1 => metaMid
                    case _ => metaTail
                }
                let expectedAdapter = match (it % 3) {
                    case 0 => "PROXY_0"
                    case 1 => "PROXY_4999"
                    case _ => "FALLBACK"
                }
                var matchedAdapter = ""
                for (rule in rulesArr) {
                    let (hit, hitAdapter) = rule.Match(targetMeta, helper)
                    if (hit) {
                        matchedAdapter = if (hitAdapter != "") { hitAdapter } else { rule.Adapter() }
                        break
                    }
                }
                @Assert(matchedAdapter, expectedAdapter)
                it += 1
            }
            let elapsedNs = DateTime.now().toUnixTimeStamp().toNanoseconds() - startNs
            let elapsedMs = Float64(elapsedNs) / 1000000.0
            let usPerMatch = Float64(elapsedNs) / (Float64(iterations) * 1000.0)
            println("[BENCH] 10,000 rules x 1,000 matches: ${elapsedMs} ms (${usPerMatch} us/match)")
            @Expect(elapsedMs < 15000.0, true)
        } finally {
            tunnel.SetMode(prevMode)
            tunnel.UpdateRules(prevRules, HashMap<String, Array<constant.Rule>>(), prevRuleProviders)
        }
    }
}
