package mutsumi_core.rules

// 规则压缩计划的等价性与微基准：折叠后的候选遍历必须与逐条线性扫描给出
// **同一条**命中规则（序号相同），否则就是改了 Clash 的自顶向下优先级。

import std.collection.ArrayList
import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.netip
import mutsumi_contract.constant
import mutsumi_core.rules.accel
import mutsumi_core.rules.common as RC

func buildMixedRules(): Array<constant.Rule> {
    let l = ArrayList<constant.Rule>()
    // 0-3：连续域名段（可折叠）
    l.add(RC.Domain("exact-a.com", "P1"))
    l.add(RC.Domain("exact-b.com", "P2"))
    l.add(RC.DomainSuffix("suffix-c.com", "P3"))
    l.add(RC.DomainSuffix("suffix-d.net", "P4"))
    // 4：打断段
    l.add(RC.DomainKeyword("keyw", "P5"))
    // 5-8：连续 CIDR 段（no-resolve 一致 = false）
    l.add(RC.IPCIDR("10.0.0.0/8", "P6", false, false))
    l.add(RC.IPCIDR("10.1.0.0/16", "P7", false, false))
    l.add(RC.IPCIDR("192.168.0.0/16", "P8", false, false))
    l.add(RC.IPCIDR("2001:db8::/32", "P9", false, false))
    // 9-13：第二段连续域名（含与序号 2 重复的模式 ⇒ 优先级必须取小序号）
    l.add(RC.Domain("exact-e.com", "P10"))
    l.add(RC.DomainSuffix("suffix-c.com", "P11"))
    l.add(RC.DomainSuffix("suffix-f.org", "P12"))
    l.add(RC.DomainSuffix("suffix-g.org", "P13"))
    l.add(RC.DomainSuffix("suffix-h.org", "P14"))
    // 14：打断段
    l.add(RC.Process("curl", "P15", constant.RuleType.ProcessName))
    // 15-18：连续 no-resolve CIDR 段
    l.add(RC.IPCIDR("172.16.0.0/12", "P16", false, true))
    l.add(RC.IPCIDR("172.20.0.0/16", "P17", false, true))
    l.add(RC.IPCIDR("172.24.0.0/16", "P18", false, true))
    l.add(RC.IPCIDR("172.28.0.0/16", "P19", false, true))
    // 19-22：连续 SRC-IP-CIDR 段（parser 口径：src 恒 no-resolve）
    l.add(RC.IPCIDR("192.0.2.0/24", "P20", true, true))
    l.add(RC.IPCIDR("198.51.100.0/24", "P21", true, true))
    l.add(RC.IPCIDR("203.0.113.0/24", "P22", true, true))
    l.add(RC.IPCIDR("100.64.0.0/10", "P23", true, true))
    // 23：兜底
    l.add(RC.MatchRule("P24"))
    return l.toArray()
}

func resolveHostToIP(host: String): String {
    if (host == "resolve-a.test") {
        return "10.1.2.3"
    }
    if (host == "resolve-b.test") {
        return "2001:db8::7"
    }
    if (host == "resolve-c.test") {
        return "172.20.5.5"
    }
    return "203.0.113.9"
}

func newSample(host: String, dst: String, src: String, process: String): constant.Metadata {
    let m = constant.Metadata()
    m.Host = host
    if (dst != "") {
        m.DstIP = netip.MustParseAddr(dst)
    }
    if (src != "") {
        m.SrcIP = netip.MustParseAddr(src)
    }
    m.Process = process
    return m
}

func helperFor(m: constant.Metadata): constant.RuleMatchHelper {
    return constant.RuleMatchHelper(Some({ =>
        if (!m.Resolved() && m.Host != "") {
            m.DstIP = netip.MustParseAddr(resolveHostToIP(m.Host))
        }
    }), None, None)
}

func naiveFirstHit(rules: Array<constant.Rule>, m: constant.Metadata,
    helper: constant.RuleMatchHelper): Int64 {
    var i: Int64 = 0
    while (i < rules.size) {
        let (hit, _) = rules[i].Match(m, helper)
        if (hit) {
            return i
        }
        i += 1
    }
    return -1
}

