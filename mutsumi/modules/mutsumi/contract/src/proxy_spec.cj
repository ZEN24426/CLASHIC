package mutsumi_contract

import std.collection.{ArrayList, HashMap}

// Pure-primitive strongly-typed outbound and proxy-group specifications.
// Zero reflection, zero HashMap<String, Any>, zero upward dependencies.

public class DialerSpec {
    public var tfo: Bool = false
    public var mptcp: Bool = false
    public var interfaceName: String = ""
    public var routingMark: Int64 = 0
    public var ipVersion: String = ""
    public var dialerProxy: String = ""

    public init() {}
}

public class RealitySpec {
    public var present: Bool = false
    public var publicKey: String = ""
    public var shortId: String = ""
    public var supportX25519MLKEM768: Bool = false

    public init() {}
}

public class TlsSpec {
    public var enabled: Bool = false
    public var sni: String = ""
    public var alpn: ArrayList<String> = ArrayList<String>()
    public var skipCertVerify: Bool = false
    public var nameCertVerify: String = ""
    public var fingerprint: String = ""
    public var certificate: String = ""
    public var privateKey: String = ""
    public var clientFingerprint: String = ""
    public var reality: RealitySpec = RealitySpec()

    public init() {}
}

public class WsSpec {
    public var present: Bool = false
    public var path: String = ""
    public var headers: HashMap<String, String> = HashMap<String, String>()
    public var maxEarlyData: Int64 = 0
    public var earlyDataHeaderName: String = ""
    public var v2rayHttpUpgrade: Bool = false
    public var v2rayHttpUpgradeFastOpen: Bool = false

    public init() {}
}

public class GrpcSpec {
    public var present: Bool = false
    public var grpcServiceName: String = ""
    public var grpcUserAgent: String = ""
    public var pingInterval: Int64 = 0
    public var maxConnections: Int64 = 0
    public var minStreams: Int64 = 0
    public var maxStreams: Int64 = 0

    public init() {}
}

public class H2Spec {
    public var present: Bool = false
    public var host: ArrayList<String> = ArrayList<String>()
    public var path: String = ""

    public init() {}
}

public class XhttpHeaderSpec {
    public var key: String = ""
    public var value: String = ""

    public init() {}
    public init(key: String, value: String) {
        this.key = key
        this.value = value
    }
}

public class XhttpSpec {
    public var present: Bool = false
    public var path: String = "/"
    public var host: String = ""
    public var mode: String = "auto"
    public var headers: ArrayList<XhttpHeaderSpec> = ArrayList<XhttpHeaderSpec>()
    public var noGrpcHeader: Bool = false
    public var noSseHeader: Bool = false
    public var xPaddingBytes: String = ""
    public var scMaxEachPostBytes: Int64 = 0
    public var scMinPostsIntervalMs: Int64 = 0
    public var scMaxBufferedPosts: Int64 = 0
    public var hasDownloadSettings: Bool = false

    public init() {}
}

public class BrutalSpec {
    public var enabled: Bool = false
    public var up: String = ""
    public var down: String = ""

    public init() {}
}

public class SmuxSpec {
    public var present: Bool = false
    public var enabled: Bool = false
    public var protocol: String = ""
    public var maxConnections: Int64 = 0
    public var minStreams: Int64 = 0
    public var maxStreams: Int64 = 0
    public var padding: Bool = false
    public var statistic: Bool = false
    public var onlyTcp: Bool = false
    public var brutal: BrutalSpec = BrutalSpec()

    public init() {}
}

public class RematchSpec {
    public var targetRematchName: Option<String> = None
    public var targetSubRule: Option<String> = None

    public init() {}
}

public class SsPluginSpec {
    public var mode: String = ""
    public var host: String = ""
    public var path: String = ""
    public var tls: Bool = false
    public var skipCertVerify: Bool = false
    public var nameCertVerify: String = ""
    public var certificate: String = ""
    public var privateKey: String = ""
    public var fingerprint: String = ""
    public var mux: Bool = true
    public var headers: HashMap<String, String> = HashMap<String, String>()
    public var v2rayHttpUpgrade: Bool = false
    public var v2rayHttpUpgradeFastOpen: Bool = false
    public var password: String = ""
    public var version: Int64 = 2
    public var alpn: ArrayList<String> = ArrayList<String>()

    public init() {}
}

public class TrojanSsSpec {
    public var enabled: Bool = false
    public var method: String = ""
    public var password: String = ""

    public init() {}
}

public class SnellObfsSpec {
    public var mode: String = ""
    public var host: String = ""

    public init() {}
}

public class Hysteria2Spec {
    public var ports: String = ""
    public var hopInterval: String = ""
    public var obfs: String = ""
    public var obfsPassword: String = ""
    public var obfsMinPacketSize: Int64 = 512
    public var obfsMaxPacketSize: Int64 = 1200
    public var up: String = ""
    public var down: String = ""

