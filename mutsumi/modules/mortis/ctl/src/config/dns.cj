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

public func parseHosts(cfg: raana_clash.ClashConfigIR): trie.DomainTrie<resolver.HostValue> {
    let tree = trie.DomainTrie<resolver.HostValue>()

    // add default hosts
    let loopbackBytes: Array<Byte> = [127, 0, 0, 1]
    let (hostValue, _) = resolver.NewHostValueByIPs(
        Array<netip.Addr>(1, { _ => netip.AddrFrom4(loopbackBytes) }))
    match (tree.Insert("localhost", hostValue)) {
        case Some(e) =>
            log.Errorln("insert localhost to host error: ${e.message}")
        case None =>
            ()
    }

    if (cfg.Hosts.size != 0) {
        for ((domain, anyValue) in cfg.Hosts) {
            let (hosts0, err0) = utils.ToStringSlice(anyValue)
            if (err0.isSome()) {
                throw (err0.getOrThrow())
            }
            let hosts = hosts0
            if (hosts.size == 1 && hosts[0] == "lan") {
                // 差异：std 无接口枚举（InterfaceAddrs 不可用），无法展开本机地址，
                // 保持 ["lan"] 并记录错误（上游仅在 InterfaceAddrs 失败时走此路径）
                log.Errorln("insert lan to host error: InterfaceAddrs not supported")
            }
            let (value, errV) = resolver.NewHostValue(hosts)
            if (errV.isSome()) {
                throw IllegalArgumentException("${anyToDisplay(anyValue)} is not a valid value")
            }
            let hv = value
            if (hv.IsDomain) {
                var nodeOpt = tree.Search(hv.Domain)
                while (nodeOpt.isSome()) {
                    let node = nodeOpt.getOrThrow()
                    let data = node.Data()
                    if (!data.IsDomain) {
                        break
                    }
                    if (data.Domain == domain) {
                        throw IllegalArgumentException(
                            "${domain}, there is a cycle in domain name mapping")
                    }
                    nodeOpt = tree.Search(data.Domain)
                }
            }
            match (tree.Insert(domain, hv)) {
                case Some(e) =>
                    log.Warnln("skip invalid hosts entry: ${e.message}")
                case None =>
                    ()
            }
        }
    }
    tree.Optimize()
    return tree
}

func hostWithDefaultPort(host: String, defPort: String): (String, Option<Exception>) {
    var hostname = ""
    var port = ""
    try {
        let hp = net.SplitHostPort(host)
        hostname = hp.Host
        port = hp.Port
    } catch (e: Exception) {
        if (!e.message.contains("missing port")) {
            return ("", Some(e))
        }
        let host2 = host + ":" + defPort
        try {
            let hp = net.SplitHostPort(host2)
            hostname = hp.Host
            port = hp.Port
        } catch (e2: Exception) {
            return ("", Some(e2))
        }
    }
    return (net.JoinHostPort(hostname, port), None)
}

// nsSchemeResult 为 parseNameServer 各 scheme 分支的统一返回。
struct nsSchemeResult {
    let addr: String
    let dnsNetType: String
    let err: Option<Exception>

    init(addr: String, dnsNetType: String, err: Option<Exception>) {
        this.addr = addr
        this.dnsNetType = dnsNetType
        this.err = err
    }
}

// 各 scheme 分支（match 多语句臂需提取辅助函数）
func nsUDP(u: url.URL): nsSchemeResult {
    let (addr, err) = hostWithDefaultPort(u.host, "53")
    return nsSchemeResult(addr, "", err) // UDP
}

func nsTCP(u: url.URL): nsSchemeResult {
    let (addr, err) = hostWithDefaultPort(u.host, "53")
    return nsSchemeResult(addr, "tcp", err) // TCP
}

func nsTLS(u: url.URL): nsSchemeResult {
    let (addr, err) = hostWithDefaultPort(u.host, "853")
    return nsSchemeResult(addr, "tls", err) // DNS over TLS
}

func nsHTTP(u: url.URL): nsSchemeResult {
    let (addr443, err443) = hostWithDefaultPort(u.host, "443")
    var addr = addr443
    var err = err443
    if (u.scheme == "http") {
        let (addr80, err80) = hostWithDefaultPort(u.host, "80")
        addr = addr80
        err = err80
    }
    if (err.isNone()) {
        let clearURL = url.URL()
        clearURL.scheme = u.scheme
        clearURL.host = addr
        clearURL.path = u.path
        clearURL.user = u.user
        addr = clearURL.String()
    }
    return nsSchemeResult(addr, "https", err) // DNS over HTTPS
}

