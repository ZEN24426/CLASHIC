package mutsumi_inbound.listener.inbound

// 对齐 mihomo listener/parse.go。
// 全量切换至强类型 mutsumi_contract.ListenerSpec（覆盖全部 15 类监听器），
// 彻底移除动态反射解码。

import std.collection.ArrayList

import mutsumi_contract.{
    AuthUserSpec,
    ListenerSpec,
    RealityConfigSpec,
    RealityLimitFallbackSpec,
    ShadowTLSSpec,
    ShadowsocksSimpleObfsSpec,
    constant
}
import mutsumi_inbound.listener.config as LC

func fillBaseOption(dst: BaseOption, spec: ListenerSpec): Unit {
    dst.NameStr = spec.name
    dst.Listen = spec.listen
    dst.Port = spec.port
    dst.SpecialRules = spec.rule
    dst.SpecialProxy = spec.proxy
    dst.RoutingMark = spec.routingMark
}

func fillAuthUsers(dst: ArrayList<AuthUser>, src: ArrayList<AuthUserSpec>): Unit {
    for (u in src) {
        let au = AuthUser()
        au.Username = u.username
        au.Password = u.password
        dst.add(au)
    }
}

func fillRealityLimit(dst: RealityLimitFallbackOption, src: RealityLimitFallbackSpec): Unit {
    dst.AfterBytes = src.afterBytes
    dst.BytesPerSec = src.bytesPerSec
    dst.BurstBytesPerSec = src.burstBytesPerSec
}

func fillRealityConfig(dst: RealityConfigOption, src: RealityConfigSpec): Unit {
    dst.Dest = src.dest
    dst.PrivateKey = src.privateKey
    dst.ShortId = src.shortId
    dst.ServerNames = src.serverNames
    dst.MaxTimeDifference = src.maxTimeDifference
    dst.Proxy = src.proxy
    fillRealityLimit(dst.LimitFallbackUpload, src.limitFallbackUpload)
    fillRealityLimit(dst.LimitFallbackDownload, src.limitFallbackDownload)
}

func fillSimpleObfs(dst: LC.ShadowsocksSimpleObfs, src: ShadowsocksSimpleObfsSpec): Unit {
    dst.Enable = src.enable
    dst.Mode = src.mode
}

func fillShadowTLS(dst: LC.ShadowTLS, src: ShadowTLSSpec): Unit {
    dst.Enable = src.enable
    dst.Version = src.version
    dst.Password = src.password
    for (u in src.users) {
        let su = LC.ShadowTLSUser()
        su.Name = u.name
        su.Password = u.password
        dst.Users.add(su)
    }
    dst.Handshake.Dest = src.handshake.dest
    dst.Handshake.Proxy = src.handshake.proxy
    for ((host, hs) in src.handshakeForServerName) {
        let opt = LC.ShadowTLSHandshakeOptions()
        opt.Dest = hs.dest
        opt.Proxy = hs.proxy
        dst.HandshakeForServerName.add(host, opt)
    }
    dst.StrictMode = src.strictMode
    dst.WildcardSNI = src.wildcardSni
}