    public init() {}
}

public class TuicSpec {
    public var udpRelayMode: String = ""
    public var heartbeatInterval: Int64 = 0
    public var requestTimeout: Int64 = 0
    public var maxUdpRelayPacketSize: Int64 = 0

    public init() {}
}

public class SsrSpec {
    public var obfs: String = ""
    public var obfsParam: String = ""
    public var protocol: String = ""
    public var protocolParam: String = ""

    public init() {}
}

public class SnellSpec {
    public var psk: String = ""
    public var userKey: String = ""
    public var version: Int64 = 0
    public var reuse: Bool = false
    public var mode: String = ""
    public var obfs: SnellObfsSpec = SnellObfsSpec()

    public init() {}
}

public class SshSpec {
    public var privateKey: String = ""
    public var privateKeyPassphrase: String = ""
    public var hostKey: ArrayList<String> = ArrayList<String>()
    public var hostKeyAlgorithms: ArrayList<String> = ArrayList<String>()

    public init() {}
}

public class AnyTlsSpec {
    public var clientMetadata: String = ""
    public var disableReuse: Bool = false
    public var idleSessionCheckInterval: Int64 = 30
    public var idleSessionTimeout: Int64 = 30
    public var minIdleSession: Int64 = 0

    public init() {}
}

public class TrustTunnelSpec {
    public var maxConnections: Int64 = 0
    public var minStreams: Int64 = 0
    public var maxStreams: Int64 = 0

    public init() {}
}

public class GostRelaySpec {
    public var forward: Bool = false
    public var ws: Bool = false
    public var mux: Bool = false

    public init() {}
}

public class ProxySpec {
    public var name: String = ""
    public var proxyType: String = ""
    public var server: String = ""
    public var port: Int64 = 0
    public var hasPort: Bool = false
    public var uuid: String = ""
    public var username: String = ""
    public var password: String = ""
    public var cipher: String = ""
    public var alterId: Int64 = 0
    public var flow: String = ""
    public var encryption: String = ""
    public var network: String = ""
    public var udp: Bool = false
    public var hasUdp: Bool = false
    public var packetAddr: Bool = false
    public var xudp: Bool = false
    public var packetEncoding: String = ""
    public var plugin: String = ""
    public var udpOverTcp: Bool = false

    public var dialer: DialerSpec = DialerSpec()
    public var tls: TlsSpec = TlsSpec()
    public var ws: WsSpec = WsSpec()
    public var grpc: GrpcSpec = GrpcSpec()
    public var h2: H2Spec = H2Spec()
    public var xhttp: XhttpSpec = XhttpSpec()
    public var smux: SmuxSpec = SmuxSpec()
    public var httpHeaders: Option<HashMap<String, String>> = None

    public var rematch: RematchSpec = RematchSpec()
    public var ssPlugin: SsPluginSpec = SsPluginSpec()
    public var trojanSs: TrojanSsSpec = TrojanSsSpec()
    public var hysteria2: Hysteria2Spec = Hysteria2Spec()
    public var tuic: TuicSpec = TuicSpec()
    public var ssr: SsrSpec = SsrSpec()
    public var snell: SnellSpec = SnellSpec()
    public var ssh: SshSpec = SshSpec()
    public var anyTls: AnyTlsSpec = AnyTlsSpec()
    public var trustTunnel: TrustTunnelSpec = TrustTunnelSpec()
    public var gostRelay: GostRelaySpec = GostRelaySpec()

    public init() {}
}

public class ProxyGroupSpec {
    public var name: String = ""
    public var groupType: String = ""
    public var proxies: ArrayList<String> = ArrayList<String>()
    public var use: ArrayList<String> = ArrayList<String>()
    public var url: String = ""
    public var interval: Int64 = 0
    public var timeout: Int64 = 0
    public var maxFailedTimes: Int64 = 0
    public var emptyFallback: String = ""
    public var lazy: Bool = true
    public var disableUdp: Bool = false
    public var filter: String = ""
    public var excludeFilter: String = ""
    public var excludeType: String = ""
    public var expectedStatus: String = ""
    public var includeAll: Bool = false
    public var includeAllProxies: Bool = false
    public var includeAllProviders: Bool = false
    public var hidden: Bool = false
    public var icon: String = ""

    // Type-specific fields
    public var tolerance: UInt16 = UInt16(0)
    public var defaultSelected: String = ""
    public var strategy: String = ""
    public var hashKey: String = ""

    // Deprecated-field markers preserved for upstream warning compatibility
    public var hasRoutingMark: Bool = false
    public var hasInterfaceName: Bool = false
    public var hasDialerProxy: Bool = false

    public init() {}
}
