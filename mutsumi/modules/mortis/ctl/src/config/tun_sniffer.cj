package mortis_ctl.config

// 对照 mihomo config/config.go 的结果结构（General/Inbound/.../Config）与全部
// parse* 子解析器。差异说明：
// 1. Go 的 struct 内嵌（General 内嵌 Inbound）在 Cangjie 用显式字段 Inbound 承载，
//    访问路径为 general.Inbound.Tun（上游 general.Tun）。
// 2. parseProxies 已回补（二十一批，adapter/provider/outboundgroup 组件就绪）；
//    parseListeners 仍依赖 listener 组件（未移植 [-]），直接抛异常。
// 3. temporaryUpdateGeneral 为上游 go:linkname hack，此处直接内联（批 158：
//    仅 geodata 7 全局，parse 结束后回滚；UA/ETag 临时项仍未复刻）。
// 4. dns.ParseNameServer wireguard init hook 跳过（wireguard 未移植）。
// 5. 各子解析器失败抛 IllegalArgumentException；顶层 Parse/ParseRawConfig 捕获
//    转为 (Option<Config>, Option<Exception>)。
// 6. AuthUser 内聚于本包（上游 component/auth 未移植，仅 hub 需要）。

import std.collection.{ArrayList, HashMap, HashSet}
import std.sort.sort
import std.time.DateTime

import mutsumi_outbound.adapter.{NewProxy, ParseProxy, ProxyOption}
import mutsumi_outbound.adapter.outbound
import mutsumi_outbound.adapter.outboundgroup
import mutsumi_outbound.adapter.provider
import mutsumi_base.common.net
import mutsumi_base.common.netip
import mutsumi_base.common.orderedmap.OrderedMap
import mutsumi_base.common.url
import mutsumi_base.common.utils
import mutsumi_core.component.cidr
import mutsumi_core.component.fakeip
import mutsumi_core.component.geodata
import mutsumi_core.component.process
import mutsumi_core.component.resolver
import mutsumi_core.component.sniffer
import mutsumi_core.component.trie
import mutsumi_contract.constant
import mutsumi_contract.constant.provider as P
import mutsumi_contract.constant.sniffer as snifferTypes
import mutsumi_core.dns
import mutsumi_inbound.listener.config as LC
import mutsumi_inbound.listener.inbound as IN
import mutsumi_log.log
import raana_clash
import mutsumi_core.rules as R
import mutsumi_core.rules.common as RC
import mutsumi_core.rules.provider as RP
import mutsumi_core.rules.wrapper as RW

// === AuthUser（上游 component/auth/auth.go）===

// AuthUser 内聚于 config 包：MiaoMeng 未建 auth 包（listener/reality 等未移植 [-]）。

public func parseAuthentication(rawRecords: ArrayList<String>): Array<AuthUser> {
    let users = ArrayList<AuthUser>()
    for (line in rawRecords) {
        let colon = line.indexOf(":")
        if (colon.isSome()) {
            let i = colon.getOrThrow()
            users.add(AuthUser(user: line[0..i], pass: line[(i + 1)..line.size]))
        }
    }
    return users.toArray()
}

func parseIPV6(rawCfg: raana_clash.ClashConfigIR): Unit {
    if (!rawCfg.IPv6 || !verifyIP6()) {
        rawCfg.DNS.FakeIPRange6 = ""
        rawCfg.Tun.Inet6Address.clear()
    }
}

