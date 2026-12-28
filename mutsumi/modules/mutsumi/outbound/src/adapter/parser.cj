package mutsumi_outbound.adapter

// 对照 mihomo adapter/parser.go。
// 差异：
//   - Go functional options（ProxyOption func）→ ProxyOption 类 +
//     WithDialerForAPI/WithTunnelForAPI/WithProviderName 工厂（Cangjie 闭包
//     不能捕获 var，函数式选项无法改写共享状态）；
//   - [-] smux（SingMuxOption → NewSingMux 分支，transport 批次）；
//   - [-] NewAutoCloseProxyAdapter / runtime.SetFinalizer（Cangjie 无 finalizer）；
//   - 仅支持已移植类型：direct/dns/reject/rematch/socks5/http/vmess/ss/vless/trojan；其余类型报
//     "unsupport proxy type"（后续批次逐步放开）。

import std.collection.HashMap

import mutsumi_outbound.adapter.outbound
import mutsumi_schema.common.structure
import mutsumi_base.common.utils
import mutsumi_contract.{DialerSpec, ProxySpec}
import mutsumi_contract.constant

// ProxyOption：ParseProxy 的可选参数（对照 Go proxyOption）。
public class ProxyOption {
    public var DialerForAPI: Option<constant.Dialer> = None
    public var TunnelForAPI: Option<constant.Tunnel> = None
    public var ProviderName: String = ""

    public init() {
    }
}

public func WithDialerForAPI(dialer: constant.Dialer): ProxyOption {
    let o = ProxyOption()
    o.DialerForAPI = Some(dialer)
    return o
}

public func WithTunnelForAPI(tunnel: constant.Tunnel): ProxyOption {
    let o = ProxyOption()
    o.TunnelForAPI = Some(tunnel)
    return o
}

public func WithProviderName(name: String): ProxyOption {
    let o = ProxyOption()
    o.ProviderName = name
    return o
}

func applyProxyOptions(options: Array<ProxyOption>): ProxyOption {
    let merged = ProxyOption()
    for (o in options) {
        if (o.DialerForAPI.isSome()) {
            merged.DialerForAPI = o.DialerForAPI
        }
        if (o.TunnelForAPI.isSome()) {
            merged.TunnelForAPI = o.TunnelForAPI
        }
        if (o.ProviderName != "") {
            merged.ProviderName = o.ProviderName
        }
    }
    return merged
}

// closeQuietly：解析失败时释放已在构造期注册的进程级状态（上游 dd74780d）。
func closeQuietly(adapter: outbound.ProxyAdapter): Unit {
    try {
        adapter.Close()
    } catch (_: Exception) {
        ()
    }
}

