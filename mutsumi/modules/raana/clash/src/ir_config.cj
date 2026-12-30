package raana_clash

import std.collection.{ArrayList, HashMap}
import mutsumi_base.common.netip
import mutsumi_base.common.orderedmap.OrderedMap
import mutsumi_contract.{
    ListenerSpec,
    ProxyGroupSpec,
    ProxyProviderSpec,
    ProxySpec,
    RuleProviderSpec,
    ShadowsocksServerSpec
}
import mutsumi_schema.common.structure

public class CorsIR {
    public var AllowOrigins: ArrayList<String> = ArrayList<String>(["*"])
    public var AllowPrivateNetwork: Bool = true
    public init() {}
}

public class FallbackFilterIR {
    public var GeoIP: Bool = true
    public var GeoIPCode: String = "CN"
    public var IPCIDR: ArrayList<String> = ArrayList<String>()
    public var Domain: ArrayList<String> = ArrayList<String>()
    public var GeoSite: ArrayList<String> = ArrayList<String>()
    public init() {}
}

public class DnsConfigIR {
    public var Enable: Bool = false
    public var PreferH3: Bool = false
    public var IPv6: Bool = false
    public var IPv6Timeout: UInt64 = 100
    public var UseHosts: Bool = true
    public var UseSystemHosts: Bool = true
    public var RespectRules: Bool = false
    public var NameServer: ArrayList<String> = ArrayList<String>()
    public var Fallback: ArrayList<String> = ArrayList<String>()
    public var FallbackFilter: FallbackFilterIR = FallbackFilterIR()
    public var FallbackLazyQuery: Bool = false
    public var Listen: String = ""
    public var ListenRoutingMark: Int64 = 0
    public var EnhancedMode: String = "redir-host"
    public var FakeIPRange: String = "198.18.0.1/16"
    public var FakeIPRange6: String = ""
    public var FakeIPFilter: ArrayList<String> = ArrayList<String>([
        "dns.msftncsi.com",
        "www.msftncsi.com",
        "www.msftconnecttest.com",
    ])
    public var FakeIPFilterMode: String = "blacklist"
    public var FakeIPDisableMapping: Bool = false
    public var FakeIPTTL: Int64 = 1
    public var DefaultNameserver: ArrayList<String> = ArrayList<String>([
        "114.114.114.114",
        "223.5.5.5",
        "8.8.8.8",
        "1.0.0.1",
    ])
    public var CacheAlgorithm: String = ""
    public var CacheMaxSize: Int64 = 0
    public var NameServerPolicy: OrderedMap<String, Any> = OrderedMap<String, Any>()
    public var ProxyServerNameserver: ArrayList<String> = ArrayList<String>()
    public var ProxyServerNameserverPolicy: OrderedMap<String, Any> = OrderedMap<String, Any>()
    public var DirectNameServer: ArrayList<String> = ArrayList<String>()
    public var DirectNameServerFollowPolicy: Bool = false
    public init() {}
}

public class NtpIR {
    public var Enable: Bool = false
    public var Server: String = "time.apple.com"
    public var Port: Int64 = 123
    public var Interval: Int64 = 30
    public var DialerProxy: String = ""
    public var WriteToSystem: Bool = false
    public init() {}
}

