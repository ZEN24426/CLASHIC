package mutsumi_core.tunnel

// 代际 Rule Match LRU 的专项单测。
// 判据落在三处：① 热重复命中必须与整表扫描逐字同判；
// ② UpdateRules 换表后旧条目必须立刻作废（代际在键里，且写侧顺手清表）；
// ③ 扫描期副作用（ResolveIP/FindProcess）在命中时被重放，落点漂移即整表重扫，
//    绝不返回陈旧路由；④ LRU 超容量淘汰不得报错、不得漏键。

import std.collection.{ArrayList, HashMap}
import std.unittest.*
import std.unittest.testmacro.*

import mutsumi_base.common.context
import mutsumi_base.common.netip
import mutsumi_base.common.utils
import mutsumi_contract.constant
import mutsumi_contract.constant.provider as P

// RuleProbe：统计某条桩规则被真正 Match 过几次——用来区分"缓存命中"与"整表重扫"。
class RuleProbe {
    var matches: Int64 = 0

    init() {
    }
}

class StubDomainRule <: constant.Rule {
    let host: String
    let adapterV: String
    let probe: RuleProbe

    init(host: String, adapter: String, probe: RuleProbe) {
        this.host = host
        this.adapterV = adapter
        this.probe = probe
    }

    public func RuleType(): constant.RuleType {
        return constant.RuleType.Domain
    }

    public func Match(metadata: constant.Metadata, _: constant.RuleMatchHelper): (Bool, String) {
        probe.matches += 1
        return (metadata.Host == host, adapterV)
    }

    public func Adapter(): String {
        return adapterV
    }

    public func Payload(): String {
        return host
    }

    public func ProviderNames(): Array<String> {
        return Array<String>(0, repeat: "")
    }
}

class StubCidrRule <: constant.Rule & constant.CidrRuleInfo {
    let pfx: netip.Prefix
    let adapterV: String
    let probe: RuleProbe

    init(s: String, adapter: String, probe: RuleProbe) {
        this.pfx = netip.MustParsePrefix(s)
        this.adapterV = adapter
        this.probe = probe
    }

    public func RuleType(): constant.RuleType {
        return constant.RuleType.IPCIDR
    }

    public func Match(metadata: constant.Metadata, helper: constant.RuleMatchHelper): (Bool, String) {
        probe.matches += 1
        // 与真 IPCIDR 同形：非 no-resolve 时先触发一次解析
        let r = helper.ResolveIP
        if (r.isSome()) {
            r.getOrThrow()()
        }
        return (metadata.DstIP.IsValid() && pfx.Contains(metadata.DstIP), adapterV)
    }

    public func Adapter(): String {
        return adapterV
    }

    public func Payload(): String {
        return pfx.toString()
    }

    public func ProviderNames(): Array<String> {
        return Array<String>(0, repeat: "")
    }

    public func CidrPrefix(): netip.Prefix {
        return pfx
    }

    public func CidrIsSource(): Bool {
        return false
    }

    public func CidrNoResolve(): Bool {
        return false
    }
}

class StubAlwaysRule <: constant.Rule {
    let adapterV: String
    let probe: RuleProbe

    init(adapter: String, probe: RuleProbe) {
        this.adapterV = adapter
        this.probe = probe
    }

    public func RuleType(): constant.RuleType {
        return constant.RuleType.MATCH
    }

    public func Match(_: constant.Metadata, _: constant.RuleMatchHelper): (Bool, String) {
        probe.matches += 1
        return (true, adapterV)
    }

    public func Adapter(): String {
        return adapterV
    }

    public func Payload(): String {
        return ""
    }

    public func ProviderNames(): Array<String> {
        return Array<String>(0, repeat: "")
    }
}

class StubProxy <: constant.Proxy {
    let nameV: String

    init(name: String) {
        this.nameV = name
    }

    public func Name(): String {
        return nameV
    }

    public func Type(): constant.AdapterType {
        return constant.AdapterType.Direct
    }

    public func Addr(): String {
        return ""
    }

    public func SupportUDP(): Bool {
        return true
    }

    public func ProxyInfo(): constant.ProxyInfo {
        return constant.ProxyInfo()
    }

    public func MarshalJSON(): Array<Byte> {
        return Array<Byte>(0, repeat: UInt8(0))
    }

    public func DialContext(_: context.Context, _: constant.Metadata): constant.Conn {
        throw Exception("stub proxy: DialContext not used")
    }

