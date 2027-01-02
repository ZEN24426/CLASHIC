package mutsumi_core.rules.accel

// 规则表分段计划：把"连续相邻"的 DOMAIN / DOMAIN-SUFFIX 规则段折叠进紧凑域名基数树，
// 把"连续相邻且 no-resolve 属性一致"的 IP-CIDR 规则段折叠进压缩 LPM 前缀树；
// 其余规则（DOMAIN-KEYWORD / PROCESS-NAME / GEOIP / RULE-SET / AND-OR-NOT …）保持线性。
//
// 等价性（与逐条线性扫描 100% 同判）的三条保证：
//   ① 分段只覆盖"类型同族"的连续区间，跨段顺序不变；
//   ② 树的候选集是真实命中集的**超集**（节点存全部序号，不只最小值）；
//   ③ 候选按原始序号升序交回调用方，由调用方用**原 rule.Match()** 逐条复核，
//      "adapter 缺失 → 下一条"、"Pass → 下一条"、"UDP 不支持 → 下一条" 全部照旧。
// 因此只要候选集不漏，判定序列与线性扫描逐字一致。
//
// 副作用对齐：非 no-resolve 的 CIDR 段在进段处先触发一次 helper.ResolveIP——线性扫描
// 同样是在该段第一条规则上第一次触发它（resolveIPFn 自带 resolved 闩锁，幂等）。
import std.collection.{ArrayList, HashMap}

import mutsumi_contract.constant

// 段长度低于该阈值时建树不划算，退回线性。
public let MinFoldSegment: Int64 = 4

public class AccelStep {
    public let isLinear: Bool
    public let start: Int64
    public let end: Int64
    public let domainTrie: Option<DomainTrie>
    public let v4Trie: Option<PrefixTrie>
    public let v6Trie: Option<PrefixTrie>
    public let isSrc: Bool
    public let noResolve: Bool

    public init(isLinear: Bool, start: Int64, end: Int64, domainTrie: Option<DomainTrie>,
        v4Trie: Option<PrefixTrie>, v6Trie: Option<PrefixTrie>, isSrc: Bool, noResolve: Bool) {
        this.isLinear = isLinear
        this.start = start
        this.end = end
        this.domainTrie = domainTrie
        this.v4Trie = v4Trie
        this.v6Trie = v6Trie
        this.isSrc = isSrc
        this.noResolve = noResolve
    }
}

public class RuleAccelPlan {
    public let steps: Array<AccelStep>
    public let ruleCount: Int64

    public init(steps: Array<AccelStep>, ruleCount: Int64) {
        this.steps = steps
        this.ruleCount = ruleCount
    }

    public func foldedSteps(): Int64 {
        var n: Int64 = 0
        for (s in steps) {
            if (!s.isLinear) {
                n += 1
            }
        }
        return n
    }
}

class FoldInfo {
    var kind: Int64 = 0 // 0 = 不可折叠，1 = 域名，2 = CIDR
    var isSuffix: Bool = false
    var isSrc: Bool = false
    var noResolve: Bool = false
    var isV4: Bool = false
    var pattern: String = ""
    var hi: UInt64 = 0
    var lo: UInt64 = 0
    var bits: Int64 = 0
}

func classify(rule: constant.Rule): FoldInfo {
    let info = FoldInfo()
    var r = rule
    if (r is constant.RuleWrapper) {
        r = (r as constant.RuleWrapper).getOrThrow().Unwrap()
    }
    let tp = r.RuleType()
    if (tp == constant.RuleType.Domain || tp == constant.RuleType.DomainSuffix) {
        let p = r.Payload()
        if (p.size == 0) {
            return info
        }
        info.kind = 1
        info.isSuffix = tp == constant.RuleType.DomainSuffix
        info.pattern = p
        return info
    }
    if (tp == constant.RuleType.IPCIDR || tp == constant.RuleType.SrcIPCIDR) {
        if (!(r is constant.CidrRuleInfo)) {
            return info
        }
        let cidr = (r as constant.CidrRuleInfo).getOrThrow()
        let pfx = cidr.CidrPrefix()
        if (!pfx.IsValid()) {
            return info
        }
        let addr = pfx.addr
        info.kind = 2
        info.isSrc = cidr.CidrIsSource()
        info.noResolve = cidr.CidrNoResolve()
        info.isV4 = addr.Is4()
        info.hi = addr.RawHi()
        info.lo = addr.RawLo()
        info.bits = pfx.Bits()
        return info
    }
    return info
}

func sameSegment(a: FoldInfo, b: FoldInfo): Bool {
    if (a.kind != b.kind || a.kind == 0) {
        return false
    }
    if (a.kind == 1) {
        return true
    }
    return a.isSrc == b.isSrc && a.noResolve == b.noResolve
}

func linearStep(start: Int64, end: Int64): AccelStep {
    return AccelStep(true, start, end, None, None, None, false, false)
}