public class TunConfigIR {
    public var Enable: Bool = false
    public var Device: String = ""
    public var Stack: String = "mips"
    public var DNSMode: String = ""
    public var DNSHijack: ArrayList<String> = ArrayList<String>(["0.0.0.0:53"])
    public var AutoRoute: Bool = true
    public var AutoDetectInterface: Bool = true
    public var MTU: UInt32 = 0
    public var GSO: Bool = false
    public var GSOMaxSize: UInt32 = 0
    public var Inet6Address: ArrayList<netip.Prefix> =
        ArrayList<netip.Prefix>([netip.MustParsePrefix("fdfe:dcba:9876::1/126")])
    public var IPRoute2TableIndex: Int64 = 0
    public var IPRoute2RuleIndex: Int64 = 0
    public var AutoRedirect: Bool = false
    public var AutoRedirectInputMark: UInt32 = 0
    public var AutoRedirectOutputMark: UInt32 = 0
    public var AutoRedirectIPRoute2FallbackRuleIndex: Int64 = 0
    public var LoopbackAddress: ArrayList<netip.Addr> = ArrayList<netip.Addr>()
    public var StrictRoute: Bool = false
    public var RouteAddress: ArrayList<netip.Prefix> = ArrayList<netip.Prefix>()
    public var RouteAddressSet: ArrayList<String> = ArrayList<String>()
    public var RouteExcludeAddress: ArrayList<netip.Prefix> = ArrayList<netip.Prefix>()
    public var RouteExcludeAddressSet: ArrayList<String> = ArrayList<String>()
    public var IncludeInterface: ArrayList<String> = ArrayList<String>()
    public var ExcludeInterface: ArrayList<String> = ArrayList<String>()
    public var IncludeUID: ArrayList<UInt32> = ArrayList<UInt32>()
    public var IncludeUIDRange: ArrayList<String> = ArrayList<String>()
    public var ExcludeUID: ArrayList<UInt32> = ArrayList<UInt32>()
    public var ExcludeUIDRange: ArrayList<String> = ArrayList<String>()
    public var ExcludeSrcPort: ArrayList<UInt16> = ArrayList<UInt16>()
    public var ExcludeSrcPortRange: ArrayList<String> = ArrayList<String>()
    public var ExcludeDstPort: ArrayList<UInt16> = ArrayList<UInt16>()
    public var ExcludeDstPortRange: ArrayList<String> = ArrayList<String>()
    public var IncludeAndroidUser: ArrayList<Int64> = ArrayList<Int64>()
    public var IncludePackage: ArrayList<String> = ArrayList<String>()
    public var ExcludePackage: ArrayList<String> = ArrayList<String>()
    public var IncludeMACAddress: ArrayList<String> = ArrayList<String>()
    public var ExcludeMACAddress: ArrayList<String> = ArrayList<String>()
    public var EndpointIndependentNat: Bool = false
    public var UDPTimeout: Int64 = 0
    public var ICMPTimeout: Int64 = 0
    public var DisableICMPForwarding: Bool = false
    public var CongestionController: String = ""
    public var FileDescriptor: Int64 = 0
    public var Inet4RouteAddress: ArrayList<netip.Prefix> = ArrayList<netip.Prefix>()
    public var Inet6RouteAddress: ArrayList<netip.Prefix> = ArrayList<netip.Prefix>()
    public var Inet4RouteExcludeAddress: ArrayList<netip.Prefix> = ArrayList<netip.Prefix>()
    public var Inet6RouteExcludeAddress: ArrayList<netip.Prefix> = ArrayList<netip.Prefix>()
    public var RecvMsgX: Bool = true
    public var SendMsgX: Bool = false
    public var ProcessorsPerChannel: Int64 = 1
    public init() {}
}

public class TuicServerIR {
    public var Enable: Bool = false
    public var Listen: String = ""
    public var Token: ArrayList<String> = ArrayList<String>()
    public var Users: HashMap<String, String> = HashMap<String, String>()
    public var Certificate: String = ""
    public var PrivateKey: String = ""
    public var CongestionController: String = ""
    public var MaxIdleTime: Int64 = 15000
    public var AuthenticationTimeout: Int64 = 1000
    public var ALPN: ArrayList<String> = ArrayList<String>(["h3"])
    public var MaxUdpRelayPacketSize: Int64 = 1500
    public var CWND: Int64 = 0
    public init() {}
}

public class IpTablesIR {
    public var Enable: Bool = false
    public var InboundInterface: String = "lo"
    public var Bypass: ArrayList<String> = ArrayList<String>()
    public var DnsRedirect: Bool = true
    public init() {}
}

public class ExperimentalIR {
    public var Fingerprints: ArrayList<String> = ArrayList<String>()
    public var QUICGoDisableGSO: Bool = false
    public var QUICGoDisableECN: Bool = true
    public var IP4PEnable: Bool = false
    public init() {}
}

public class ProfileIR {
    public var StoreSelected: Bool = true
    public var StoreFakeIP: Bool = false
    public init() {}
}

public class GeoXUrlIR {
    public var GeoIp: String = "https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geoip.dat"
    public var Mmdb: String = "https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geoip.metadb"
    public var ASN: String = "https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/GeoLite2-ASN.mmdb"
    public var GeoSite: String = "https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geosite.dat"
    public init() {}
}

public class SniffingConfigIR {
    public var Ports: ArrayList<String> = ArrayList<String>()
    public var OverrideDest: structure.OptVal<Bool> = structure.OptVal<Bool>()
    public init() {}
}

public class SnifferConfigIR {
    public var Enable: Bool = false
    public var OverrideDest: Bool = true
    public var Sniffing: ArrayList<String> = ArrayList<String>()
    public var ForceDomain: ArrayList<String> = ArrayList<String>()
    public var SkipSrcAddress: ArrayList<String> = ArrayList<String>()
    public var SkipDstAddress: ArrayList<String> = ArrayList<String>()
    public var SkipDomain: ArrayList<String> = ArrayList<String>()
    public var Ports: ArrayList<String> = ArrayList<String>()
    public var ForceDnsMapping: Bool = true
    public var ParsePureIp: Bool = true
    public var Sniff: HashMap<String, SniffingConfigIR> = HashMap<String, SniffingConfigIR>()
    public init() {}
}