func nsQUIC(u: url.URL): nsSchemeResult {
    let (addr, err) = hostWithDefaultPort(u.host, "853")
    return nsSchemeResult(addr, "quic", err) // DNS over QUIC
}

func nsSystem(_: url.URL): nsSchemeResult {
    return nsSchemeResult("", "system", None) // System DNS
}

func nsTailscale(u: url.URL): nsSchemeResult {
    if (u.host == "") {
        return nsSchemeResult("", "tailscale", Some(Exception("missing Tailscale proxy name")))
    }
    return nsSchemeResult(u.host, "tailscale", None)
}

func nsEasyTier(u: url.URL): nsSchemeResult {
    if (u.host == "") {
        return nsSchemeResult("", "easytier", Some(Exception("missing EasyTier proxy name")))
    }
    return nsSchemeResult(u.host, "easytier", None)
}

func nsDHCP(_: url.URL, server: String): nsSchemeResult {
    var addr = server // dhcp://some special notation cannot be parsed by url
    if (server.startsWith("dhcp://")) {
        addr = server["dhcp://".size..server.size]
    }
    if (addr == "system") { // Compatible with old writing "dhcp://system"
        return nsSchemeResult("", "system", None)
    }
    return nsSchemeResult(addr, "dhcp", None) // UDP from DHCP
}

func nsRCode(u: url.URL): nsSchemeResult {
    let addr = u.host
    match (addr) {
        case "success" | "format_error" | "server_failure" | "name_error" | "not_implemented" |
            "refused" =>
            return nsSchemeResult(addr, "rcode", None)
        case _ =>
            return nsSchemeResult(addr, "rcode",
                Some(Exception("unsupported RCode type: ${addr}")))
    }
}

// parseNameServer 解析 DNS 服务器列表（失败抛异常）。
// 差异：上游 init() 将其挂到 dns.ParseNameServer 供 wireguard 使用，跳过（未移植）。
// public：供 verify 向量测试。
public func parseNameServer(servers: ArrayList<String>, respectRules: Bool,
        preferH3: Bool): Array<dns.NameServer> {
    let nameservers = ArrayList<dns.NameServer>()
    var idx: Int64 = 0
    for (server0 in servers) {
        let server = parsePureDNSServer(server0)
        var u: url.URL
        try {
            u = url.Parse(server)
        } catch (e: Exception) {
            throw IllegalArgumentException("DNS NameServer[${idx}] format error: ${e.message}")
        }

        var proxyName = ""
        let params = HashMap<String, String>()
        for (s in u.fragment.split("&")) {
            let eq = s.indexOf("=")
            if (eq.isNone()) {
                proxyName = s
            } else {
                let i = eq.getOrThrow()
                params.add(s[0..i], s[(i + 1)..s.size])
            }
        }

        var r: nsSchemeResult
        match (u.scheme) {
            case "udp" =>
                r = nsUDP(u)
            case "tcp" =>
                r = nsTCP(u)
            case "tls" =>
                r = nsTLS(u)
            case "http" | "https" =>
                r = nsHTTP(u)
            case "quic" =>
                r = nsQUIC(u)
            case "system" =>
                r = nsSystem(u)
            case "ts" | "tailscale" =>
                r = nsTailscale(u)
            case "et" | "easytier" =>
                r = nsEasyTier(u)
            case "dhcp" =>
                r = nsDHCP(u, server)
            case "rcode" =>
                r = nsRCode(u)
            case _ =>
                throw IllegalArgumentException("DNS NameServer[${idx}] unsupport scheme: ${u.scheme}")
        }

        if (r.err.isSome()) {
            throw IllegalArgumentException("DNS NameServer[${idx}] format error: ${(r.err.getOrThrow()).message}")
        }

        if (respectRules && proxyName.size == 0) {
            proxyName = dns.DnsRespectRules
        }

        let nameserver = dns.NameServer(
            net: r.dnsNetType,
            addr: r.addr,
            proxyName: proxyName,
            params: params,
            preferH3: preferH3,
        )
        var dup = false
        for (ns in nameservers) {
            if (ns.Equal(nameserver)) {
                dup = true
                break
            }
        }
        if (dup) {
            idx += 1
            continue // skip duplicates nameserver
        }
        nameservers.add(nameserver)
        idx += 1
    }
    return nameservers.toArray()
}

