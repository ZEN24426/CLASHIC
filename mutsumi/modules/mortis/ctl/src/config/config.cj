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

import mutsumi_outbound.adapter.{NewProxy, ProxyOption}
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
public struct AuthUser {
    public let User: String
    public let Pass: String

    public init(user!: String, pass!: String) {
        User = user
        Pass = pass
    }
}

// === 结果结构 ===

// Inbound config（上游内嵌于 General，此处为独立结构）
public class Inbound {
    public var Port: Int64 = 0
    public var SocksPort: Int64 = 0
    public var RedirPort: Int64 = 0
    public var TProxyPort: Int64 = 0
    public var MixedPort: Int64 = 0
    public var Tun: LC.Tun = LC.Tun()
    public var TuicServer: LC.TuicServer = LC.TuicServer()
    public var ShadowSocksConfig: String = ""
    public var VmessConfig: String = ""
    public var Authentication: ArrayList<String> = ArrayList<String>()
    public var SkipAuthPrefixes: ArrayList<netip.Prefix> = ArrayList<netip.Prefix>()
    public var LanAllowedIPs: ArrayList<netip.Prefix> = ArrayList<netip.Prefix>()
    public var LanDisAllowedIPs: ArrayList<netip.Prefix> = ArrayList<netip.Prefix>()
    public var AllowLan: Bool = false
    public var BindAddress: String = ""
    public var InboundTfo: Bool = false
    public var InboundMPTCP: Bool = false

    public init() {
    }
}

// General config
public class General {
    // 上游内嵌 Inbound；Cangjie 显式字段承载
    public var Inbound: Inbound = Inbound()
    public var Mode: constant.TunnelMode = constant.TunnelMode.Rule
    public var UnifiedDelay: Bool = false
    public var LogLevel: log.LogLevel = log.LogLevel.INFO
    public var IPv6: Bool = false
    public var Interface: String = ""
    public var RoutingMark: Int64 = 0
    public var GeoXUrl: GeoXUrl = GeoXUrl()
    public var GeoAutoUpdate: Bool = false
    public var GeoUpdateInterval: Int64 = 0
    public var GeodataMode: Bool = false
    public var GeodataLoader: String = ""
    public var GeositeMatcher: String = ""
    public var TCPConcurrent: Bool = false
    public var FindProcessMode: process.FindProcessMode = process.FindProcessMode.FindProcessStrict
    public var Sniffing: Bool = false
    public var GlobalUA: String = ""
    public var ETagSupport: Bool = false
    public var KeepAliveIdle: Int64 = 0
    public var KeepAliveInterval: Int64 = 0
    public var DisableKeepAlive: Bool = false

    public init() {
    }
}

// GeoXUrl config
public class GeoXUrl {
    public var GeoIp: String = ""
    public var Mmdb: String = ""
    public var ASN: String = ""
    public var GeoSite: String = ""

    public init() {
    }
}

// Controller config
public class Controller {
    public var ExternalController: String = ""
    public var ExternalControllerTLS: String = ""
    public var ExternalControllerUnix: String = ""
    public var ExternalControllerPipe: String = ""
    public var ExternalControllerRoutingMark: Int64 = 0
    public var ExternalUI: String = ""
    public var ExternalUIURL: String = ""
    public var ExternalUIName: String = ""
    public var ExternalDohServer: String = ""
    public var Secret: String = ""
    public var Cors: Cors = Cors()

    public init() {
    }
}

public class Cors {
    public var AllowOrigins: Array<String> = Array<String>(0, repeat: "")
    public var AllowPrivateNetwork: Bool = false

    public init() {
    }
}

// Experimental config
public class Experimental {
    public var QUICGoDisableGSO: Bool = false
    public var QUICGoDisableECN: Bool = false
    public var IP4PEnable: Bool = false

    public init() {
    }
}