public class TlsIR {
    public var Certificate: String = ""
    public var PrivateKey: String = ""
    public var ClientAuthType: String = ""
    public var ClientAuthCert: String = ""
    public var EchKey: String = ""
    public var CustomTrustCert: ArrayList<String> = ArrayList<String>()
    public init() {}
}

public class TunnelIR {
    public var Network: ArrayList<String> = ArrayList<String>()
    public var Address: String = ""
    public var Target: String = ""
    public var Proxy: String = ""
    public init() {}
}

// Pure-primitive normalized Clash configuration IR (zero runtime core/inbound/outbound deps, zero @Tag).
public class ClashConfigIR {
    public var Port: Int64 = 0
    public var SocksPort: Int64 = 0
    public var RedirPort: Int64 = 0
    public var TProxyPort: Int64 = 0
    public var MixedPort: Int64 = 0
    public var ShadowSocksConfig: String = ""
    public var VmessConfig: String = ""
    public var InboundTfo: Bool = false
    public var InboundMPTCP: Bool = false
    public var Authentication: ArrayList<String> = ArrayList<String>()
    public var SkipAuthPrefixes: ArrayList<netip.Prefix> = ArrayList<netip.Prefix>()
    public var LanAllowedIPs: ArrayList<netip.Prefix> = ArrayList<netip.Prefix>([
        netip.MustParsePrefix("0.0.0.0/0"),
        netip.MustParsePrefix("::/0"),
    ])
    public var LanDisAllowedIPs: ArrayList<netip.Prefix> = ArrayList<netip.Prefix>()
    public var AllowLan: Bool = false
    public var BindAddress: String = "*"
    public var Mode: String = "rule"
    public var UnifiedDelay: Bool = false
    public var LogLevel: String = "info"
    public var IPv6: Bool = true
    public var ExternalController: String = ""
    public var ExternalControllerRoutingMark: Int64 = 0
    public var ExternalControllerPipe: String = ""
    public var ExternalControllerUnix: String = ""
    public var ExternalControllerTLS: String = ""
    public var ExternalControllerCors: CorsIR = CorsIR()
    public var ExternalUI: String = ""
    public var ExternalUIURL: String = "https://github.com/MetaCubeX/metacubexd/archive/refs/heads/gh-pages.zip"
    public var ExternalUIName: String = ""
    public var ExternalDohServer: String = ""
    public var Secret: String = ""
    public var Interface: String = ""
    public var RoutingMark: Int64 = 0
    public var Tunnels: ArrayList<TunnelIR> = ArrayList<TunnelIR>()
    public var GeoAutoUpdate: Bool = false
    public var GeoUpdateInterval: Int64 = 24
    public var GeodataMode: Bool = false
    public var GeodataLoader: String = "memconservative"
    public var GeositeMatcher: String = ""
    public var TCPConcurrent: Bool = false
    public var FindProcessMode: String = "strict"
    public var GlobalClientFingerprint: String = ""
    public var GlobalUA: String = "clash.meta/1.0"
    public var ETagSupport: Bool = true
    public var KeepAliveIdle: Int64 = 0
    public var KeepAliveInterval: Int64 = 0
    public var DisableKeepAlive: Bool = false
    public var ProxyProvider: HashMap<String, ProxyProviderSpec> = HashMap<String, ProxyProviderSpec>()
    public var RuleProvider: HashMap<String, RuleProviderSpec> = HashMap<String, RuleProviderSpec>()
    public var Proxy: ArrayList<ProxySpec> = ArrayList<ProxySpec>()
    public var ProxyGroup: ArrayList<ProxyGroupSpec> = ArrayList<ProxyGroupSpec>()
    public var Rule: ArrayList<String> = ArrayList<String>()
    public var SubRules: HashMap<String, ArrayList<String>> = HashMap<String, ArrayList<String>>()
    public var Listeners: ArrayList<ListenerSpec> = ArrayList<ListenerSpec>()
    public var ShadowSocksSpec: Option<ShadowsocksServerSpec> = None
    public var Hosts: HashMap<String, Any> = HashMap<String, Any>()
    public var DNS: DnsConfigIR = DnsConfigIR()
    public var NTP: NtpIR = NtpIR()
    public var Tun: TunConfigIR = TunConfigIR()
    public var TuicServer: TuicServerIR = TuicServerIR()
    public var IPTables: IpTablesIR = IpTablesIR()
    public var Experimental: ExperimentalIR = ExperimentalIR()
    public var Profile: ProfileIR = ProfileIR()
    public var GeoXUrl: GeoXUrlIR = GeoXUrlIR()
    public var Sniffer: SnifferConfigIR = SnifferConfigIR()
    public var TLS: TlsIR = TlsIR()

    public init() {}
}

