package raana_clash

import std.collection.{ArrayList, HashMap, HashSet}
import mutsumi_contract.{
    ListenerSpec,
    ProxyGroupSpec,
    ProxyProviderSpec,
    ProxySpec,
    RuleProviderSpec,
    ShadowsocksServerSpec
}

public class GeneralIR {
    public var port: Int64 = 0
    public var socksPort: Int64 = 0
    public var redirPort: Int64 = 0
    public var tproxyPort: Int64 = 0
    public var mixedPort: Int64 = 0
    public var shadowSocksConfig: String = ""
    public var vmessConfig: String = ""
    public var allowLan: Bool = false
    public var bindAddress: String = "*"
    public var mode: String = "rule"
    public var logLevel: String = "info"
    public var ipv6: Bool = true
    public var unifiedDelay: Bool = false
    public var tcpConcurrent: Bool = false
    public var findProcessMode: String = ""
    public var externalController: String = ""
    public var externalControllerTls: String = ""
    public var externalControllerUnix: String = ""
    public var secret: String = ""
    public var interfaceName: String = ""
    public var routingMark: Int64 = 0

    public init() {}
}

public class DnsIR {
    public var enable: Bool = false
    public var ipv6: Bool = false
    public var listen: String = ""
    public var enhancedMode: String = ""
    public var fakeIpRange: String = ""
    public var fakeIpRange6: String = ""
    public var respectRules: Bool = false
    public var useHosts: Bool = true
    public var useSystemHosts: Bool = true
    public var ipv6Timeout: Int64 = 100
    public var defaultNameserver: ArrayList<String> = ArrayList<String>()
    public var nameserver: ArrayList<String> = ArrayList<String>()
    public var fallback: ArrayList<String> = ArrayList<String>()
    public var fakeIpFilter: ArrayList<String> = ArrayList<String>()

    public init() {}
}

public class TunIR {
    public var enable: Bool = false
    public var stack: String = "system"
    public var device: String = ""
    public var autoRoute: Bool = false
    public var autoRedirect: Bool = false
    public var autoDetectInterface: Bool = false
    public var mtu: Int64 = 0
    public var strictRoute: Bool = false
    public var dnsHijack: ArrayList<String> = ArrayList<String>()

    public init() {}
}

public class SnifferIR {
    public var enable: Bool = false
    public var forceDnsMapping: Bool = false
    public var parsePureIp: Bool = false
    public var overrideDestination: Bool = false
    public var forceDomain: ArrayList<String> = ArrayList<String>()
    public var skipDomain: ArrayList<String> = ArrayList<String>()

    public init() {}
}

public class HostEntryIR {
    public let domain: String
    public let value: String

    public init(domain: String, value: String) {
        this.domain = domain
        this.value = value
    }
}

public class ClashIR {
    public var general: GeneralIR = GeneralIR()
    public var proxies: ArrayList<ProxySpec> = ArrayList<ProxySpec>()
    public var proxyGroups: ArrayList<ProxyGroupSpec> = ArrayList<ProxyGroupSpec>()
    public var proxyProviders: HashMap<String, ProxyProviderSpec> = HashMap<String, ProxyProviderSpec>()
    public var ruleProviders: HashMap<String, RuleProviderSpec> = HashMap<String, RuleProviderSpec>()
    public var listeners: ArrayList<ListenerSpec> = ArrayList<ListenerSpec>()
    public var shadowSocksSpec: Option<ShadowsocksServerSpec> = None
    public var rules: ArrayList<String> = ArrayList<String>()
    public var dns: DnsIR = DnsIR()
    public var tun: TunIR = TunIR()
    public var sniffer: SnifferIR = SnifferIR()
    public var tls: TlsIR = TlsIR()
    public var hosts: ArrayList<HostEntryIR> = ArrayList<HostEntryIR>()
    public var warnings: ArrayList<String> = ArrayList<String>()
    public var skippedProxyNames: HashSet<String> = HashSet<String>()
    public var normalizedAliases: ArrayList<String> = ArrayList<String>()
    public var report: TranslationReport = TranslationReport()

    public init() {}
}