// IPTables config
public class IPTables {
    public var Enable: Bool = false
    public var InboundInterface: String = ""
    public var Bypass: Array<String> = Array<String>(0, repeat: "")
    public var DnsRedirect: Bool = false

    public init() {
    }
}

// NTP config
public class NTP {
    public var Enable: Bool = false
    public var Server: String = ""
    public var Port: Int64 = 0
    public var Interval: Int64 = 0
    public var DialerProxy: String = ""
    public var WriteToSystem: Bool = false

    public init() {
    }
}

// DNS config
public class DNS {
    public var Enable: Bool = false
    public var PreferH3: Bool = false
    public var IPv6: Bool = false
    public var IPv6Timeout: UInt64 = 0
    public var UseHosts: Bool = false
    public var UseSystemHosts: Bool = false
    public var NameServer: Array<dns.NameServer> = emptyNameServers()
    public var Fallback: Array<dns.NameServer> = emptyNameServers()
    public var FallbackIPFilter: Array<constant.IpMatcher> = emptyIpMatchers()
    public var FallbackDomainFilter: Array<constant.DomainMatcher> = emptyDomainMatchers()
    public var FallbackLazyQuery: Bool = false
    public var Listen: String = ""
    public var ListenRoutingMark: Int64 = 0
    public var EnhancedMode: constant.DNSMode = constant.DNSMode.DNSNormal
    public var DefaultNameserver: Array<dns.NameServer> = emptyNameServers()
    public var CacheAlgorithm: String = ""
    public var CacheMaxSize: Int64 = 0
    public var FakeIPRange: netip.Prefix = netip.PrefixFrom(netip.Addr(), -1)
    public var FakeIPPool: Option<fakeip.Pool> = None
    public var FakeIPRange6: netip.Prefix = netip.PrefixFrom(netip.Addr(), -1)
    public var FakeIPPool6: Option<fakeip.Pool> = None
    public var FakeIPSkipper: Option<fakeip.Skipper> = None
    public var FakeIPTTL: Int64 = 0
    public var FakeIPDisableMapping: Bool = false
    public var NameServerPolicy: Array<dns.Policy> = emptyPolicies()
    public var ProxyServerNameserver: Array<dns.NameServer> = emptyNameServers()
    public var ProxyServerPolicy: Array<dns.Policy> = emptyPolicies()
    public var DirectNameServer: Array<dns.NameServer> = emptyNameServers()
    public var DirectFollowPolicy: Bool = false

    public init() {
    }
}

// Profile config
public class Profile {
    public var StoreSelected: Bool = false
    public var StoreFakeIP: Bool = false

    public init() {
    }
}

// TLS config
public class TLS {
    public var Certificate: String = ""
    public var PrivateKey: String = ""
    public var ClientAuthType: String = ""
    public var ClientAuthCert: String = ""
    public var EchKey: String = ""
    public var CustomTrustCert: Array<String> = Array<String>(0, repeat: "")

    public init() {
    }
}

// Config is mihomo config manager
public class Config {
    public var General: General = General()
    public var Controller: Controller = Controller()
    public var Experimental: Experimental = Experimental()
    public var IPTables: IPTables = IPTables()
    public var NTP: NTP = NTP()
    public var DNS: DNS = DNS()
    public var Hosts: trie.DomainTrie<resolver.HostValue> = trie.DomainTrie<resolver.HostValue>()
    public var Profile: Profile = Profile()
    public var Rules: Array<constant.Rule> = emptyRules()
    public var SubRules: HashMap<String, Array<constant.Rule>> = HashMap<String, Array<constant.Rule>>()
    public var Users: Array<AuthUser> = Array<AuthUser>(0, repeat: AuthUser(user: "", pass: ""))
    public var Proxies: HashMap<String, constant.Proxy> = HashMap<String, constant.Proxy>()
    public var Listeners: HashMap<String, constant.InboundListener> =
        HashMap<String, constant.InboundListener>()
    public var Providers: HashMap<String, P.ProxyProvider> = HashMap<String, P.ProxyProvider>()
    public var RuleProviders: HashMap<String, P.RuleProvider> = HashMap<String, P.RuleProvider>()
    public var Tunnels: Array<LC.Tunnel> = Array<LC.Tunnel>(0, repeat: LC.Tunnel())
    public var Sniffer: sniffer.Config = sniffer.Config()
    public var TLS: TLS = TLS()

