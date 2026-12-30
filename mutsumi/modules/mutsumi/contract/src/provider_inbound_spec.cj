package mutsumi_contract

import std.collection.{ArrayList, HashMap}

// Pure-primitive strongly-typed specifications for ProxyProvider, RuleProvider,
// Inbound Listeners (all 15 types), and legacy ShadowsocksServer.
// Zero reflection, zero HashMap<String, Any>, zero upward dependencies.

// === ProxyProvider ===

public class OverrideProxyNameSpec {
    public var pattern: String = ""
    public var target: String = ""

    public init() {}
    public init(pattern: String, target: String) {
        this.pattern = pattern
        this.target = target
    }
}

public class OverrideSpec {
    public var tfo: Option<Bool> = None
    public var mptcp: Option<Bool> = None
    public var udp: Option<Bool> = None
    public var udpOverTcp: Option<Bool> = None
    public var up: Option<String> = None
    public var down: Option<String> = None
    public var dialerProxy: Option<String> = None
    public var skipCertVerify: Option<Bool> = None
    public var nameCertVerify: Option<String> = None
    public var interfaceName: Option<String> = None
    public var routingMark: Option<Int64> = None
    public var ipVersion: Option<String> = None

    public var additionalPrefix: Option<String> = None
    public var additionalSuffix: Option<String> = None
    public var proxyName: ArrayList<OverrideProxyNameSpec> = ArrayList<OverrideProxyNameSpec>()

    public init() {}
}

public class HealthCheckSpec {
    public var enable: Bool = false
    public var url: String = ""
    public var interval: Int64 = 0
    public var timeout: Int64 = 0
    public var lazy: Bool = true
    public var expectedStatus: String = ""

    public init() {}
}

public class ProxyProviderSpec {
    public var name: String = ""
    public var providerType: String = ""
    public var path: String = ""
    public var url: String = ""
    public var proxy: String = ""
    public var interval: Int64 = 0
    public var filter: String = ""
    public var excludeFilter: String = ""
    public var excludeType: String = ""
    public var dialerProxy: String = ""
    public var sizeLimit: Int64 = 0
    public var payload: ArrayList<ProxySpec> = ArrayList<ProxySpec>()
    public var ageSecretKey: String = ""
    public var healthCheck: HealthCheckSpec = HealthCheckSpec()
    public var overrideSpec: OverrideSpec = OverrideSpec()
    public var header: HashMap<String, ArrayList<String>> = HashMap<String, ArrayList<String>>()
    public var hasOverrideExpr: Bool = false

    public init() {}
}

// === RuleProvider ===

public class RuleProviderSpec {
    public var name: String = ""
    public var providerType: String = ""
    public var behavior: String = ""
    public var path: String = ""
    public var url: String = ""
    public var proxy: String = ""
    public var format: String = ""
    public var interval: Int64 = 0
    public var sizeLimit: Int64 = 0
    public var payload: ArrayList<String> = ArrayList<String>()
    public var header: HashMap<String, ArrayList<String>> = HashMap<String, ArrayList<String>>()

    public init() {}
}

// === Inbound Listener & ShadowsocksServer ===

public class AuthUserSpec {
    public var username: String = ""
    public var password: String = ""

    public init() {}
    public init(username: String, password: String) {
        this.username = username
        this.password = password
    }
}

public class RealityLimitFallbackSpec {
    public var afterBytes: Int64 = 0
    public var bytesPerSec: Int64 = 0
    public var burstBytesPerSec: Int64 = 0

    public init() {}
}

public class RealityConfigSpec {
    public var dest: String = ""
    public var privateKey: String = ""
    public var shortId: ArrayList<String> = ArrayList<String>()
    public var serverNames: ArrayList<String> = ArrayList<String>()
    public var maxTimeDifference: Int64 = 0
    public var proxy: String = ""
    public var limitFallbackUpload: RealityLimitFallbackSpec = RealityLimitFallbackSpec()
    public var limitFallbackDownload: RealityLimitFallbackSpec = RealityLimitFallbackSpec()

    public init() {}
}

public class ShadowTLSUserSpec {
    public var name: String = ""
    public var password: String = ""

    public init() {}
    public init(name: String, password: String) {
        this.name = name
        this.password = password
    }
}

public class ShadowTLSHandshakeSpec {
    public var dest: String = ""
    public var proxy: String = ""