// BuildRuleAccelPlan：由规则表生成扫描计划。规则表按原始顺序入参，返回的分段覆盖 [0, n)。
public func BuildRuleAccelPlan(rules: Array<constant.Rule>): RuleAccelPlan {
    let n = rules.size
    let infos = Array<FoldInfo>(n, { i => classify(rules[i]) })
    let steps = ArrayList<AccelStep>()
    var i: Int64 = 0
    while (i < n) {
        let f = infos[i]
        if (f.kind == 0) {
            var j = i + 1
            while (j < n && infos[j].kind == 0) {
                j += 1
            }
            steps.add(linearStep(i, j))
            i = j
            continue
        }
        var j = i + 1
        while (j < n && sameSegment(infos[j], f)) {
            j += 1
        }
        if (j - i < MinFoldSegment) {
            steps.add(linearStep(i, j))
        } else if (f.kind == 1) {
            let t = DomainTrie()
            var k = i
            while (k < j) {
                t.insert(infos[k].pattern, k, infos[k].isSuffix)
                k += 1
            }
            steps.add(AccelStep(false, i, j, Some(t), None, None, false, false))
        } else {
            let v4 = PrefixTrie(true)
            let v6 = PrefixTrie(false)
            var k = i
            while (k < j) {
                if (infos[k].isV4) {
                    v4.insert(infos[k].hi, infos[k].lo, infos[k].bits, k)
                } else {
                    v6.insert(infos[k].hi, infos[k].lo, infos[k].bits, k)
                }
                k += 1
            }
            steps.add(AccelStep(false, i, j, None, Some(v4), Some(v6), f.isSrc, f.noResolve))
        }
        i = j
    }
    return RuleAccelPlan(steps.toArray(), n)
}

// collectCandidates：取某折叠段的候选规则序号（升序）。
public func collectCandidates(step: AccelStep, metadata: constant.Metadata,
    helper: constant.RuleMatchHelper): Array<Int64> {
    let out = ArrayList<Int64>()
    match (step.domainTrie) {
        case Some(t) =>
            t.collect(metadata.RuleHostLower(), out)
        case None =>
            if (!step.noResolve && !step.isSrc) {
                match (helper.ResolveIP) {
                    case Some(f) => f()
                    case None => ()
                }
            }
            var ip = metadata.DstIP
            if (step.isSrc) {
                ip = metadata.SrcIP
            }
            if (ip.IsValid()) {
                match (step.v4Trie) {
                    case Some(v4) =>
                        if (ip.Is4()) {
                            v4.collect(ip.RawHi(), ip.RawLo(), out)
                        } else {
                            match (step.v6Trie) {
                                case Some(v6) => v6.collect(ip.RawHi(), ip.RawLo(), out)
                                case None => ()
                            }
                        }
                    case None => ()
                }
            }
    }
    if (out.size > 1) {
        sortInts(out)
    }
    return out.toArray()
}

// planScan：按计划遍历候选规则序号；visit 返回 Some 即定案并逐层返回。
public func planScan<T>(plan: RuleAccelPlan, metadata: constant.Metadata,
    helper: constant.RuleMatchHelper, visit: (Int64) -> Option<T>): Option<T> {    for (step in plan.steps) {
        if (step.isLinear) {
            var i = step.start
            while (i < step.end) {
                let r = visit(i)
                if (r.isSome()) {
                    return r
                }
                i += 1
            }
        } else {
            let cands = collectCandidates(step, metadata, helper)
            var k: Int64 = 0
            while (k < cands.size) {
                let r = visit(cands[k])
                if (r.isSome()) {
                    return r
                }
                k += 1
            }
        }
    }
    return None
}

// sortInts：候选序号升序（自底向上归并，避免引入额外依赖）。
func sortInts(list: ArrayList<Int64>): Unit {
    let n = list.size
    if (n < 2) {
        return
    }
    var buf = Array<Int64>(n, { i => list[i] })
    var tmp = Array<Int64>(n, repeat: 0)
    var width: Int64 = 1
    while (width < n) {
        var lo: Int64 = 0
        while (lo < n) {
            let mid = if (lo + width < n) { lo + width } else { n }
            let hi = if (lo + 2 * width < n) { lo + 2 * width } else { n }
            var a = lo
            var b = mid
            var p = lo
            while (a < mid && b < hi) {
                if (buf[a] <= buf[b]) {
                    tmp[p] = buf[a]
                    a += 1
                } else {
                    tmp[p] = buf[b]
                    b += 1
                }
                p += 1
            }
            while (a < mid) {
                tmp[p] = buf[a]
                a += 1
                p += 1
            }
            while (b < hi) {
                tmp[p] = buf[b]
                b += 1
                p += 1
            }
            lo += 2 * width
        }
        let swap = buf
        buf = tmp
        tmp = swap
        width *= 2
    }
    var i: Int64 = 0
    while (i < n) {
        list[i] = buf[i]
        i += 1
    }
}

// RuleAccelPlans：一张规则表的全部计划（默认表 + 各 SUB-RULE 子表）。
public class RuleAccelPlans {
    public let defaultPlan: RuleAccelPlan
    public let subPlans: HashMap<String, RuleAccelPlan>

    public init(defaultPlan: RuleAccelPlan, subPlans: HashMap<String, RuleAccelPlan>) {
        this.defaultPlan = defaultPlan
        this.subPlans = subPlans
    }

    public func forTable(name: String): RuleAccelPlan {
        match (subPlans.get(name)) {
            case Some(p) => return p
            case None => return defaultPlan
        }
    }
}

public func BuildRuleAccelPlans(rules: Array<constant.Rule>,
    subRules: HashMap<String, Array<constant.Rule>>): RuleAccelPlans {
    let subs = HashMap<String, RuleAccelPlan>()
    for (k in subRules.keys()) {
        match (subRules.get(k)) {
            case Some(v) => subs.add(k, BuildRuleAccelPlan(v))
            case None => ()
        }
    }
    return RuleAccelPlans(BuildRuleAccelPlan(rules), subs)
}