    public init() {
    }
}

func emptyNameServers(): Array<dns.NameServer> {
    return ArrayList<dns.NameServer>().toArray()
}

func emptyPolicies(): Array<dns.Policy> {
    return ArrayList<dns.Policy>().toArray()
}

func emptyIpMatchers(): Array<constant.IpMatcher> {
    return ArrayList<constant.IpMatcher>().toArray()
}

func emptyDomainMatchers(): Array<constant.DomainMatcher> {
    return ArrayList<constant.DomainMatcher>().toArray()
}

func emptyRules(): Array<constant.Rule> {
    return ArrayList<constant.Rule>().toArray()
}

// === LatestReport delegations (single source in raana_clash) ===

public func SetLatestReport(rep: raana_clash.TranslationReport): Unit {
    raana_clash.SetLatestReport(rep)
}

public func GetLatestReport(): raana_clash.TranslationReport {
    return raana_clash.GetLatestReport()
}

public func GetLatestReportJson(): String {
    return raana_clash.GetLatestReportJson()
}

// === Parse / ParseIR ===

// Parse config directly from raana_clash ClashConfigIR (zero RawConfig intermediate layer).
public func Parse(buf: Array<Byte>): (Option<Config>, Option<Exception>) {
    raana_clash.registerProviderCodecs()
    let (irCfg, err) = raana_clash.UnmarshalClashConfig(
        buf,
        defaultGeodataMode: geodata.GeodataMode(),
        defaultUA: "clash.meta/${constant.Version}"
    )
    if (err.isSome()) {
        return (None, err)
    }
    return ParseIR(irCfg)
}

// ParseWithCache skips YAML AST parsing when the offline IR snapshot matches
// schema_version and raw content SHA-256; falls back cleanly on miss/mismatch/corruption.
// Returns (config, error, cacheHit).
public func ParseWithCache(buf: Array<Byte>, cachePath: String): (Option<Config>, Option<Exception>, Bool) {
    raana_clash.registerProviderCodecs()
    let (irCfg, err, hit) = raana_clash.UnmarshalClashConfigWithCache(
        buf,
        cachePath,
        defaultGeodataMode: geodata.GeodataMode(),
        defaultUA: "clash.meta/${constant.Version}"
    )
    if (err.isSome()) {
        return (None, err, false)
    }
    let (cfgOpt, buildErr) = ParseIR(irCfg)
    return (cfgOpt, buildErr, hit)
}