    public func ListenPacketContext(_: context.Context, _: constant.Metadata): constant.PacketConn {
        throw Exception("stub proxy: ListenPacketContext not used")
    }

    public func SupportUOT(): Bool {
        return false
    }

    public func IsL3Protocol(_: constant.Metadata): Bool {
        return false
    }

    public func Unwrap(_: constant.Metadata, _: Bool): Option<constant.Proxy> {
        return None
    }

    public func Close(): Unit {
    }

    public func Adapter(): constant.ProxyAdapter {
        return this
    }

    public func AliveForTestUrl(_: String): Bool {
        return true
    }

    public func DelayHistory(): Array<constant.DelayHistory> {
        return Array<constant.DelayHistory>(0, repeat: constant.DelayHistory(0, UInt16(0)))
    }

    public func ExtraDelayHistories(): HashMap<String, constant.ProxyState> {
        return HashMap<String, constant.ProxyState>()
    }

    public func LastDelayForTestUrl(_: String): UInt16 {
        return UInt16(1)
    }

    public func URLTest(_: context.Context, _: String, _: utils.IntRanges<UInt16>): UInt16 {
        return UInt16(1)
    }
}

func stubProxies(): HashMap<String, constant.Proxy> {
    let m = HashMap<String, constant.Proxy>()
    m.add("P1", StubProxy("P1"))
    m.add("DIRECT", StubProxy("DIRECT"))
    return m
}

func installTable(rules: Array<constant.Rule>): Unit {
    UpdateProxies(stubProxies(), HashMap<String, P.ProxyProvider>())
    UpdateRules(rules, HashMap<String, Array<constant.Rule>>(), HashMap<String, P.RuleProvider>())
}

// twoRuleTable：域名规则 + MATCH 兜底（两条 < MinFoldSegment，走线性段）。
func twoRuleTable(probe: RuleProbe): Array<constant.Rule> {
    let l = ArrayList<constant.Rule>()
    l.add(StubDomainRule("hit.example", "P1", probe))
    l.add(StubAlwaysRule("DIRECT", probe))
    return l.toArray()
}

func newMeta(host: String): constant.Metadata {
    let m = constant.Metadata()
    m.Host = host
    return m
}

// Resolver：可改答案的解析桩（闭包捕获类引用，字段可写）。
class Resolver {
    var answer: String
    var calls: Int64 = 0

    init(a: String) {
        this.answer = a
    }
}

@Test
class MatchCacheTests {
    @TestCase
    func hotRepeatHitMatchesFullScanAndUpdateRulesInvalidates() {
        let probe = RuleProbe()
        installTable(twoRuleTable(probe))
        matchCache.clear()

        let gen0 = RuleGeneration()
        let helper = constant.RuleMatchHelper(None, None, None)

        let r1 = matchRules(currentSnapshot(), newMeta("hit.example"), helper)
        @Expect(r1[0].isSome(), true)
        @Expect(r1[0].getOrThrow().Name(), "P1")
        @Expect(matchCache.size(), 1)
        let scannedAfterFirst = probe.matches

        // 热重复命中：结果逐字一致，且不再整表扫描
        let r2 = matchRules(currentSnapshot(), newMeta("hit.example"), helper)
        @Expect(r2[0].isSome(), true)
        @Expect(r2[0].getOrThrow().Name(), "P1")
        @Expect(probe.matches, scannedAfterFirst)
        @Expect(matchCache.size(), 1)

        // 未命中的 host 走另一条键，不污染上面那条
        let r3 = matchRules(currentSnapshot(), newMeta("other.example"), helper)
        @Expect(r3[0].getOrThrow().Name(), "DIRECT")
        @Expect(matchCache.size(), 2)

        // UpdateRules 换表：代际 +1 且旧条目整表作废
        installTable(twoRuleTable(probe))
        @Expect(RuleGeneration(), gen0 + 1)
        @Expect(matchCache.size(), 0)
    }