func planFirstHit(rules: Array<constant.Rule>, plan: accel.RuleAccelPlan, m: constant.Metadata,
    helper: constant.RuleMatchHelper): Int64 {
    let visit: (Int64) -> Option<Int64> = { i: Int64 =>
        let (hit, _) = rules[i].Match(m, helper)
        if (hit) {
            Some(i)
        } else {
            None
        }
    }
    match (accel.planScan<Int64>(plan, m, helper, visit)) {
        case Some(v) => return v
        case None => return -1
    }
}

@Test
class AccelPlanEquivalenceTests {
    @TestCase
    func mixedInterleavedRulesMatchLinearScanExactly() {
        let rules = buildMixedRules()
        let plan = accel.BuildRuleAccelPlan(rules)
        @Expect(plan.ruleCount, rules.size)
        @Expect(plan.foldedSteps() > 0, true)

        let hosts: Array<String> = [
            "exact-a.com", "exact-b.com", "exact-e.com",
            "suffix-c.com", "x.suffix-c.com", "a.b.suffix-c.com", "notsuffix-c.com",
            "suffix-d.net", "sub.suffix-d.net", "suffix-f.org", "suffix-g.org", "suffix-h.org",
            "contains-keyw-host.com", "no-match-host.example",
            "resolve-a.test", "resolve-b.test", "resolve-c.test"
        ]
        let dsts: Array<String> = ["", "10.1.2.3", "10.9.9.9", "192.168.7.7", "172.20.5.5",
            "172.31.0.1", "2001:db8::7", "2001:dead::1", "8.8.8.8"]
        let srcs: Array<String> = ["", "192.0.2.9", "203.0.113.9", "100.64.0.1", "9.9.9.9"]
        let procs: Array<String> = ["", "curl", "wget"]

        var checked: Int64 = 0
        for (h in hosts) {
            for (d in dsts) {
                for (s in srcs) {
                    for (p in procs) {
                        let m1 = newSample(h, d, s, p)
                        let m2 = newSample(h, d, s, p)
                        let naive = naiveFirstHit(rules, m1, helperFor(m1))
                        let fast = planFirstHit(rules, plan, m2, helperFor(m2))
                        @Expect(fast, naive)
                        checked += 1
                    }
                }
            }
        }
        @Expect(checked > 1000, true)
    }

    @TestCase
    func priorityKeepsSmallestRuleIndexWithinAndAcrossSegments() {
        let rules = buildMixedRules()
        let plan = accel.BuildRuleAccelPlan(rules)
        // 同一模式出现在序号 2 与 11：必须取 2
        let m = newSample("sub.suffix-c.com", "", "", "")
        @Expect(planFirstHit(rules, plan, m, helperFor(m)), 2)
        // /8 与 /16 同时包含 10.1.2.3：必须取序号 5
        let m2 = newSample("", "10.1.2.3", "", "")
        @Expect(planFirstHit(rules, plan, m2, helperFor(m2)), 5)
        // 全部 miss 时落到 MATCH 兜底
        let m3 = newSample("nothing.example", "8.8.8.8", "9.9.9.9", "nothing")
        @Expect(planFirstHit(rules, plan, m3, helperFor(m3)), 23)
    }

    @TestCase
    func radixTrieCompressesChainsAndKeepsEveryIndex() {
        let t = accel.DomainTrie()
        let n: Int64 = 2000
        var i: Int64 = 0
        while (i < n) {
            t.insert("host-${i}.sub.example.com", i, false)
            i += 1
        }
        // 路径压缩：节点数远小于"每层一个节点"的链式展开
        @Expect(t.insertedCount(), n)
        @Expect(t.nodeCount() < n * 4, true)

        let out = ArrayList<Int64>()
        t.collect("host-77.sub.example.com", out)
        @Expect(out.size, 1)
        @Expect(out[0], 77)

        // 后缀语义：host 必须以 "." + 模式结尾，或整串相等
        let t2 = accel.DomainTrie()
        t2.insert("example.com", 5, true)
        let o1 = ArrayList<Int64>()
        t2.collect("a.b.example.com", o1)
        @Expect(o1.size, 1)
        let o2 = ArrayList<Int64>()
        t2.collect("example.com", o2)
        @Expect(o2.size, 1)
        let o3 = ArrayList<Int64>()
        t2.collect("notexample.com", o3)
        @Expect(o3.size, 0)
    }

