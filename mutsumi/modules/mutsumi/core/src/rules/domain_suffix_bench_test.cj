package mutsumi_core.rules

import mutsumi_contract.constant
import mutsumi_core.rules.common as RC
import std.time.DateTime
import std.unittest.*
import std.unittest.testmacro.*

@Test
class DomainSuffixOptTests {
    @TestCase
    func domainSuffixEquivalenceAndMetadataCacheInvalidation() {
        let rule = RC.DomainSuffix("ExAmPlE.CoM", "PROXY")
        let helper = constant.RuleMatchHelper(None, None, None)

        let m = constant.Metadata()
        m.Host = "example.com"
        let (hit1, ada1) = rule.Match(m, helper)
        @Expect(hit1, true)
        @Expect(ada1, "PROXY")

        // 混合大小写子域名匹配
        m.Host = "API.Sub.ExAmPlE.CoM"
        let (hit2, _) = rule.Match(m, helper)
        @Expect(hit2, true)
        @Expect(m.RuleHostLower(), "api.sub.example.com")

        // 边界防御：无点号分隔的伪后缀不得误匹配
        m.Host = "notexample.com"
        let (hit3, _) = rule.Match(m, helper)
        @Expect(hit3, false)
        @Expect(m.RuleHostLower(), "notexample.com")

        // SniffHost 覆盖 Host 时，RuleHostLower 缓存必须自动失效并切换
        m.SniffHost = "CDN.EXAMPLE.COM"
        let (hit4, _) = rule.Match(m, helper)
        @Expect(hit4, true)
        @Expect(m.RuleHostLower(), "cdn.example.com")

        // 清空 SniffHost 回到原 Host
        m.SniffHost = ""
        let (hit5, _) = rule.Match(m, helper)
        @Expect(hit5, false)

        // 空主机名不匹配
        m.Host = ""
        let (hit6, _) = rule.Match(m, helper)
        @Expect(hit6, false)
    }

    @TestCase
    func benchmark2000DomainSuffix10000Iters() {
        let ruleCount: Int64 = 2000
        let iterations: Int64 = 10000
        let rules = Array<constant.Rule>(ruleCount, { i =>
            RC.DomainSuffix("rule${i}.bench.example", "PROXY-${i}")
        })
        let helper = constant.RuleMatchHelper(None, None, None)

        // 命中末条规则（最坏全量 2,000 条线性扫描），混合大小写测试缓存与零分配后缀比对
        let mixedMeta = constant.Metadata()
        mixedMeta.Host = "API.Edge.Rule1999.Bench.Example"

        let t0 = DateTime.now().toUnixTimeStamp().toNanoseconds()
        var matchedCount: Int64 = 0
        var iter: Int64 = 0
        while (iter < iterations) {
            var i: Int64 = 0
            while (i < ruleCount) {
                let (ok, ada) = rules[i].Match(mixedMeta, helper)
                if (ok) {
                    if (ada == "PROXY-1999") {
                        matchedCount += 1
                    }
                    break
                }
                i += 1
            }
            iter += 1
        }
        let elapsedNs = DateTime.now().toUnixTimeStamp().toNanoseconds() - t0
        let elapsedMs = Float64(elapsedNs) / 1000000.0
        let usPerScan = Float64(elapsedNs) / Float64(iterations) / 1000.0
        let nsPerRule = Float64(elapsedNs) / Float64(iterations * ruleCount)

        println("[BENCH] 2000 DOMAIN-SUFFIX x 10000 iters (20M evals, mixed-case): total=${elapsedMs}ms, scan=${usPerScan}us/op, rule=${nsPerRule}ns/rule")
        @Expect(matchedCount, iterations)
    }
}