    @TestCase
    func dnsDriftOnCacheHitForcesFullRescanInsteadOfStaleRoute() {
        let probeCidr = RuleProbe()
        let probeAlways = RuleProbe()
        let rules = ArrayList<constant.Rule>()
        rules.add(StubCidrRule("10.0.0.0/8", "P1", probeCidr))
        rules.add(StubAlwaysRule("DIRECT", probeAlways))
        installTable(rules.toArray())
        matchCache.clear()

        let dns = Resolver("10.1.2.3")

        // 第一发：解析命中 P1，入缓存
        let m1 = newMeta("dns.test")
        let h1 = constant.RuleMatchHelper(Some({ =>
            dns.calls += 1
            m1.DstIP = netip.MustParseAddr(dns.answer)
        }), None, None)
        let r1 = matchRules(currentSnapshot(), m1, h1)
        @Expect(r1[0].getOrThrow().Name(), "P1")
        @Expect(dns.calls, 1)
        @Expect(probeCidr.matches, 1)
        @Expect(probeAlways.matches, 0)
        @Expect(matchCache.size(), 1)

        // 第二发：同一答案 ⇒ 命中缓存，副作用被重放，落点一致 ⇒ 不再整表扫描
        let m2 = newMeta("dns.test")
        let h2 = constant.RuleMatchHelper(Some({ =>
            dns.calls += 1
            m2.DstIP = netip.MustParseAddr(dns.answer)
        }), None, None)
        let r2 = matchRules(currentSnapshot(), m2, h2)
        @Expect(r2[0].getOrThrow().Name(), "P1")
        @Expect(dns.calls, 2)
        @Expect(probeCidr.matches, 1)
        @Expect(probeAlways.matches, 0)

        // 第三发：DNS 这次解析出别的网段 ⇒ 落点漂移 ⇒ 必须整表重扫，绝不返回陈旧路由
        dns.answer = "8.8.8.8"
        let m3 = newMeta("dns.test")
        let h3 = constant.RuleMatchHelper(Some({ =>
            dns.calls += 1
            m3.DstIP = netip.MustParseAddr(dns.answer)
        }), None, None)
        let r3 = matchRules(currentSnapshot(), m3, h3)
        @Expect(r3[0].getOrThrow().Name(), "DIRECT")
        @Expect(probeCidr.matches, 2)
        @Expect(probeAlways.matches, 1)
    }

    @TestCase
    func lruEvictsOldestBeyondCapacityWithoutError() {
        matchCache.clear()
        let cap = matchCache.capacity()
        @Expect(cap > 0, true)

        var i: Int64 = 0
        while (i < cap + 128) {
            matchCache.put("k${i}", MatchCacheEntry(true, None, "", false, false, netip.Addr(),
                "", "", UInt32(0)))
            i += 1
        }
        @Expect(matchCache.size(), cap)

        // 最早的 128 个键已被淘汰，最新的仍在
        @Expect(matchCache.get("k0").isNone(), true)
        @Expect(matchCache.get("k127").isNone(), true)
        @Expect(matchCache.get("k128").isSome(), true)
        @Expect(matchCache.get("k${cap + 127}").isSome(), true)

        // 命中会刷新次序：k128 被取用后，最久未用变成 k129
        let _ = matchCache.get("k128")
        matchCache.put("kX", MatchCacheEntry(true, None, "", false, false, netip.Addr(), "", "",
            UInt32(0)))
        @Expect(matchCache.get("k129").isNone(), true)
        @Expect(matchCache.get("k128").isSome(), true)

        matchCache.clear()
        @Expect(matchCache.size(), 0)
    }