// parsePureDNSServer 补全 DNS 服务器串的 scheme 前缀。
// public：供 verify 向量测试。
public func parsePureDNSServer(server: String): String {
    if (server == "system") {
        return "system://"
    }
    let ipOpt = netip.ParseAddr(server)
    if (ipOpt.isNone()) {
        if (server.contains("://")) {
            return server
        }
        return "udp://" + server
    }
    if ((ipOpt.getOrThrow()).Is4()) {
        return "udp://" + server
    }
    return "udp://[" + server + "]"
}

// parseNameServerPolicy 解析 DNS 分流策略（保序，失败抛异常）。
// public：供 verify 向量测试。
public func parseNameServerPolicy(nsPolicy: OrderedMap<String, Any>, adapterName: String,
        ruleProviders: HashMap<String, P.RuleProvider>, respectRules: Bool,
        preferH3: Bool): Array<dns.Policy> {
    let policy = ArrayList<dns.Policy>()
    var pairOpt = nsPolicy.Oldest()
    while (pairOpt.isSome()) {
        let pair = pairOpt.getOrThrow()
        let k = pair.Key
        let v = pair.Value
        let (servers, err0) = utils.ToStringSlice(v)
        if (err0.isSome()) {
            throw (err0.getOrThrow())
        }
        let nameservers = parseNameServer(ArrayList<String>(servers), respectRules, preferH3)
        let kLower = utils.ToLower(k)
        if (kLower.contains(",")) {
            if (kLower.startsWith("geosite:")) {
                let subkeys = k.split(":")
                for (subkey in subkeys[1].split(",")) {
                    policy.add(dns.Policy(domain: "geosite:${subkey}", matcher: None,
                        nameServers: nameservers))
                }
            } else if (kLower.startsWith("rule-set:")) {
                let subkeys = k.split(":")
                for (subkey in subkeys[1].split(",")) {
                    policy.add(dns.Policy(domain: "rule-set:${subkey}", matcher: None,
                        nameServers: nameservers))
                }
            } else {
                for (subkey in k.split(",")) {
                    policy.add(dns.Policy(domain: subkey, matcher: None, nameServers: nameservers))
                }
            }
        } else {
            if (kLower.startsWith("geosite:")) {
                policy.add(dns.Policy(domain: "geosite:${k[8..k.size]}", matcher: None,
                    nameServers: nameservers))
            } else if (kLower.startsWith("rule-set:")) {
                policy.add(dns.Policy(domain: "rule-set:${k[9..k.size]}", matcher: None,
                    nameServers: nameservers))
            } else {
                policy.add(dns.Policy(domain: k, matcher: None, nameServers: nameservers))
            }
        }
        pairOpt = pair.Next()
    }

    var idx: Int64 = 0
    for (p in policy) {
        let domain = p.Domain
        let nameservers = p.NameServers
        if (domain.startsWith("rule-set:")) {
            let domainSetName = domain[9..domain.size]
            let matcher = parseDomainRuleSet(domainSetName, adapterName, ruleProviders)
            policy[idx] = dns.Policy(domain: domain, matcher: Some(matcher), nameServers: nameservers)
        } else if (domain.startsWith("geosite:")) {
            let country = domain[8..domain.size]
            let matcher = RC.NewGEOSITE(country, adapterName)
            policy[idx] = dns.Policy(domain: domain, matcher: Some(matcher), nameServers: nameservers)
        } else {
            let (_, err) = trie.ValidAndSplitDomain(domain)
            if (err.isSome()) {
                throw IllegalArgumentException(
                    "${adapterName}[${idx}]: ${(err.getOrThrow()).message}")
            }
        }
        idx += 1
    }
    return policy.toArray()
}