// ParseProxy 解析代理映射为 C.Proxy（对照 Go ParseProxy）。
// 返回 (proxy, err)；type 缺失/非字符串 → "missing type"，
// 未知类型 → "unsupport proxy type: xxx"。
public func ParseProxy(mapping: HashMap<String, Any>, options: Array<ProxyOption>): (Option<constant.Proxy>, Option<Exception>) {
    let opt = applyProxyOptions(options)
    let decoder = structure.NewDecoder(structure.Option(TagName: "proxy", WeaklyTypedInput: true, KeyReplacer: structure.DefaultKeyReplacer))
    let typeRaw = mapping.get("type")
    if (typeRaw.isNone() || !(typeRaw.getOrThrow() is String)) {
        return (None, Some(Exception("missing type")))
    }
    let proxyType = (typeRaw.getOrThrow() as String).getOrThrow()

    // 解码 + 回填 BasicOption 内部字段（Go 在 Decode 前预置，语义等价：
    // 这些字段无 proxy tag，decoder 不会覆盖）。
    func setBasic(basic: outbound.BasicOption): Unit {
        basic.DialerForAPI = opt.DialerForAPI
        basic.TunnelForAPI = opt.TunnelForAPI
        basic.ProviderName = opt.ProviderName
    }

    var proxy: Option<outbound.ProxyAdapter> = None
    match (proxyType) {
        case "direct" =>
            let directOption = outbound.DirectOption()
            try {
                decoder.Decode(mapping, directOption)
            } catch (e: Exception) {
                return (None, Some(e))
            }
            setBasic(directOption.Basic)
            proxy = Some(outbound.NewDirectWithOption(directOption))
        case "dns" =>
            let dnsOption = outbound.DnsOption()
            try {
                decoder.Decode(mapping, dnsOption)
            } catch (e: Exception) {
                return (None, Some(e))
            }
            setBasic(dnsOption.Basic)
            proxy = Some(outbound.NewDnsWithOption(dnsOption))
        case "reject" =>
            let rejectOption = outbound.RejectOption()
            try {
                decoder.Decode(mapping, rejectOption)
            } catch (e: Exception) {
                return (None, Some(e))
            }
            setBasic(rejectOption.Basic)
            proxy = Some(outbound.NewRejectWithOption(rejectOption))
        case "rematch" =>
            let rematchOption = outbound.RematchOption()
            try {
                decoder.Decode(mapping, rematchOption)
            } catch (e: Exception) {
                return (None, Some(e))
            }
            setBasic(rematchOption.Basic)
            let (rematch, rerr) = outbound.NewRematch(rematchOption)
            if (rerr.isSome()) {
                return (None, rerr)
            }
            proxy = Some(rematch)
        case "socks5" =>
            let socksOption = outbound.Socks5Option()
            try {
                decoder.Decode(mapping, socksOption)
            } catch (e: Exception) {
                return (None, Some(e))
            }
            setBasic(socksOption.Basic)
            let (socks5, serr) = outbound.NewSocks5(socksOption)
            if (serr.isSome()) {
                return (None, serr)
            }
            proxy = Some(socks5)
        case "vmess" =>
            let vmessOption = outbound.VmessOption()
            try {
                decoder.Decode(mapping, vmessOption)
            } catch (e: Exception) {
                return (None, Some(e))
            }
            setBasic(vmessOption.Basic)
            let (vm, verr) = outbound.NewVmess(vmessOption)
            if (verr.isSome()) {
                return (None, verr)
            }
            proxy = Some(vm)
        case "ss" =>
            let ssOption = outbound.ShadowSocksOption()
            try {
                decoder.Decode(mapping, ssOption)
            } catch (e: Exception) {
                return (None, Some(e))
            }
            setBasic(ssOption.Basic)
            let (ss, sserr) = outbound.NewShadowSocks(ssOption)
            if (sserr.isSome()) {
                return (None, sserr)
            }
            proxy = Some(ss)
        case "vless" =>
            let vlessOption = outbound.VlessOption()
            try {
                decoder.Decode(mapping, vlessOption)
            } catch (e: Exception) {
                return (None, Some(e))
            }
            setBasic(vlessOption.Basic)
            let (vl, vlerr) = outbound.NewVless(vlessOption)
            if (vlerr.isSome()) {
                return (None, vlerr)
            }
            proxy = Some(vl)
        case "http" =>
            let httpOption = outbound.HttpOption()
            try {
                decoder.Decode(mapping, httpOption)
            } catch (e: Exception) {
                return (None, Some(e))
            }
            setBasic(httpOption.Basic)
            let (http, herr) = outbound.NewHttp(httpOption)
            if (herr.isSome()) {
                return (None, herr)
            }
            proxy = Some(http)
        case "trojan" =>
            let trojanOption = outbound.TrojanOption()
            try {
                decoder.Decode(mapping, trojanOption)
            } catch (e: Exception) {
                return (None, Some(e))
            }
            setBasic(trojanOption.Basic)
            let (tj, tjerr) = outbound.NewTrojan(trojanOption)
            if (tjerr.isSome()) {
                return (None, tjerr)
            }
            proxy = Some(tj)
        case "trusttunnel" =>
            let ttOption = outbound.TrustTunnelOption()
            try {
                decoder.Decode(mapping, ttOption)
            } catch (e: Exception) {
                return (None, Some(e))
            }
            setBasic(ttOption.Basic)
            let (ttc, tterr) = outbound.NewTrustTunnel(ttOption)
            if (tterr.isSome()) {
                return (None, tterr)
            }
            proxy = Some(ttc)
        case "anytls" =>
            let anytlsOption = outbound.AnyTLSOption()
            try {
                decoder.Decode(mapping, anytlsOption)
            } catch (e: Exception) {
                return (None, Some(e))
            }
            setBasic(anytlsOption.Basic)
            let (at, aterr) = outbound.NewAnyTLS(anytlsOption)
            if (aterr.isSome()) {
                return (None, aterr)
            }
            proxy = Some(at)
        case "snell" =>
            let snellOption = outbound.SnellOption()
            try {
                decoder.Decode(mapping, snellOption)
            } catch (e: Exception) {
                return (None, Some(e))
            }
            setBasic(snellOption.Basic)
            let (sn, snerr) = outbound.NewSnell(snellOption)
            if (snerr.isSome()) {
                return (None, snerr)
            }
            proxy = Some(sn)
        case "tuic" =>
            let tuicOption = outbound.TuicOption()
            try {
                decoder.Decode(mapping, tuicOption)
            } catch (e: Exception) {
                return (None, Some(e))
            }
            setBasic(tuicOption.Basic)
            let (tu, tuerr) = outbound.NewTuic(tuicOption)
            if (tuerr.isSome()) {
                return (None, tuerr)
            }
            proxy = Some(tu)
        case "hysteria2" | "hy2" =>
            let hy2Option = outbound.Hysteria2Option()
            try {
                decoder.Decode(mapping, hy2Option)
            } catch (e: Exception) {
                return (None, Some(e))
            }
            setBasic(hy2Option.Basic)
            let (hy2, hy2err) = outbound.NewHysteria2(hy2Option)
            if (hy2err.isSome()) {
                return (None, hy2err)
            }
            proxy = Some(hy2)
        case "shadowsocksr" | "ssr" =>
            let ssrOption = outbound.ShadowSocksROption()
            try {
                decoder.Decode(mapping, ssrOption)
            } catch (e: Exception) {
                return (None, Some(e))
            }
            setBasic(ssrOption.Basic)
            let (ssrP, ssrErr) = outbound.NewShadowSocksR(ssrOption)
            if (ssrErr.isSome()) {
                return (None, ssrErr)
            }
            proxy = Some(ssrP)
        case "ssh" =>
            let sshOption = outbound.SshOption()
            try {
                decoder.Decode(mapping, sshOption)
            } catch (e: Exception) {
                return (None, Some(e))
            }
            setBasic(sshOption.Basic)
            let (sh, sherr) = outbound.NewSsh(sshOption)
            if (sherr.isSome()) {
                return (None, sherr)
            }
            proxy = Some(sh)
        case "gost-relay" | "gostrelay" =>
            let grOption = outbound.GostRelayOption()
            try {
                decoder.Decode(mapping, grOption)
            } catch (e: Exception) {
                return (None, Some(e))
            }
            setBasic(grOption.Basic)
            let (gr, grerr) = outbound.NewGostRelay(grOption)
            if (grerr.isSome()) {
                return (None, grerr)
            }
            proxy = Some(gr)
        case _ =>
            return (None, Some(Exception("unsupport proxy type: ${proxyType}")))
    }

    var adapter = proxy.getOrThrow()
    // proxy 级 smux 包装（对照上游 SingMuxOption 分支）。
    // 真 YAML 路径下嵌套块的运行时类型是 OrderedMap（UnmarshalOrderedWithPos 保序产物），
    // 硬 `as HashMap` 恒 None 会静默跳过包装（#36）；判定走 IsAnyMap，解码交给 Decoder
    // （其内部 toHashMap 两种形态都吃）。
    let smuxRaw = mapping.get("smux")
    if (smuxRaw.isSome() && utils.IsAnyMap(smuxRaw.getOrThrow())) {
        let sopt = outbound.SingMuxOption()
        try {
            decoder.Decode(smuxRaw.getOrThrow(), sopt)
        } catch (e: Exception) {
            // 构造期可能已注册进程级状态，失败必须关闭（上游 dd74780d）
            closeQuietly(adapter)
            return (None, Some(e))
        }
        if (sopt.Enabled) {
            let (wrapped, werr) = outbound.NewSingMux(sopt, adapter)
            if (werr.isSome()) {
                closeQuietly(adapter)
                return (None, werr)
            }
            adapter = wrapped.getOrThrow()
        }
    }
    return (Some(NewProxy(adapter)), None)
}