    @TestCase
    func prefixTrieAgreesWithNetipContains() {
        let v4 = accel.PrefixTrie(true)
        let v6 = accel.PrefixTrie(false)
        let p4 = ["10.0.0.0/8", "10.1.0.0/16", "192.168.0.0/16", "172.16.0.0/12",
            "0.0.0.0/0", "203.0.113.7/32"]
        var i: Int64 = 0
        while (i < p4.size) {
            let p = netip.MustParsePrefix(p4[i])
            v4.insert(p.addr.RawHi(), p.addr.RawLo(), p.Bits(), i)
            i += 1
        }
        let p6 = ["2001:db8::/32", "2001:db8:1::/48", "fe80::/10", "::/0"]
        i = 0
        while (i < p6.size) {
            let p = netip.MustParsePrefix(p6[i])
            v6.insert(p.addr.RawHi(), p.addr.RawLo(), p.Bits(), i)
            i += 1
        }

        let probes4 = ["10.1.2.3", "10.255.255.255", "192.168.1.1", "172.31.255.255",
            "203.0.113.7", "203.0.113.8", "8.8.8.8", "11.0.0.1"]
        for (s in probes4) {
            let a = netip.MustParseAddr(s)
            let out = ArrayList<Int64>()
            v4.collect(a.RawHi(), a.RawLo(), out)
            let hit = out.contains(0) || out.contains(1) || out.contains(2) || out.contains(3) ||
                out.contains(4) || out.contains(5)
            @Expect(hit, true) // 0.0.0.0/0 恒包含
            // 逐前缀核对：候选集必须覆盖全部真实包含关系
            var k: Int64 = 0
            while (k < p4.size) {
                if (netip.MustParsePrefix(p4[k]).Contains(a)) {
                    @Expect(out.contains(k), true)
                }
                k += 1
            }
        }

        let probes6 = ["2001:db8::1", "2001:db8:1::9", "fe80::1", "2001:dead::1"]
        for (s in probes6) {
            let a = netip.MustParseAddr(s)
            let out = ArrayList<Int64>()
            v6.collect(a.RawHi(), a.RawLo(), out)
            var k: Int64 = 0
            while (k < p6.size) {
                if (netip.MustParsePrefix(p6[k]).Contains(a)) {
                    @Expect(out.contains(k), true)
                }
                k += 1
            }
        }
    }

    @TestCase
    func tenThousandRulesMicroBench() {
        let n: Int64 = 10000
        let rules = Array<constant.Rule>(n, { i: Int64 =>
            if (i % 2 == 0) {
                RC.Domain("bench-${i}.example.com", "P")
            } else {
                RC.DomainSuffix("bench-${i}.example.com", "P")
            }
        })
        let plan = accel.BuildRuleAccelPlan(rules)
        @Expect(plan.foldedSteps() > 0, true)

        let rounds: Int64 = 1000
        let probe = "www.bench-5001.example.com"

        var t0 = DateTime.now()
        var acc: Int64 = 0
        var r: Int64 = 0
        while (r < rounds) {
            let m = constant.Metadata()
            m.Host = probe
            acc += planFirstHit(rules, plan, m, constant.RuleMatchHelper(None, None, None))
            r += 1
        }
        var t1 = DateTime.now()

        var r2: Int64 = 0
        while (r2 < rounds) {
            let m = constant.Metadata()
            m.Host = probe
            acc += naiveFirstHit(rules, m, constant.RuleMatchHelper(None, None, None))
            r2 += 1
        }
        var t2 = DateTime.now()

        let fastMs = (t1 - t0).toMilliseconds()
        let slowMs = (t2 - t1).toMilliseconds()
        println("[c59-bench] rules=${n} rounds=${rounds} plan=${fastMs}ms linear=${slowMs}ms checksum=${acc}")
        @Expect(acc != 0, true)
        @Expect(fastMs >= 0, true)
    }
}