// parseDNS 解析 DNS 配置（失败抛异常）。
// public：供 verify 向量测试。
public func parseDNS(rawCfg: raana_clash.ClashConfigIR, ruleProviders: HashMap<String, P.RuleProvider>): DNS {
    let cfg = rawCfg.DNS
    if (cfg.Enable && cfg.NameServer.size == 0) {
        throw IllegalArgumentException("if DNS configuration is turned on, NameServer cannot be empty")
    }
    if (cfg.RespectRules && cfg.ProxyServerNameserver.size == 0) {
        throw IllegalArgumentException(
            "if “respect-rules” is turned on, “proxy-server-nameserver” cannot be empty")
    }

    let dnsCfg = DNS()
    dnsCfg.Enable = cfg.Enable
    dnsCfg.Listen = cfg.Listen
    dnsCfg.ListenRoutingMark = cfg.ListenRoutingMark
    dnsCfg.PreferH3 = cfg.PreferH3
    dnsCfg.IPv6Timeout = cfg.IPv6Timeout
    dnsCfg.IPv6 = cfg.IPv6
    dnsCfg.UseHosts = cfg.UseHosts
    dnsCfg.UseSystemHosts = cfg.UseSystemHosts
    dnsCfg.EnhancedMode = constant.ParseDNSMode(cfg.EnhancedMode)
    dnsCfg.CacheAlgorithm = cfg.CacheAlgorithm
    dnsCfg.CacheMaxSize = cfg.CacheMaxSize

    dnsCfg.NameServer = parseNameServer(cfg.NameServer, cfg.RespectRules, cfg.PreferH3)
    dnsCfg.Fallback = parseNameServer(cfg.Fallback, cfg.RespectRules, cfg.PreferH3)
    dnsCfg.NameServerPolicy = parseNameServerPolicy(cfg.NameServerPolicy, "dns.nameserver-policy",
        ruleProviders, cfg.RespectRules, cfg.PreferH3)
    dnsCfg.ProxyServerNameserver = parseNameServer(cfg.ProxyServerNameserver, false, cfg.PreferH3)
    dnsCfg.ProxyServerPolicy = parseNameServerPolicy(cfg.ProxyServerNameserverPolicy,
        "dns.proxy-server-nameserver-policy", ruleProviders, false, cfg.PreferH3)
    if (dnsCfg.ProxyServerPolicy.size != 0 && dnsCfg.ProxyServerNameserver.size == 0) {
        throw IllegalArgumentException(
            "disallow empty `proxy-server-nameserver` when `proxy-server-nameserver-policy` is set")
    }
    dnsCfg.DirectNameServer = parseNameServer(cfg.DirectNameServer, false, cfg.PreferH3)
    dnsCfg.DirectFollowPolicy = cfg.DirectNameServerFollowPolicy

    if (cfg.DefaultNameserver.size == 0) {
        throw IllegalArgumentException("default nameserver should have at least one nameserver")
    }
    dnsCfg.DefaultNameserver = parseNameServer(cfg.DefaultNameserver, false, cfg.PreferH3)
    // check default nameserver is pure ip addr
    for (ns in dnsCfg.DefaultNameserver) {
        if (ns.Net == "system") {
            continue
        }
        var isPureIP = false
        try {
            let hp = net.SplitHostPort(ns.Addr)
            if (netip.ParseAddr(hp.Host).isSome()) {
                isPureIP = true
            }
        } catch (e: Exception) {
            isPureIP = false
        }
        if (!isPureIP) {
            // host, _, err := net.SplitHostPort(ns.Addr); err != nil || ParseIP(host) == nil
            // → url.Parse(ns.Addr)；Parse 失败视为通过（对齐上游 err 检查短路）
            var urlParsed = false
            var uHost = ""
            try {
                let u = url.Parse(ns.Addr)
                uHost = u.host
                urlParsed = true
            } catch (e: Exception) {
                urlParsed = false
            }
            if (urlParsed && netip.ParseAddr(uHost).isNone()) {
                var ok2 = false
                try {
                    let hp2 = net.SplitHostPort(uHost)
                    if (netip.ParseAddr(hp2.Host).isSome()) {
                        ok2 = true
                    }
                } catch (e2: Exception) {
                    ok2 = false
                }
                if (!ok2) {
                    throw IllegalArgumentException("default nameserver should be pure IP")
                }
            }
        }
    }

    if (cfg.FakeIPRange != "") {
        let prefixOpt = netip.ParsePrefix(cfg.FakeIPRange)
        if (prefixOpt.isNone()) {
            throw IllegalArgumentException("netip.ParsePrefix(${cfg.FakeIPRange})")
        }
        dnsCfg.FakeIPRange = prefixOpt.getOrThrow()
        if (!dnsCfg.FakeIPRange.addr.Is4()) {
            throw IllegalArgumentException("dns.fake-ip-range must be a IPv4 prefix")
        }
    }

    if (cfg.FakeIPRange6 != "") {
        let prefixOpt = netip.ParsePrefix(cfg.FakeIPRange6)
        if (prefixOpt.isNone()) {
            throw IllegalArgumentException("netip.ParsePrefix(${cfg.FakeIPRange6})")
        }
        dnsCfg.FakeIPRange6 = prefixOpt.getOrThrow()
        if (!dnsCfg.FakeIPRange6.addr.Is6()) {
            throw IllegalArgumentException("dns.fake-ip-range6 must be a IPv6 prefix")
        }
    }

    if (dnsCfg.EnhancedMode == constant.DNSMode.DNSFakeIP) {
        var fakeIPDomainSetBuilder: Option<trie.DomainSetBuilder> = None
        if (cfg.FakeIPFilterMode != "rule" && dnsCfg.Fallback.size != 0) {
            let builder = trie.DomainSetBuilder()
            for (fb in dnsCfg.Fallback) {
                if (netip.ParseAddr(fb.Addr).isSome()) {
                    continue
                }
                match (builder.Insert(fb.Addr)) {
                    case Some(e) =>
                        log.Warnln("skip fallback nameserver in fake-ip filter: ${e.message}")
                    case None =>
                        ()
                }
            }
            fakeIPDomainSetBuilder = Some(builder)
        }

        var skipRules = emptyRules()
        var skipHost = emptyDomainMatchers()
        if (cfg.FakeIPFilterMode == "rule") {
            skipRules = parseFakeIPRules(cfg.FakeIPFilter, ruleProviders)
        } else {
            skipHost = parseDomain(cfg.FakeIPFilter, fakeIPDomainSetBuilder, "dns.fake-ip-filter",
                ruleProviders)
        }
        dnsCfg.FakeIPSkipper = Some(fakeip.Skipper(skipRules, skipHost,
            constant.ParseFilterMode(cfg.FakeIPFilterMode)))
        dnsCfg.FakeIPTTL = cfg.FakeIPTTL
        dnsCfg.FakeIPDisableMapping = cfg.FakeIPDisableMapping

        if (dnsCfg.FakeIPRange.IsValid()) {
            let (pool, errP) = fakeip.NewPool(fakeip.Options(
                dnsCfg.FakeIPRange, 1000, rawCfg.Profile.StoreFakeIP))
            if (errP.isSome()) {
                throw (errP.getOrThrow())
            }
            dnsCfg.FakeIPPool = pool
        }
        if (dnsCfg.FakeIPRange6.IsValid()) {
            let (pool6, errP6) = fakeip.NewPool(fakeip.Options(
                dnsCfg.FakeIPRange6, 1000, rawCfg.Profile.StoreFakeIP))
            if (errP6.isSome()) {
                throw (errP6.getOrThrow())
            }
            dnsCfg.FakeIPPool6 = pool6
        }
        if (dnsCfg.FakeIPPool.isNone() && dnsCfg.FakeIPPool6.isNone()) {
            throw IllegalArgumentException(
                "disallow `fake-ip-range` and `fake-ip-range6` both empty with fake-ip mode")
        }
    }

    if (cfg.Fallback.size != 0) {
        if (cfg.FallbackFilter.GeoIP) {
            let matcher = try {
                RC.NewGEOIP(cfg.FallbackFilter.GeoIPCode, "dns.fallback-filter.geoip", false, true)
            } catch (e: Exception) {
                throw IllegalArgumentException("load GeoIP dns fallback filter error, ${e.message}")
            }
            let ipFilter = ArrayList<constant.IpMatcher>(dnsCfg.FallbackIPFilter)
            ipFilter.add(matcher.DnsFallbackFilter())
            dnsCfg.FallbackIPFilter = ipFilter.toArray()
        }
        if (cfg.FallbackFilter.IPCIDR.size > 0) {
            let cidrSet = cidr.IpCidrSet()
            var idx: Int64 = 0
            for (ipcidrStr in cfg.FallbackFilter.IPCIDR) {
                match (cidrSet.AddIpCidrForString(ipcidrStr)) {
                    case Some(e) =>
                        throw IllegalArgumentException("DNS FallbackIP[${idx}] format error: ${e.message}")
                    case None =>
                        ()
                }
                idx += 1
            }
            match (cidrSet.Merge()) {
                case Some(e) =>
                    throw e
                case None =>
                    ()
            }
            let ipFilter = ArrayList<constant.IpMatcher>(dnsCfg.FallbackIPFilter)
            ipFilter.add(cidrSet) // dns.fallback-filter.ipcidr
            dnsCfg.FallbackIPFilter = ipFilter.toArray()
        }
        if (cfg.FallbackFilter.Domain.size > 0) {
            let domainSetBuilder = trie.DomainSetBuilder()
            var idx: Int64 = 0
            for (domain in cfg.FallbackFilter.Domain) {
                match (domainSetBuilder.Insert(domain)) {
                    case Some(e) =>
                        throw IllegalArgumentException(
                            "DNS FallbackDomain[${idx}] format error: ${e.message}")
                    case None =>
                        ()
                }
                idx += 1
            }
            let matcher = DomainSetMatcher(domainSetBuilder.Build()) // dns.fallback-filter.domain
            let domainFilter = ArrayList<constant.DomainMatcher>(dnsCfg.FallbackDomainFilter)
            domainFilter.add(matcher)
            dnsCfg.FallbackDomainFilter = domainFilter.toArray()
        }
        if (cfg.FallbackFilter.GeoSite.size > 0) {
            log.Warnln("replace fallback-filter.geosite with nameserver-policy, " +
                "it will be removed in the future")
            var idx: Int64 = 0
            for (geoSiteStr in cfg.FallbackFilter.GeoSite) {
                let matcher = RC.NewGEOSITE(geoSiteStr, "dns.fallback-filter.geosite")
                let domainFilter = ArrayList<constant.DomainMatcher>(dnsCfg.FallbackDomainFilter)
                domainFilter.add(matcher)
                dnsCfg.FallbackDomainFilter = domainFilter.toArray()
                idx += 1
            }
        }
        dnsCfg.FallbackLazyQuery = cfg.FallbackLazyQuery
    }
    return dnsCfg
}