public func UnmarshalClashConfig(buf: Array<Byte>, defaultGeodataMode!: Bool = false, defaultUA!: String = "clash.meta/1.0"): (ClashConfigIR, Option<Exception>) {
    let cfg = ClashConfigIR()
    cfg.GeodataMode = defaultGeodataMode
    cfg.GlobalUA = defaultUA
    let (irOpt, irErr) = parseClashIR(buf)
    if (let Some(e) <- irErr) {
        return (cfg, Some(e))
    }
    let ir = irOpt.getOrThrow()
    SetLatestReport(ir.report)

    let g = ir.general
    cfg.Port = g.port
    cfg.SocksPort = g.socksPort
    cfg.RedirPort = g.redirPort
    cfg.TProxyPort = g.tproxyPort
    cfg.MixedPort = g.mixedPort
    cfg.ShadowSocksConfig = g.shadowSocksConfig
    cfg.VmessConfig = g.vmessConfig
    cfg.AllowLan = g.allowLan
    cfg.BindAddress = g.bindAddress
    cfg.Mode = g.mode
    cfg.LogLevel = g.logLevel
    cfg.IPv6 = g.ipv6
    cfg.UnifiedDelay = g.unifiedDelay
    cfg.TCPConcurrent = g.tcpConcurrent
    if (g.findProcessMode != "") { cfg.FindProcessMode = g.findProcessMode }
    cfg.ExternalController = g.externalController
    cfg.ExternalControllerTLS = g.externalControllerTls
    cfg.ExternalControllerUnix = g.externalControllerUnix
    cfg.Secret = g.secret
    cfg.Interface = g.interfaceName
    cfg.RoutingMark = g.routingMark

    cfg.Rule = ir.rules
    cfg.ProxyGroup = ir.proxyGroups
    cfg.Proxy = ir.proxies
    cfg.ProxyProvider = ir.proxyProviders
    cfg.RuleProvider = ir.ruleProviders
    cfg.Listeners = ir.listeners
    cfg.ShadowSocksSpec = ir.shadowSocksSpec

    let d = ir.dns
    cfg.DNS.Enable = d.enable
    cfg.DNS.IPv6 = d.ipv6
    cfg.DNS.Listen = d.listen
    if (d.enhancedMode != "") { cfg.DNS.EnhancedMode = d.enhancedMode }
    if (d.fakeIpRange != "") { cfg.DNS.FakeIPRange = d.fakeIpRange }
    if (d.fakeIpRange6 != "") { cfg.DNS.FakeIPRange6 = d.fakeIpRange6 }
    cfg.DNS.RespectRules = d.respectRules
    cfg.DNS.UseHosts = d.useHosts
    cfg.DNS.UseSystemHosts = d.useSystemHosts
    cfg.DNS.IPv6Timeout = UInt64(if (d.ipv6Timeout > 0) { d.ipv6Timeout } else { 100 })
    if (d.defaultNameserver.size > 0) { cfg.DNS.DefaultNameserver = d.defaultNameserver }
    if (d.nameserver.size > 0) { cfg.DNS.NameServer = d.nameserver }
    if (d.fallback.size > 0) { cfg.DNS.Fallback = d.fallback }
    if (d.fakeIpFilter.size > 0) { cfg.DNS.FakeIPFilter = d.fakeIpFilter }

    let t = ir.tun
    cfg.Tun.Enable = t.enable
    if (t.stack != "") { cfg.Tun.Stack = t.stack }
    cfg.Tun.Device = t.device
    cfg.Tun.AutoRoute = t.autoRoute
    cfg.Tun.AutoRedirect = t.autoRedirect
    cfg.Tun.AutoDetectInterface = t.autoDetectInterface
    if (t.mtu > 0) { cfg.Tun.MTU = UInt32(t.mtu) }
    cfg.Tun.StrictRoute = t.strictRoute
    if (t.dnsHijack.size > 0) { cfg.Tun.DNSHijack = t.dnsHijack }

    let s = ir.sniffer
    cfg.Sniffer.Enable = s.enable
    cfg.Sniffer.ForceDnsMapping = s.forceDnsMapping
    cfg.Sniffer.ParsePureIp = s.parsePureIp
    cfg.Sniffer.OverrideDest = s.overrideDestination
    if (s.forceDomain.size > 0) { cfg.Sniffer.ForceDomain = s.forceDomain }
    if (s.skipDomain.size > 0) { cfg.Sniffer.SkipDomain = s.skipDomain }

    if (ir.tls.CustomTrustCert.size > 0) {
        cfg.TLS.CustomTrustCert = ir.tls.CustomTrustCert
    }

    for (h in ir.hosts) {
        cfg.Hosts.add(h.domain, h.value)
    }

    return (cfg, None)
}