    @TestCase
    func cacheKeyCoversEveryRoutingDimension() {
        let base = newMeta("a.example")
        base.DstIP = netip.MustParseAddr("10.1.2.3")
        base.SrcIP = netip.MustParseAddr("192.168.1.9")
        base.DstPort = UInt16(443)
        base.SrcPort = UInt16(51000)
        base.InPort = UInt16(7890)
        base.InName = "in"
        base.InUser = "u"
        base.Process = "curl"
        base.ProcessPath = "/usr/bin/curl"
        base.Uid = UInt32(1000)
        base.DSCP = UInt8(46)
        base.RematchName = "rm"
        base.SpecialRules = "sub"

        let k0 = buildMatchCacheKey(base, 1, 2, 3, 4)

        // 同输入同键
        @Expect(buildMatchCacheKey(base, 1, 2, 3, 4), k0)

        // 逐维扰动都必须换键
        let mutants = ArrayList<constant.Metadata>()
        mutants.add(mutate(base, { m: constant.Metadata => m.Host = "b.example" }))
        mutants.add(mutate(base, { m: constant.Metadata => m.DstIP = netip.MustParseAddr("10.1.2.4") }))
        mutants.add(mutate(base, { m: constant.Metadata => m.SrcIP = netip.MustParseAddr("192.168.1.10") }))
        mutants.add(mutate(base, { m: constant.Metadata => m.DstPort = UInt16(80) }))
        mutants.add(mutate(base, { m: constant.Metadata => m.SrcPort = UInt16(51001) }))
        mutants.add(mutate(base, { m: constant.Metadata => m.InPort = UInt16(7891) }))
        mutants.add(mutate(base, { m: constant.Metadata => m.InName = "in2" }))
        mutants.add(mutate(base, { m: constant.Metadata => m.InUser = "u2" }))
        mutants.add(mutate(base, { m: constant.Metadata => m.Process = "wget" }))
        mutants.add(mutate(base, { m: constant.Metadata => m.ProcessPath = "/usr/bin/wget" }))
        mutants.add(mutate(base, { m: constant.Metadata => m.Uid = UInt32(1001) }))
        mutants.add(mutate(base, { m: constant.Metadata => m.DSCP = UInt8(0) }))
        mutants.add(mutate(base, { m: constant.Metadata => m.RematchName = "rm2" }))
        mutants.add(mutate(base, { m: constant.Metadata => m.SpecialRules = "sub2" }))
        @Expect(mutants.size, 14)
        for (mm in mutants) {
            @Expect(buildMatchCacheKey(mm, 1, 2, 3, 4) != k0, true)
        }

        // 四把代际各自独立参与键
        @Expect(buildMatchCacheKey(base, 2, 2, 3, 4) != k0, true)
        @Expect(buildMatchCacheKey(base, 1, 3, 3, 4) != k0, true)
        @Expect(buildMatchCacheKey(base, 1, 2, 4, 4) != k0, true)
        @Expect(buildMatchCacheKey(base, 1, 2, 3, 5) != k0, true)

        // 长度前缀：字段边界不得被内容跨越伪造（"ab"+"c" ≠ "a"+"bc"）
        let x = newMeta("")
        x.InName = "ab"
        x.InUser = "c"
        let y = newMeta("")
        y.InName = "a"
        y.InUser = "bc"
        @Expect(buildMatchCacheKey(x, 0, 0, 0, 0) != buildMatchCacheKey(y, 0, 0, 0, 0), true)
    }

    @TestCase
    func sameLandingRejectsAnyDriftOfTheScannedSideEffects() {
        let m = newMeta("x.example")
        m.DstIP = netip.MustParseAddr("10.1.2.3")
        m.Process = "curl"
        m.ProcessPath = "/usr/bin/curl"
        m.Uid = UInt32(1000)

        let e = MatchCacheEntry(false, None, "P1", true, true, m.DstIP, m.Process, m.ProcessPath,
            m.Uid)
        @Expect(e.sameLanding(m), true)

        let d1 = newMeta("x.example")
        d1.DstIP = netip.MustParseAddr("10.9.9.9")
        d1.Process = "curl"
        d1.ProcessPath = "/usr/bin/curl"
        d1.Uid = UInt32(1000)
        @Expect(e.sameLanding(d1), false)

        let d2 = newMeta("x.example")
        d2.DstIP = netip.MustParseAddr("10.1.2.3")
        d2.Process = "wget"
        d2.ProcessPath = "/usr/bin/curl"
        d2.Uid = UInt32(1000)
        @Expect(e.sameLanding(d2), false)

        let d3 = newMeta("x.example")
        d3.DstIP = netip.MustParseAddr("10.1.2.3")
        d3.Process = "curl"
        d3.ProcessPath = "/usr/bin/wget"
        d3.Uid = UInt32(1000)
        @Expect(e.sameLanding(d3), false)

        let d4 = newMeta("x.example")
        d4.DstIP = netip.MustParseAddr("10.1.2.3")
        d4.Process = "curl"
        d4.ProcessPath = "/usr/bin/curl"
        d4.Uid = UInt32(1001)
        @Expect(e.sameLanding(d4), false)
    }
}

// mutate：复制一份 metadata 后按闭包改动单个维度（避免逐维手写 14 份样板）。
func mutate(src: constant.Metadata, f: (constant.Metadata) -> Unit): constant.Metadata {
    let m = constant.Metadata()
    m.NetWork = src.NetWork
    m.Type = src.Type
    m.SrcIP = src.SrcIP
    m.DstIP = src.DstIP
    m.SrcPort = src.SrcPort
    m.DstPort = src.DstPort
    m.InIP = src.InIP
    m.InPort = src.InPort
    m.InName = src.InName
    m.InUser = src.InUser
    m.RematchName = src.RematchName
    m.Host = src.Host
    m.Uid = src.Uid
    m.Process = src.Process
    m.ProcessPath = src.ProcessPath
    m.SpecialRules = src.SpecialRules
    m.DSCP = src.DSCP
    f(m)
    return m
}