// public：供 verify 向量测试。
public func parseTun(rawTun: raana_clash.TunConfigIR, dnsCfg: DNS, general: General): Unit {
    var tunAddressPrefix = dnsCfg.FakeIPRange
    if (!tunAddressPrefix.IsValid()) {
        tunAddressPrefix = netip.MustParsePrefix("198.18.0.1/16")
    }
    tunAddressPrefix = netip.PrefixFrom(tunAddressPrefix.addr, 30)

    let t = LC.Tun()
    t.Enable = rawTun.Enable
    t.Device = rawTun.Device
    t.Stack = constant.ParseTUNStack(rawTun.Stack)
    t.DNSMode = rawTun.DNSMode
    t.DNSHijack = rawTun.DNSHijack
    t.AutoRoute = rawTun.AutoRoute
    t.AutoDetectInterface = rawTun.AutoDetectInterface
    t.MTU = rawTun.MTU
    t.GSO = rawTun.GSO
    t.GSOMaxSize = rawTun.GSOMaxSize
    t.Inet4Address = ArrayList<netip.Prefix>([tunAddressPrefix])
    t.Inet6Address = rawTun.Inet6Address
    t.IPRoute2TableIndex = rawTun.IPRoute2TableIndex
    t.IPRoute2RuleIndex = rawTun.IPRoute2RuleIndex
    t.AutoRedirect = rawTun.AutoRedirect
    t.AutoRedirectInputMark = rawTun.AutoRedirectInputMark
    t.AutoRedirectOutputMark = rawTun.AutoRedirectOutputMark
    t.AutoRedirectIPRoute2FallbackRuleIndex = rawTun.AutoRedirectIPRoute2FallbackRuleIndex
    t.LoopbackAddress = rawTun.LoopbackAddress
    t.StrictRoute = rawTun.StrictRoute
    t.RouteAddress = rawTun.RouteAddress
    t.RouteAddressSet = rawTun.RouteAddressSet
    t.RouteExcludeAddress = rawTun.RouteExcludeAddress
    t.RouteExcludeAddressSet = rawTun.RouteExcludeAddressSet
    t.IncludeInterface = rawTun.IncludeInterface
    t.ExcludeInterface = rawTun.ExcludeInterface
    t.IncludeUID = rawTun.IncludeUID
    t.IncludeUIDRange = rawTun.IncludeUIDRange
    t.ExcludeUID = rawTun.ExcludeUID
    t.ExcludeUIDRange = rawTun.ExcludeUIDRange
    t.ExcludeSrcPort = rawTun.ExcludeSrcPort
    t.ExcludeSrcPortRange = rawTun.ExcludeSrcPortRange
    t.ExcludeDstPort = rawTun.ExcludeDstPort
    t.ExcludeDstPortRange = rawTun.ExcludeDstPortRange
    t.IncludeAndroidUser = rawTun.IncludeAndroidUser
    t.IncludePackage = rawTun.IncludePackage
    t.ExcludePackage = rawTun.ExcludePackage
    t.IncludeMACAddress = rawTun.IncludeMACAddress
    t.ExcludeMACAddress = rawTun.ExcludeMACAddress
    t.EndpointIndependentNat = rawTun.EndpointIndependentNat
    t.UDPTimeout = rawTun.UDPTimeout
    t.ICMPTimeout = rawTun.ICMPTimeout
    t.DisableICMPForwarding = rawTun.DisableICMPForwarding
    t.CongestionController = rawTun.CongestionController
    t.FileDescriptor = rawTun.FileDescriptor
    t.Inet4RouteAddress = rawTun.Inet4RouteAddress
    t.Inet6RouteAddress = rawTun.Inet6RouteAddress
    t.Inet4RouteExcludeAddress = rawTun.Inet4RouteExcludeAddress
    t.Inet6RouteExcludeAddress = rawTun.Inet6RouteExcludeAddress
    t.RecvMsgX = rawTun.RecvMsgX
    t.SendMsgX = rawTun.SendMsgX
    t.ProcessorsPerChannel = rawTun.ProcessorsPerChannel
    general.Inbound.Tun = t
}

// public：供 verify 向量测试。
public func parseTuicServer(rawTuic: raana_clash.TuicServerIR, general: General): Unit {
    let t = LC.TuicServer()
    t.Enable = rawTuic.Enable
    t.Listen = rawTuic.Listen
    t.Token = rawTuic.Token
    t.Users = rawTuic.Users
    t.Certificate = rawTuic.Certificate
    t.PrivateKey = rawTuic.PrivateKey
    t.CongestionController = rawTuic.CongestionController
    t.MaxIdleTime = rawTuic.MaxIdleTime
    t.AuthenticationTimeout = rawTuic.AuthenticationTimeout
    t.ALPN = rawTuic.ALPN
    t.MaxUdpRelayPacketSize = rawTuic.MaxUdpRelayPacketSize
    t.CWND = rawTuic.CWND
    general.Inbound.TuicServer = t
}