    public init() {}
    public init(dest: String, proxy: String) {
        this.dest = dest
        this.proxy = proxy
    }
}

public class ShadowTLSSpec {
    public var enable: Bool = false
    public var version: Int64 = 0
    public var password: String = ""
    public var users: ArrayList<ShadowTLSUserSpec> = ArrayList<ShadowTLSUserSpec>()
    public var handshake: ShadowTLSHandshakeSpec = ShadowTLSHandshakeSpec()
    public var handshakeForServerName: HashMap<String, ShadowTLSHandshakeSpec> = HashMap<String, ShadowTLSHandshakeSpec>()
    public var strictMode: Bool = false
    public var wildcardSni: String = ""

    public init() {}
}

public class ShadowsocksSimpleObfsSpec {
    public var enable: Bool = false
    public var mode: String = ""

    public init() {}
}

public class ShadowsocksServerSpec {
    public var enable: Bool = false
    public var listen: String = ""
    public var password: String = ""
    public var users: HashMap<String, String> = HashMap<String, String>()
    public var cipher: String = ""
    public var udp: Bool = false
    public var simpleObfs: ShadowsocksSimpleObfsSpec = ShadowsocksSimpleObfsSpec()
    public var shadowTls: ShadowTLSSpec = ShadowTLSSpec()

    public init() {}
}

public class ListenerUserSpec {
    public var username: String = ""
    public var password: String = ""
    public var uuid: String = ""
    public var flow: String = ""
    public var alterId: Int64 = 0

    public init() {}
}

public class TrojanSSSpec {
    public var enabled: Bool = false
    public var method: String = ""
    public var password: String = ""

    public init() {}
}

public class ListenerSpec {
    // Base fields (shared across all 15 listener types)
    public var listenerType: String = ""
    public var name: String = ""
    public var listen: String = ""
    public var port: String = ""
    public var rule: String = ""
    public var proxy: String = ""
    public var routingMark: Int64 = 0

    // Common flags & users
    public var udp: Bool = false
    public var hasUdp: Bool = false
    public var authUsers: ArrayList<AuthUserSpec> = ArrayList<AuthUserSpec>()
    public var typedUsers: ArrayList<ListenerUserSpec> = ArrayList<ListenerUserSpec>()
    public var userMap: HashMap<String, String> = HashMap<String, String>()

    // TLS / auth / Reality / ShadowTLS
    public var certificate: String = ""
    public var privateKey: String = ""
    public var allowInsecure: Bool = false
    public var clientAuthType: String = ""
    public var clientAuthCert: String = ""
    public var alpn: ArrayList<String> = ArrayList<String>()
    public var realityConfig: RealityConfigSpec = RealityConfigSpec()
    public var shadowTls: ShadowTLSSpec = ShadowTLSSpec()

    // Transport / path fields (trojan/vless/vmess/tunnel)
    public var wsPath: String = ""
    public var grpcServiceName: String = ""
    public var network: ArrayList<String> = ArrayList<String>()
    public var target: String = ""

    // Trojan SS fallback
    public var ssOption: TrojanSSSpec = TrojanSSSpec()

    // Shadowsocks
    public var password: String = ""
    public var cipher: String = ""
    public var simpleObfs: ShadowsocksSimpleObfsSpec = ShadowsocksSimpleObfsSpec()

    // AnyTLS
    public var paddingScheme: String = ""

    // Snell
    public var psk: String = ""
    public var version: Int64 = 0
    public var mode: String = ""
    public var obfs: SnellObfsSpec = SnellObfsSpec()

    // Hysteria2 / TUIC
    public var token: ArrayList<String> = ArrayList<String>()
    public var congestionController: String = ""
    public var maxIdleTime: Int64 = 0
    public var authenticationTimeout: Int64 = 0
    public var maxUdpRelayPacketSize: Int64 = 0
    public var cwnd: Int64 = 0
    public var bbrProfile: String = ""
    public var obfsName: String = ""
    public var obfsPassword: String = ""
    public var obfsMinPacketSize: Int64 = 0
    public var obfsMaxPacketSize: Int64 = 0
    public var up: String = ""
    public var down: String = ""
    public var ignoreClientBandwidth: Bool = false
    public var masquerade: String = ""
    public var udpMtu: Int64 = 0

    public init() {}
}