func fillBasicFromSpec(dst: outbound.BasicOption, src: DialerSpec, opt: ProxyOption): Unit {
    dst.TFO = src.tfo
    dst.MPTCP = src.mptcp
    dst.Interface = src.interfaceName
    dst.RoutingMark = src.routingMark
    dst.IPVersion = src.ipVersion
    dst.DialerProxy = src.dialerProxy
    dst.DialerForAPI = opt.DialerForAPI
    dst.TunnelForAPI = opt.TunnelForAPI
    dst.ProviderName = opt.ProviderName
}

func fillRealityFromSpec(dst: outbound.RealityOptions, spec: ProxySpec): Unit {
    dst.PublicKey = spec.tls.reality.publicKey
    dst.ShortId = spec.tls.reality.shortId
    dst.SupportX25519MLKEM768 = spec.tls.reality.supportX25519MLKEM768
}

// ParseProxySpec builds a constant.Proxy directly from a strongly-typed ProxySpec
// with zero HashMap<String, Any> boxing and zero structure.Decoder reflection.
public func ParseProxySpec(spec: ProxySpec, options: Array<ProxyOption>): (Option<constant.Proxy>, Option<Exception>) {
    let opt = applyProxyOptions(options)
    if (spec.proxyType == "") {
        return (None, Some(Exception("missing type")))
    }

    var proxy: Option<outbound.ProxyAdapter> = None
    match (spec.proxyType) {
        case "direct" =>
            let o = outbound.DirectOption()
            o.Name = spec.name
            fillBasicFromSpec(o.Basic, spec.dialer, opt)
            proxy = Some(outbound.NewDirectWithOption(o))
        case "dns" =>
            let o = outbound.DnsOption()
            o.Name = spec.name
            fillBasicFromSpec(o.Basic, spec.dialer, opt)
            proxy = Some(outbound.NewDnsWithOption(o))
        case "reject" =>
            let o = outbound.RejectOption()
            o.Name = spec.name
            fillBasicFromSpec(o.Basic, spec.dialer, opt)
            proxy = Some(outbound.NewRejectWithOption(o))
        case "rematch" =>
            let o = outbound.RematchOption()
            o.Name = spec.name
            if (let Some(v) <- spec.rematch.targetRematchName) {
                o.TargetRematchName.set(v)
            }
            if (let Some(v) <- spec.rematch.targetSubRule) {
                o.TargetSubRule.set(v)
            }
            fillBasicFromSpec(o.Basic, spec.dialer, opt)
            let (rm, err) = outbound.NewRematch(o)
            if (err.isSome()) { return (None, err) }
            proxy = Some(rm)
        case "socks5" =>
            let o = outbound.Socks5Option()
            o.Name = spec.name
            o.Server = spec.server
            o.Port = spec.port
            o.UserName = spec.username
            o.Password = spec.password
            o.TLS = spec.tls.enabled
            o.UDP = spec.udp
            o.SkipCertVerify = spec.tls.skipCertVerify
            o.NameCertVerify = spec.tls.nameCertVerify
            o.Fingerprint = spec.tls.fingerprint
            o.Certificate = spec.tls.certificate
            o.PrivateKey = spec.tls.privateKey
            fillBasicFromSpec(o.Basic, spec.dialer, opt)
            let (s5, err) = outbound.NewSocks5(o)
            if (err.isSome()) { return (None, err) }
            proxy = Some(s5)
        case "http" =>
            let o = outbound.HttpOption()
            o.Name = spec.name
            o.Server = spec.server
            o.Port = spec.port
            o.UserName = spec.username
            o.Password = spec.password
            o.TLS = spec.tls.enabled
            o.SNI = spec.tls.sni
            o.SkipCertVerify = spec.tls.skipCertVerify
            o.NameCertVerify = spec.tls.nameCertVerify
            o.Fingerprint = spec.tls.fingerprint
            o.Certificate = spec.tls.certificate
            o.PrivateKey = spec.tls.privateKey
            o.Headers = spec.httpHeaders
            fillBasicFromSpec(o.Basic, spec.dialer, opt)
            let (hp, err) = outbound.NewHttp(o)
            if (err.isSome()) { return (None, err) }
            proxy = Some(hp)
        case "vmess" =>
            let o = outbound.VmessOption()
            o.Name = spec.name
            o.Server = spec.server
            o.Port = spec.port
            o.UUID = spec.uuid
            o.AlterID = spec.alterId
            o.Cipher = spec.cipher
            o.UDP = spec.udp
            o.Network = spec.network
            o.TLS = spec.tls.enabled
            o.ServerName = spec.tls.sni
            o.ALPN = spec.tls.alpn
            o.SkipCertVerify = spec.tls.skipCertVerify
            o.NameCertVerify = spec.tls.nameCertVerify
            o.Fingerprint = spec.tls.fingerprint
            o.Certificate = spec.tls.certificate
            o.PrivateKey = spec.tls.privateKey
            o.ClientFingerprint = spec.tls.clientFingerprint
            fillRealityFromSpec(o.RealityOpts, spec)
            o.PacketEncoding = spec.packetEncoding
            o.WsOpts.Path = spec.ws.path
            o.WsOpts.Headers = spec.ws.headers
            o.WsOpts.MaxEarlyData = spec.ws.maxEarlyData
            o.WsOpts.EarlyDataHeaderName = spec.ws.earlyDataHeaderName
            o.WsOpts.V2rayHttpUpgrade = spec.ws.v2rayHttpUpgrade
            o.WsOpts.V2rayHttpUpgradeFastOpen = spec.ws.v2rayHttpUpgradeFastOpen
            o.H2Opts.Host = spec.h2.host
            o.H2Opts.Path = spec.h2.path
            o.GrpcOpts.GrpcServiceName = spec.grpc.grpcServiceName
            o.GrpcOpts.GrpcUserAgent = spec.grpc.grpcUserAgent
            o.GrpcOpts.PingInterval = spec.grpc.pingInterval
            o.GrpcOpts.MaxConnections = spec.grpc.maxConnections
            o.GrpcOpts.MinStreams = spec.grpc.minStreams
            o.GrpcOpts.MaxStreams = spec.grpc.maxStreams
            fillBasicFromSpec(o.Basic, spec.dialer, opt)
            let (vm, err) = outbound.NewVmess(o)
            if (err.isSome()) { return (None, err) }
            proxy = Some(vm)
        case "ss" =>
            let o = outbound.ShadowSocksOption()
            o.Name = spec.name
            o.Server = spec.server
            o.Port = spec.port
            o.Password = spec.password
            o.Cipher = spec.cipher
            o.UDP = spec.udp
            o.Plugin = spec.plugin
            o.UDPOverTCP = spec.udpOverTcp
            o.ClientFingerprint = spec.tls.clientFingerprint
            o.PluginOpts.Mode = spec.ssPlugin.mode
            o.PluginOpts.Host = spec.ssPlugin.host
            o.PluginOpts.Path = spec.ssPlugin.path
            o.PluginOpts.TLS = spec.ssPlugin.tls
            o.PluginOpts.SkipCertVerify = spec.ssPlugin.skipCertVerify
            o.PluginOpts.NameCertVerify = spec.ssPlugin.nameCertVerify
            o.PluginOpts.Certificate = spec.ssPlugin.certificate
            o.PluginOpts.PrivateKey = spec.ssPlugin.privateKey
            o.PluginOpts.Fingerprint = spec.ssPlugin.fingerprint
            o.PluginOpts.Mux = spec.ssPlugin.mux
            o.PluginOpts.Headers = spec.ssPlugin.headers
            o.PluginOpts.V2rayHttpUpgrade = spec.ssPlugin.v2rayHttpUpgrade
            o.PluginOpts.V2rayHttpUpgradeFastOpen = spec.ssPlugin.v2rayHttpUpgradeFastOpen
            o.PluginOpts.Password = spec.ssPlugin.password
            o.PluginOpts.Version = spec.ssPlugin.version
            o.PluginOpts.ALPN = spec.ssPlugin.alpn
            fillBasicFromSpec(o.Basic, spec.dialer, opt)
            let (ss, err) = outbound.NewShadowSocks(o)
            if (err.isSome()) { return (None, err) }
            proxy = Some(ss)
        case "vless" =>
            let o = outbound.VlessOption()
            o.Name = spec.name
            o.Server = spec.server
            o.Port = spec.port
            o.UUID = spec.uuid
            o.Flow = spec.flow
            o.TLS = spec.tls.enabled
            o.ALPN = spec.tls.alpn
            o.UDP = spec.udp
            o.PacketAddr = spec.packetAddr
            o.XUDP = spec.xudp
            o.PacketEncoding = spec.packetEncoding
            o.Encryption = spec.encryption
            o.Network = spec.network
            o.ServerName = spec.tls.sni
            o.SkipCertVerify = spec.tls.skipCertVerify
            o.NameCertVerify = spec.tls.nameCertVerify
            o.Fingerprint = spec.tls.fingerprint
            o.Certificate = spec.tls.certificate
            o.PrivateKey = spec.tls.privateKey
            o.ClientFingerprint = spec.tls.clientFingerprint
            fillRealityFromSpec(o.RealityOpts, spec)
            o.WsOpts.Path = spec.ws.path
            o.WsOpts.Headers = spec.ws.headers
            o.WsOpts.MaxEarlyData = spec.ws.maxEarlyData
            o.WsOpts.EarlyDataHeaderName = spec.ws.earlyDataHeaderName
            o.WsOpts.V2rayHttpUpgrade = spec.ws.v2rayHttpUpgrade
            o.WsOpts.V2rayHttpUpgradeFastOpen = spec.ws.v2rayHttpUpgradeFastOpen
            o.H2Opts.Host = spec.h2.host
            o.H2Opts.Path = spec.h2.path
            o.GrpcOpts.GrpcServiceName = spec.grpc.grpcServiceName
            o.GrpcOpts.GrpcUserAgent = spec.grpc.grpcUserAgent
            o.GrpcOpts.PingInterval = spec.grpc.pingInterval
            o.GrpcOpts.MaxConnections = spec.grpc.maxConnections
            o.GrpcOpts.MinStreams = spec.grpc.minStreams
            o.GrpcOpts.MaxStreams = spec.grpc.maxStreams
            fillBasicFromSpec(o.Basic, spec.dialer, opt)
            let (vl, err) = outbound.NewVless(o)
            if (err.isSome()) { return (None, err) }
            proxy = Some(vl)
        case "trojan" =>
            let o = outbound.TrojanOption()
            o.Name = spec.name
            o.Server = spec.server
            o.Port = spec.port
            o.Password = spec.password
            o.UDP = spec.udp
            o.SNI = spec.tls.sni
            o.ALPN = spec.tls.alpn
            o.SkipCertVerify = spec.tls.skipCertVerify
            o.NameCertVerify = spec.tls.nameCertVerify
            o.Fingerprint = spec.tls.fingerprint
            o.Certificate = spec.tls.certificate
            o.PrivateKey = spec.tls.privateKey
            o.Network = spec.network
            o.ClientFingerprint = spec.tls.clientFingerprint
            fillRealityFromSpec(o.RealityOpts, spec)
            o.WsOpts.Path = spec.ws.path
            o.WsOpts.Headers = spec.ws.headers
            o.WsOpts.MaxEarlyData = spec.ws.maxEarlyData
            o.WsOpts.EarlyDataHeaderName = spec.ws.earlyDataHeaderName
            o.WsOpts.V2rayHttpUpgrade = spec.ws.v2rayHttpUpgrade
            o.WsOpts.V2rayHttpUpgradeFastOpen = spec.ws.v2rayHttpUpgradeFastOpen
            o.GrpcOpts.GrpcServiceName = spec.grpc.grpcServiceName
            o.GrpcOpts.GrpcUserAgent = spec.grpc.grpcUserAgent
            o.GrpcOpts.PingInterval = spec.grpc.pingInterval
            o.GrpcOpts.MaxConnections = spec.grpc.maxConnections
            o.GrpcOpts.MinStreams = spec.grpc.minStreams
            o.GrpcOpts.MaxStreams = spec.grpc.maxStreams
            o.SSOpts.Enabled = spec.trojanSs.enabled
            o.SSOpts.Method = spec.trojanSs.method
            o.SSOpts.Password = spec.trojanSs.password
            fillBasicFromSpec(o.Basic, spec.dialer, opt)
            let (tj, err) = outbound.NewTrojan(o)
            if (err.isSome()) { return (None, err) }
            proxy = Some(tj)
        case "trusttunnel" =>
            let o = outbound.TrustTunnelOption()
            o.Name = spec.name
            o.Server = spec.server
            o.Port = spec.port
            o.UserName = spec.username
            o.Password = spec.password
            o.ALPN = spec.tls.alpn
            o.SNI = spec.tls.sni
            o.SkipCertVerify = spec.tls.skipCertVerify
            o.NameCertVerify = spec.tls.nameCertVerify
            o.Fingerprint = spec.tls.fingerprint
            o.Certificate = spec.tls.certificate
            o.PrivateKey = spec.tls.privateKey
            o.UDP = spec.udp
            o.MaxConnections = spec.trustTunnel.maxConnections
            o.MinStreams = spec.trustTunnel.minStreams
            o.MaxStreams = spec.trustTunnel.maxStreams
            fillBasicFromSpec(o.Basic, spec.dialer, opt)
            let (tt, err) = outbound.NewTrustTunnel(o)
            if (err.isSome()) { return (None, err) }
            proxy = Some(tt)
        case "anytls" =>
            let o = outbound.AnyTLSOption()
            o.Name = spec.name
            o.Server = spec.server
            o.Port = spec.port
            o.Password = spec.password
            o.SNI = spec.tls.sni
            o.ALPN = spec.tls.alpn
            o.SkipCertVerify = spec.tls.skipCertVerify
            o.UDP = spec.udp
            o.ClientMetadata = spec.anyTls.clientMetadata
            o.NameCertVerify = spec.tls.nameCertVerify
            o.Fingerprint = spec.tls.fingerprint
            o.Certificate = spec.tls.certificate
            o.PrivateKey = spec.tls.privateKey
            o.ClientFingerprint = spec.tls.clientFingerprint
            o.DisableReuse = spec.anyTls.disableReuse
            o.IdleSessionCheckInterval = spec.anyTls.idleSessionCheckInterval
            o.IdleSessionTimeout = spec.anyTls.idleSessionTimeout
            o.MinIdleSession = spec.anyTls.minIdleSession
            fillBasicFromSpec(o.Basic, spec.dialer, opt)
            let (at, err) = outbound.NewAnyTLS(o)
            if (err.isSome()) { return (None, err) }
            proxy = Some(at)
        case "snell" =>
            let o = outbound.SnellOption()
            o.Name = spec.name
            o.Server = spec.server
            o.Port = spec.port
            o.Psk = spec.snell.psk
            o.UserKey = spec.snell.userKey
            o.UDP = spec.udp
            o.Version = spec.snell.version
            o.Reuse = spec.snell.reuse
            o.Mode = spec.snell.mode
            o.ObfsOpts.Mode = spec.snell.obfs.mode
            o.ObfsOpts.Host = spec.snell.obfs.host
            fillBasicFromSpec(o.Basic, spec.dialer, opt)
            let (sn, err) = outbound.NewSnell(o)
            if (err.isSome()) { return (None, err) }
            proxy = Some(sn)
        case "tuic" =>
            let o = outbound.TuicOption()
            o.Name = spec.name
            o.Server = spec.server
            o.Port = if (spec.hasPort) { spec.port } else { 443 }
            o.UUID = spec.uuid
            o.Password = spec.password
            o.SNI = spec.tls.sni
            o.SkipCertVerify = spec.tls.skipCertVerify
            o.ALPN = spec.tls.alpn
            o.UDPRelayMode = spec.tuic.udpRelayMode
            o.HeartbeatInterval = spec.tuic.heartbeatInterval
            o.RequestTimeout = spec.tuic.requestTimeout
            o.MaxUdpRelayPacketSize = spec.tuic.maxUdpRelayPacketSize
            o.UDP = if (spec.hasUdp) { spec.udp } else { true }
            fillBasicFromSpec(o.Basic, spec.dialer, opt)
            let (tu, err) = outbound.NewTuic(o)
            if (err.isSome()) { return (None, err) }
            proxy = Some(tu)
        case "hysteria2" | "hy2" =>
            let o = outbound.Hysteria2Option()
            o.Name = spec.name
            o.Server = spec.server
            o.Port = if (spec.hasPort) { spec.port } else { 443 }
            o.Ports = spec.hysteria2.ports
            o.HopInterval = spec.hysteria2.hopInterval
            o.Password = spec.password
            o.Obfs = spec.hysteria2.obfs
            o.ObfsPassword = spec.hysteria2.obfsPassword
            o.ObfsMinPacketSize = spec.hysteria2.obfsMinPacketSize
            o.ObfsMaxPacketSize = spec.hysteria2.obfsMaxPacketSize
            o.SNI = spec.tls.sni
            o.SkipCertVerify = spec.tls.skipCertVerify
            o.ALPN = spec.tls.alpn
            o.Up = spec.hysteria2.up
            o.Down = spec.hysteria2.down
            o.UDP = if (spec.hasUdp) { spec.udp } else { true }
            fillBasicFromSpec(o.Basic, spec.dialer, opt)
            let (hy2, err) = outbound.NewHysteria2(o)
            if (err.isSome()) { return (None, err) }
            proxy = Some(hy2)
        case "shadowsocksr" | "ssr" =>
            let o = outbound.ShadowSocksROption()
            o.Name = spec.name
            o.Server = spec.server
            o.Port = spec.port
            o.Password = spec.password
            o.Cipher = spec.cipher
            o.Obfs = spec.ssr.obfs
            o.ObfsParam = spec.ssr.obfsParam
            o.Protocol = spec.ssr.protocol
            o.ProtocolParam = spec.ssr.protocolParam
            o.UDP = spec.udp
            fillBasicFromSpec(o.Basic, spec.dialer, opt)
            let (ssrP, err) = outbound.NewShadowSocksR(o)
            if (err.isSome()) { return (None, err) }
            proxy = Some(ssrP)
        case "ssh" =>
            let o = outbound.SshOption()
            o.Name = spec.name
            o.Server = spec.server
            o.Port = spec.port
            o.UserName = spec.username
            o.Password = spec.password
            o.PrivateKey = spec.ssh.privateKey
            o.PrivateKeyPassphrase = spec.ssh.privateKeyPassphrase
            o.HostKey = spec.ssh.hostKey
            o.HostKeyAlgorithms = spec.ssh.hostKeyAlgorithms
            fillBasicFromSpec(o.Basic, spec.dialer, opt)
            let (sh, err) = outbound.NewSsh(o)
            if (err.isSome()) { return (None, err) }
            proxy = Some(sh)
        case "gost-relay" | "gostrelay" =>
            let o = outbound.GostRelayOption()
            o.Name = spec.name
            o.Server = spec.server
            o.Port = spec.port
            o.Forward = spec.gostRelay.forward
            o.UDP = spec.udp
            o.WS = spec.gostRelay.ws
            o.WSOpts.Path = spec.ws.path
            o.WSOpts.Headers = spec.ws.headers
            o.TLS = spec.tls.enabled
            o.Mux = spec.gostRelay.mux
            o.SNI = spec.tls.sni
            o.Username = spec.username
            o.Password = spec.password
            o.SkipCertVerify = spec.tls.skipCertVerify
            o.NameCertVerify = spec.tls.nameCertVerify
            o.Fingerprint = spec.tls.fingerprint
            o.Certificate = spec.tls.certificate
            o.PrivateKey = spec.tls.privateKey
            o.ClientFingerprint = spec.tls.clientFingerprint
            fillBasicFromSpec(o.Basic, spec.dialer, opt)
            let (gr, err) = outbound.NewGostRelay(o)
            if (err.isSome()) { return (None, err) }
            proxy = Some(gr)
        case _ =>
            return (None, Some(Exception("unsupport proxy type: ${spec.proxyType}")))
    }

    var adapter = proxy.getOrThrow()
    if (spec.smux.present && spec.smux.enabled) {
        let sopt = outbound.SingMuxOption()
        sopt.Enabled = true
        sopt.Protocol = spec.smux.protocol
        sopt.MaxConnections = spec.smux.maxConnections
        sopt.MinStreams = spec.smux.minStreams
        sopt.MaxStreams = spec.smux.maxStreams
        sopt.Padding = spec.smux.padding
        sopt.Statistic = spec.smux.statistic
        sopt.OnlyTcp = spec.smux.onlyTcp
        sopt.BrutalOpts.Enabled = spec.smux.brutal.enabled
        sopt.BrutalOpts.Up = spec.smux.brutal.up
        sopt.BrutalOpts.Down = spec.smux.brutal.down
        let (wrapped, werr) = outbound.NewSingMux(sopt, adapter)
        if (werr.isSome()) {
            closeQuietly(adapter)
            return (None, werr)
        }
        adapter = wrapped.getOrThrow()
    }
    return (Some(NewProxy(adapter)), None)
}