// public：供 verify 向量测试。
public func parseSniffer(snifferRaw: raana_clash.SnifferConfigIR,
        ruleProviders: HashMap<String, P.RuleProvider>): sniffer.Config {
    let snifferConfig = sniffer.Config()
    snifferConfig.Enable = snifferRaw.Enable
    snifferConfig.ForceDnsMapping = snifferRaw.ForceDnsMapping
    snifferConfig.ParsePureIp = snifferRaw.ParsePureIp
    let loadSniffer = HashMap<snifferTypes.Type, sniffer.SnifferConfig>()

    if (snifferRaw.Sniff.size != 0) {
        for ((sniffType, sniffConfigRaw) in snifferRaw.Sniff) {
            var find = false
            let ports = utils.NewUInt16RangesFromList(sniffConfigRaw.Ports.toArray())
            var overrideDest = snifferRaw.OverrideDest
            if (sniffConfigRaw.OverrideDest.isSet()) {
                overrideDest = sniffConfigRaw.OverrideDest.get()
            }
            for (snifferType in snifferTypes.List) {
                if (snifferType.toString() == utils.ToUpper(sniffType)) {
                    find = true
                    let sc = sniffer.SnifferConfig()
                    sc.Ports = ports
                    sc.OverrideDest = overrideDest
                    loadSniffer.add(snifferType, sc)
                }
            }
            if (!find) {
                throw IllegalArgumentException("not find the sniffer[${sniffType}]")
            }
        }
    } else {
        if (snifferConfig.Enable && snifferRaw.Sniffing.size != 0) {
            // Deprecated: Use Sniff instead
            log.Warnln("Deprecated: Use Sniff instead")
        }
        let globalPorts = utils.NewUInt16RangesFromList(snifferRaw.Ports.toArray())
        for (snifferName in snifferRaw.Sniffing) {
            var find = false
            for (snifferType in snifferTypes.List) {
                if (snifferType.toString() == utils.ToUpper(snifferName)) {
                    find = true
                    let sc = sniffer.SnifferConfig()
                    sc.Ports = globalPorts
                    sc.OverrideDest = snifferRaw.OverrideDest
                    loadSniffer.add(snifferType, sc)
                }
            }
            if (!find) {
                throw IllegalArgumentException("not find the sniffer[${snifferName}]")
            }
        }
    }
    snifferConfig.Sniffers = loadSniffer

    snifferConfig.ForceDomain = parseDomain(snifferRaw.ForceDomain, None, "sniffer.force-domain",
        ruleProviders)
    snifferConfig.SkipSrcAddress = parseIPCIDR(snifferRaw.SkipSrcAddress, None,
        "sniffer.skip-src-address", ruleProviders)
    snifferConfig.SkipDstAddress = parseIPCIDR(snifferRaw.SkipDstAddress, None,
        "sniffer.skip-dst-address", ruleProviders)
    snifferConfig.SkipDomain = parseDomain(snifferRaw.SkipDomain, None, "sniffer.skip-domain",
        ruleProviders)
    return snifferConfig
}

func parseIPCIDR(addresses: ArrayList<String>, cidrSet0: Option<cidr.IpCidrSet>,
        adapterName: String, ruleProviders: HashMap<String, P.RuleProvider>): Array<constant.IpMatcher> {
    let matchers = ArrayList<constant.IpMatcher>()
    var cidrSet = cidrSet0
    for (ipcidr in addresses) {
        let ipcidrLower = utils.ToLower(ipcidr)
        if (ipcidrLower.startsWith("geoip:")) {
            let subkeys = ipcidr.split(":")
            for (country in subkeys[1].split(",")) {
                matchers.add(RC.NewGEOIP(country, adapterName, false, false))
            }
        } else if (ipcidrLower.startsWith("rule-set:")) {
            let subkeys = ipcidr.split(":")
            for (domainSetName in subkeys[1].split(",")) {
                matchers.add(parseIPRuleSet(domainSetName, adapterName, ruleProviders))
            }
        } else {
            if (cidrSet.isNone()) {
                cidrSet = Some(cidr.IpCidrSet())
            }
            match ((cidrSet.getOrThrow()).AddIpCidrForString(ipcidr)) {
                case Some(e) =>
                    throw e
                case None =>
                    ()
            }
        }
    }
    match (cidrSet) {
        case Some(s) =>
            if (!s.IsEmpty()) {
                match (s.Merge()) {
                    case Some(e) =>
                        throw e
                    case None =>
                        ()
                }
                matchers.add(s)
            }
        case None =>
            ()
    }
    return matchers.toArray()
}

