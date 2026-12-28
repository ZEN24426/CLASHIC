package raana_clash

import std.collection.{ArrayList, HashMap, HashSet}

public class GeneralIR {
    public var port: Int64 = 0
    public var socksPort: Int64 = 0
    public var redirPort: Int64 = 0
    public var tproxyPort: Int64 = 0
    public var mixedPort: Int64 = 0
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

public class ProxyIR {
    public var name: String = ""
    public var proxyType: String = ""
    public var server: String = ""
    public var port: Int64 = 0
    public var network: String = ""
    public var tls: Bool = false
    public var udp: Bool = false
    public var sni: String = ""
    public var skipCertVerify: Bool = false
    public var uuid: String = ""
    public var password: String = ""
    public var cipher: String = ""
    // Minimal per-node extras map for protocol-specific fields consumed by mutsumi_outbound factories.
    public var extras: HashMap<String, Any> = HashMap<String, Any>()

    public init() {}
}

public class ProxyGroupIR {
    public var name: String = ""
    public var groupType: String = ""
    public var proxies: ArrayList<String> = ArrayList<String>()
    public var use: ArrayList<String> = ArrayList<String>()
    public var url: String = ""
    public var interval: Int64 = 0
    public var tolerance: Int64 = 0
    public var lazy: Bool = false
    public var strategy: String = ""
    public var hidden: Bool = false

    public init() {}

    public func toMapping(): HashMap<String, Any> {
        let m = HashMap<String, Any>()
        m.add("name", name)
        m.add("type", groupType)
        if (proxies.size > 0) {
            let pList = ArrayList<Any>()
            for (p in proxies) { pList.add(p) }
            m.add("proxies", pList)
        }
        if (use.size > 0) {
            let uList = ArrayList<Any>()
            for (u in use) { uList.add(u) }
            m.add("use", uList)
        }
        if (url != "") { m.add("url", url) }
        if (interval > 0) { m.add("interval", interval) }
        if (tolerance > 0) { m.add("tolerance", tolerance) }
        if (lazy) { m.add("lazy", lazy) }
        if (strategy != "") { m.add("strategy", strategy) }
        if (hidden) { m.add("hidden", hidden) }
        return m
    }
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
    public var proxies: ArrayList<ProxyIR> = ArrayList<ProxyIR>()
    public var proxyGroups: ArrayList<ProxyGroupIR> = ArrayList<ProxyGroupIR>()
    public var rules: ArrayList<String> = ArrayList<String>()
    public var dns: DnsIR = DnsIR()
    public var tun: TunIR = TunIR()
    public var sniffer: SnifferIR = SnifferIR()
    public var hosts: ArrayList<HostEntryIR> = ArrayList<HostEntryIR>()
    public var warnings: ArrayList<String> = ArrayList<String>()
    public var skippedProxyNames: HashSet<String> = HashSet<String>()
    public var normalizedAliases: ArrayList<String> = ArrayList<String>()
    public var report: TranslationReport = TranslationReport()

    public init() {}
}