// ParseListenerSpec：强类型 ListenerSpec → InboundListener（覆盖全部 15 类协议）。
public func ParseListenerSpec(spec: ListenerSpec): constant.InboundListener {
    if (spec.listenerType == "") {
        throw Exception("missing type")
    }

    match (spec.listenerType) {
        case "socks" =>
            let o = SocksOption()
            fillBaseOption(o.Base, spec)
            fillAuthUsers(o.Users, spec.authUsers)
            o.UDP = if (spec.hasUdp) { spec.udp } else { true }
            fillRealityConfig(o.RealityConfig, spec.realityConfig)
            return NewSocks(o)
        case "http" =>
            let o = HTTPOption()
            fillBaseOption(o.Base, spec)
            fillAuthUsers(o.Users, spec.authUsers)
            fillRealityConfig(o.RealityConfig, spec.realityConfig)
            return NewHTTP(o)
        case "mixed" =>
            let o = MixedOption()
            fillBaseOption(o.Base, spec)
            fillAuthUsers(o.Users, spec.authUsers)
            o.UDP = if (spec.hasUdp) { spec.udp } else { true }
            fillRealityConfig(o.RealityConfig, spec.realityConfig)
            return NewMixed(o)
        case "tunnel" =>
            let o = TunnelOption()
            fillBaseOption(o.Base, spec)
            o.Network = spec.network
            o.Target = spec.target
            return NewTunnel(o)
        case "trojan" =>
            let o = TrojanOption()
            fillBaseOption(o.Base, spec)
            for (u in spec.typedUsers) {
                let tu = TrojanUserOption()
                tu.Username = u.username
                tu.Password = u.password
                o.Users.add(tu)
            }
            o.WsPath = spec.wsPath
            o.GrpcServiceName = spec.grpcServiceName
            o.SSOption.Enabled = spec.ssOption.enabled
            o.SSOption.Method = spec.ssOption.method
            o.SSOption.Password = spec.ssOption.password
            o.Certificate = spec.certificate
            o.PrivateKey = spec.privateKey
            o.AllowInsecure = spec.allowInsecure
            fillRealityConfig(o.RealityConfig, spec.realityConfig)
            fillShadowTLS(o.ShadowTLS, spec.shadowTls)
            return NewTrojan(o)
        case "vless" =>
            let o = VlessOption()
            fillBaseOption(o.Base, spec)
            for (u in spec.typedUsers) {
                let vu = VlessUserOption()
                vu.Username = u.username
                vu.UUID = u.uuid
                vu.Flow = u.flow
                o.Users.add(vu)
            }
            o.WsPath = spec.wsPath
            o.GrpcServiceName = spec.grpcServiceName
            o.Certificate = spec.certificate
            o.PrivateKey = spec.privateKey
            o.AllowInsecure = spec.allowInsecure
            fillRealityConfig(o.RealityConfig, spec.realityConfig)
            fillShadowTLS(o.ShadowTLS, spec.shadowTls)
            return NewVless(o)
        case "vmess" =>
            let o = VmessOption()
            fillBaseOption(o.Base, spec)
            for (u in spec.typedUsers) {
                let vu = VmessUserOption()
                vu.Username = u.username
                vu.UUID = u.uuid
                vu.AlterID = u.alterId
                o.Users.add(vu)
            }
            o.WsPath = spec.wsPath
            o.GrpcServiceName = spec.grpcServiceName
            o.Certificate = spec.certificate
            o.PrivateKey = spec.privateKey
            fillRealityConfig(o.RealityConfig, spec.realityConfig)
            fillShadowTLS(o.ShadowTLS, spec.shadowTls)
            return NewVmess(o)
        case "shadowsocks" =>
            let o = ShadowsocksOption()
            fillBaseOption(o.Base, spec)
            o.Password = spec.password
            o.Users = spec.userMap
            o.Cipher = spec.cipher
            o.UDP = spec.udp
            fillSimpleObfs(o.SimpleObfs, spec.simpleObfs)
            fillShadowTLS(o.ShadowTLS, spec.shadowTls)
            return NewShadowsocks(o)
        case "anytls" =>
            let o = AnyTLSOption()
            fillBaseOption(o.Base, spec)
            o.Users = spec.userMap
            o.Certificate = spec.certificate
            o.PrivateKey = spec.privateKey
            o.AllowInsecure = spec.allowInsecure
            o.PaddingScheme = spec.paddingScheme
            fillShadowTLS(o.ShadowTLS, spec.shadowTls)
            return NewAnyTLS(o)
        case "snell" =>
            let o = SnellOption()
            fillBaseOption(o.Base, spec)
            o.Psk = spec.psk
            o.Version = spec.version
            o.Mode = spec.mode
            o.UDP = spec.udp
            o.ObfsOpts.Mode = spec.obfs.mode
            o.ObfsOpts.Host = spec.obfs.host
            fillShadowTLS(o.ShadowTLS, spec.shadowTls)
            return NewSnell(o)
        case "hysteria2" =>
            let o = Hysteria2Option()
            fillBaseOption(o.Base, spec)
            o.Users = spec.userMap
            o.Obfs = spec.obfsName
            o.ObfsPassword = spec.obfsPassword
            o.ObfsMinPacketSize = spec.obfsMinPacketSize
            o.ObfsMaxPacketSize = spec.obfsMaxPacketSize
            o.Certificate = spec.certificate
            o.PrivateKey = spec.privateKey
            o.ClientAuthType = spec.clientAuthType
            o.ClientAuthCert = spec.clientAuthCert
            o.MaxIdleTime = spec.maxIdleTime
            o.ALPN = spec.alpn
            o.Up = spec.up
            o.Down = spec.down
            o.IgnoreClientBandwidth = spec.ignoreClientBandwidth
            o.Masquerade = spec.masquerade
            o.CWND = spec.cwnd
            o.BBRProfile = spec.bbrProfile
            o.UdpMTU = spec.udpMtu
            return NewHysteria2(o)
        case "tuic" =>
            let o = TuicOption()
            fillBaseOption(o.Base, spec)
            o.Token = spec.token
            o.Users = spec.userMap
            o.Certificate = spec.certificate
            o.PrivateKey = spec.privateKey
            o.ClientAuthType = spec.clientAuthType
            o.ClientAuthCert = spec.clientAuthCert
            o.CongestionController = spec.congestionController
            o.MaxIdleTime = spec.maxIdleTime
            o.AuthenticationTimeout = spec.authenticationTimeout
            o.ALPN = spec.alpn
            o.MaxUdpRelayPacketSize = spec.maxUdpRelayPacketSize
            o.CWND = spec.cwnd
            o.BBRProfile = spec.bbrProfile
            return NewTuic(o)
        case "trusttunnel" =>
            let o = TrustTunnelOption()
            fillBaseOption(o.Base, spec)
            for (u in spec.typedUsers) {
                let tu = TrustTunnelUser()
                tu.Username = u.username
                tu.Password = u.password
                o.Users.add(tu)
            }
            o.Certificate = spec.certificate
            o.PrivateKey = spec.privateKey
            o.ClientAuthType = spec.clientAuthType
            o.ClientAuthCert = spec.clientAuthCert
            o.ALPN = spec.alpn
            return NewTrustTunnel(o)
        case "redir" =>
            let o = RedirOption()
            fillBaseOption(o.Base, spec)
            return NewRedir(o)
        case "tproxy" =>
            let o = TproxyOption()
            fillBaseOption(o.Base, spec)
            return NewTproxy(o)
        case _ =>
            throw Exception("unsupport proxy type: ${spec.listenerType}")
    }
}