func parseDomain(domains: ArrayList<String>, domainSetBuilder0: Option<trie.DomainSetBuilder>,
        adapterName: String, ruleProviders: HashMap<String, P.RuleProvider>): Array<constant.DomainMatcher> {
    let matchers = ArrayList<constant.DomainMatcher>()
    var domainSetBuilder = domainSetBuilder0
    var idx: Int64 = 0
    for (domain in domains) {
        let domainLower = utils.ToLower(domain)
        if (domainLower.startsWith("geosite:")) {
            let subkeys = domain.split(":")
            for (country in subkeys[1].split(",")) {
                matchers.add(RC.NewGEOSITE(country, adapterName))
            }
        } else if (domainLower.startsWith("rule-set:")) {
            let subkeys = domain.split(":")
            for (domainSetName in subkeys[1].split(",")) {
                matchers.add(parseDomainRuleSet(domainSetName, adapterName, ruleProviders))
            }
        } else {
            if (domainSetBuilder.isNone()) {
                domainSetBuilder = Some(trie.DomainSetBuilder())
            }
            match ((domainSetBuilder.getOrThrow()).Insert(domain)) {
                case Some(e) =>
                    throw IllegalArgumentException("${adapterName}[${idx}]: ${e.message}")
                case None =>
                    ()
            }
        }
        idx += 1
    }
    match (domainSetBuilder) {
        case Some(b) =>
            if (!b.IsEmpty()) {
                matchers.add(DomainSetMatcher(b.Build()))
            }
        case None =>
            ()
    }
    return matchers.toArray()
}

// DomainSetMatcher 将 trie.DomainSet 适配为 constant.DomainMatcher。
// 原因：trie 包不能 import constant（会与 constant→dialer→resolver→trie 成环），
// 跨包 extend 实现接口也被编译器禁止（"imported type cannot extend imported interface"）。
class DomainSetMatcher <: constant.DomainMatcher {
    private let ds: trie.DomainSet

    public init(ds: trie.DomainSet) {
        this.ds = ds
    }

    public func MatchDomain(domain: String): Bool {
        return ds.MatchDomain(domain)
    }
}

func parseIPRuleSet(domainSetName: String, adapterName: String,
        ruleProviders: HashMap<String, P.RuleProvider>): constant.IpMatcher {
    let rpOpt = ruleProviders.get(domainSetName)
    if (rpOpt.isNone()) {
        throw IllegalArgumentException("not found rule-set: ${domainSetName}")
    }
    let rp = rpOpt.getOrThrow()
    if (rp.Behavior() == P.RuleBehavior.Domain) {
        throw IllegalArgumentException("rule provider type error, expect ipcidr,actual " +
            "${(rp.Behavior()).toString()}")
    }
    if (rp.Behavior() == P.RuleBehavior.Classical) {
        log.Warnln("${rp.Name()} provider is ${(rp.Behavior()).toString()}, " +
            "only matching it contain ip rule")
    }
    return RP.RuleSet(domainSetName, adapterName, false, true)
}

func parseDomainRuleSet(domainSetName: String, adapterName: String,
        ruleProviders: HashMap<String, P.RuleProvider>): constant.DomainMatcher {
    let rpOpt = ruleProviders.get(domainSetName)
    if (rpOpt.isNone()) {
        throw IllegalArgumentException("not found rule-set: ${domainSetName}")
    }
    let rp = rpOpt.getOrThrow()
    if (rp.Behavior() == P.RuleBehavior.IPCIDR) {
        throw IllegalArgumentException("rule provider type error, expect domain,actual " +
            "${(rp.Behavior()).toString()}")
    }
    if (rp.Behavior() == P.RuleBehavior.Classical) {
        log.Warnln("${rp.Name()} provider is ${(rp.Behavior()).toString()}, " +
            "only matching it contain domain rule")
    }
    return RP.RuleSet(domainSetName, adapterName, false, true)
}