func parseConfigFromIRInternal(rawCfg: raana_clash.ClashConfigIR): Config {
    let config = Config()
    log.Infoln("Start initial configuration in progress") // Segment finished in xxm
    let startTime = DateTime.now()

    let general = parseGeneral(rawCfg)
    config.General = general

    // 上游 temporaryUpdateGeneral 的 geodata 面（config.go:637-642，go:linkname hack）：
    // 解析期 parseRules/parseRuleProviders 对 geodata 的加载/下载依赖这些值；
    // 缺了这段时 InitGeoIP 拿到空 url 直接失败（geo 缺失 + 无网络 = 订阅整体不可用）。
    // 解析结束回滚，正式生效仍由 executor.updateGeneral 负责。
    let oldGeodataMode = geodata.GeodataMode()
    let oldLoader = geodata.LoaderName()
    let oldMatcher = geodata.SiteMatcherName()
    let oldGeoIpUrl = geodata.GeoIpUrl()
    let oldGeoSiteUrl = geodata.GeoSiteUrl()
    let oldMmdbUrl = geodata.MmdbUrl()
    let oldAsnUrl = geodata.ASNUrl()
    geodata.SetGeodataMode(general.GeodataMode)
    geodata.SetLoader(general.GeodataLoader)
    geodata.SetSiteMatcher(general.GeositeMatcher)
    geodata.SetGeoIpUrl(general.GeoXUrl.GeoIp)
    geodata.SetGeoSiteUrl(general.GeoXUrl.GeoSite)
    geodata.SetMmdbUrl(general.GeoXUrl.Mmdb)
    geodata.SetASNUrl(general.GeoXUrl.ASN)
    try {
        config.Controller = parseController(rawCfg)
        config.Experimental = parseExperimental(rawCfg)
        config.IPTables = parseIPTables(rawCfg)
        config.NTP = parseNTP(rawCfg)
        config.Profile = parseProfile(rawCfg)
        config.TLS = parseTLS(rawCfg)

        let (proxies, providers) = parseProxies(rawCfg)
        config.Proxies = proxies
        config.Providers = providers

        config.Listeners = parseListeners(rawCfg)

        config.RuleProviders = parseRuleProviders(rawCfg)

        config.SubRules = parseSubRules(rawCfg, proxies, config.RuleProviders)
        config.Rules = parseRules(rawCfg.Rule, proxies, config.RuleProviders, config.SubRules, "rules")

        config.Hosts = parseHosts(rawCfg)

        parseIPV6(rawCfg) // must before DNS and Tun

        let dnsCfg = parseDNS(rawCfg, config.RuleProviders)
        config.DNS = dnsCfg

        parseTun(rawCfg.Tun, dnsCfg, config.General)
        parseTuicServer(rawCfg.TuicServer, config.General)

        config.Users = parseAuthentication(rawCfg.Authentication)

        let tunnelList = ArrayList<LC.Tunnel>()
        for (ti in rawCfg.Tunnels) {
            let t = LC.Tunnel()
            t.Network = ti.Network
            t.Address = ti.Address
            t.Target = ti.Target
            t.Proxy = ti.Proxy
            tunnelList.add(t)
        }
        config.Tunnels = tunnelList.toArray()
        // verify tunnels
        for (t in config.Tunnels) {
            if (t.Proxy.size > 0) {
                if (!config.Proxies.contains(t.Proxy)) {
                    throw IllegalArgumentException("tunnel proxy ${t.Proxy} not found")
                }
            }
        }

        config.Sniffer = parseSniffer(rawCfg.Sniffer, config.RuleProviders)

        // 仅当本配置确实声明了 GEOIP/GEOSITE 规则（InitGeo* 已置位）时打印加载器信息，空载不刷。
        if (geodata.GeoIpEnable() || geodata.GeoSiteEnable()) {
            log.Infoln("Geodata Loader mode: ${geodata.LoaderName()}")
            log.Infoln("Geosite Matcher implementation: ${geodata.SiteMatcherName()}")
        }
    } finally {
        geodata.SetGeodataMode(oldGeodataMode)
        geodata.SetLoader(oldLoader)
        geodata.SetSiteMatcher(oldMatcher)
        geodata.SetGeoIpUrl(oldGeoIpUrl)
        geodata.SetGeoSiteUrl(oldGeoSiteUrl)
        geodata.SetMmdbUrl(oldMmdbUrl)
        geodata.SetASNUrl(oldAsnUrl)
    }

    let elapsedMs = (DateTime.now() - startTime).toMilliseconds()
    log.Infoln("Initial configuration complete, total time: ${elapsedMs}ms") // Segment finished in xxm

    return config
}

public func ParseIR(irCfg: raana_clash.ClashConfigIR): (Option<Config>, Option<Exception>) {
    try {
        return (Some(parseConfigFromIRInternal(irCfg)), None)
    } catch (e: Exception) {
        return (None, Some(e))
    }
}

// === 子解析器 ===