func parseFakeIPRules(rawRules: ArrayList<String>,
        ruleProviders: HashMap<String, P.RuleProvider>): Array<constant.Rule> {
    let rules = ArrayList<constant.Rule>()
    var idx: Int64 = 0
    for (line in rawRules) {
        let parsedPayload = RC.ParseRulePayload(line, true)
        let tp = parsedPayload.tp
        let payload = parsedPayload.payload
        var action = parsedPayload.target
        let params = parsedPayload.params

        action = utils.ToLower(action)
        if (action != fakeip.UseFakeIP && action != fakeip.UseRealIP) {
            throw IllegalArgumentException(
                "dns.fake-ip-filter[${idx}] [${line}] error: invalid action '${action}', " +
                "must be 'fake-ip' or 'real-ip'")
        }

        if (tp == "RULE-SET") {
            let rpOpt = ruleProviders.get(payload)
            if (rpOpt.isNone()) {
                throw IllegalArgumentException(
                    "dns.fake-ip-filter[${idx}] [${line}] error: rule-set '${payload}' not found")
            }
            let rp = rpOpt.getOrThrow()
            if (rp.Behavior() == P.RuleBehavior.IPCIDR) {
                throw IllegalArgumentException(
                    "dns.fake-ip-filter[${idx}] [${line}] error: rule-set behavior is " +
                    "${(rp.Behavior()).toString()}, must be domain or classical")
            }
            if (rp.Behavior() == P.RuleBehavior.Classical) {
                log.Warnln("${rp.Name()} provider is ${(rp.Behavior()).toString()}, " +
                    "only matching domain rules in fake-ip-filter")
            }
        }

        let parsed = R.ParseRule(tp, payload, action, params, HashMap<String, Array<constant.Rule>>())
        if (parsed.RuleType() != constant.RuleType.MATCH && !isDomainRule(parsed.RuleType())) {
            throw IllegalArgumentException(
                "dns.fake-ip-filter[${idx}] [${line}] error: rule type '${tp}' not supported, " +
                "only domain-based rules allowed")
        }
        rules.add(parsed)
        idx += 1
    }
    return rules.toArray()
}

func isDomainRule(rt: constant.RuleType): Bool {
    if (rt == constant.RuleType.Domain || rt == constant.RuleType.DomainSuffix ||
        rt == constant.RuleType.DomainKeyword || rt == constant.RuleType.DomainRegex ||
        rt == constant.RuleType.DomainWildcard || rt == constant.RuleType.GEOSITE ||
        rt == constant.RuleType.RuleSet) {
        return true
    }
    return false
}

// public：供 verify 向量测试。
