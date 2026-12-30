package raana_clash

import std.collection.{ArrayList, HashMap}
import std.fs
import mutsumi_base.common.crypto.SHA256
import mutsumi_contract.{
    AuthUserSpec,
    ListenerSpec,
    ListenerUserSpec,
    OverrideProxyNameSpec,
    ProxyGroupSpec,
    ProxyProviderSpec,
    ProxySpec,
    RealityConfigSpec,
    RuleProviderSpec,
    ShadowTLSHandshakeSpec,
    ShadowTLSSpec,
    ShadowTLSUserSpec,
    ShadowsocksSimpleObfsSpec,
    XhttpHeaderSpec
}
import mutsumi_schema.common.json

public let IR_SNAPSHOT_SCHEMA_VERSION: Int64 = 3

public func computeConfigSha256(buf: Array<Byte>): String {
    let h = SHA256()
    h.write(buf)
    let digest = h.finish()
    let hex = "0123456789abcdef".toArray()
    let out = Array<Byte>(digest.size * 2, repeat: 0)
    var i: Int64 = 0
    while (i < digest.size) {
        let b = digest[i]
        out[i * 2] = hex[Int64((b >> 4) & 0x0f)]
        out[i * 2 + 1] = hex[Int64(b & 0x0f)]
        i += 1
    }
    return String.fromUtf8(out)
}

func appendJsonStr(sb: StringBuilder, s: String): Unit {
    sb.append("\"")
    sb.append(jsonEscape(s))
    sb.append("\"")
}

func appendJsonStrList(sb: StringBuilder, list: ArrayList<String>): Unit {
    sb.append("[")
    var i: Int64 = 0
    for (s in list) {
        if (i > 0) { sb.append(",") }
        appendJsonStr(sb, s)
        i += 1
    }
    sb.append("]")
}

func appendJsonStrMap(sb: StringBuilder, m: HashMap<String, String>): Unit {
    sb.append("{")
    var i: Int64 = 0
    for ((k, v) in m) {
        if (i > 0) { sb.append(",") }
        appendJsonStr(sb, k)
        sb.append(":")
        appendJsonStr(sb, v)
        i += 1
    }
    sb.append("}")
}

func appendProxySpecJson(sb: StringBuilder, p: ProxySpec): Unit {
    sb.append("{")
    sb.append("\"name\":"); appendJsonStr(sb, p.name)
    sb.append(",\"type\":"); appendJsonStr(sb, p.proxyType)
    sb.append(",\"server\":"); appendJsonStr(sb, p.server)
    sb.append(",\"port\":${p.port},\"has_port\":${p.hasPort}")
    sb.append(",\"uuid\":"); appendJsonStr(sb, p.uuid)
    sb.append(",\"username\":"); appendJsonStr(sb, p.username)
    sb.append(",\"password\":"); appendJsonStr(sb, p.password)
    sb.append(",\"cipher\":"); appendJsonStr(sb, p.cipher)
    sb.append(",\"alter_id\":${p.alterId}")
    sb.append(",\"flow\":"); appendJsonStr(sb, p.flow)
    sb.append(",\"encryption\":"); appendJsonStr(sb, p.encryption)
    sb.append(",\"network\":"); appendJsonStr(sb, p.network)
    sb.append(",\"udp\":${p.udp},\"has_udp\":${p.hasUdp}")
    sb.append(",\"packet_addr\":${p.packetAddr},\"xudp\":${p.xudp}")
    sb.append(",\"packet_encoding\":"); appendJsonStr(sb, p.packetEncoding)
    sb.append(",\"plugin\":"); appendJsonStr(sb, p.plugin)
    sb.append(",\"udp_over_tcp\":${p.udpOverTcp}")
    // dialer
    sb.append(",\"dialer\":{\"tfo\":${p.dialer.tfo},\"mptcp\":${p.dialer.mptcp},\"iface\":")
    appendJsonStr(sb, p.dialer.interfaceName)
    sb.append(",\"mark\":${p.dialer.routingMark},\"ip_ver\":")
    appendJsonStr(sb, p.dialer.ipVersion)
    sb.append(",\"dp\":")
    appendJsonStr(sb, p.dialer.dialerProxy)
    sb.append("}")
    // tls + reality
    sb.append(",\"tls\":{\"en\":${p.tls.enabled},\"sni\":")
    appendJsonStr(sb, p.tls.sni)
    sb.append(",\"alpn\":"); appendJsonStrList(sb, p.tls.alpn)
    sb.append(",\"skip\":${p.tls.skipCertVerify},\"ncv\":")
    appendJsonStr(sb, p.tls.nameCertVerify)
    sb.append(",\"fp\":"); appendJsonStr(sb, p.tls.fingerprint)
    sb.append(",\"cert\":"); appendJsonStr(sb, p.tls.certificate)
    sb.append(",\"key\":"); appendJsonStr(sb, p.tls.privateKey)
    sb.append(",\"cfp\":"); appendJsonStr(sb, p.tls.clientFingerprint)
    sb.append(",\"reality\":{\"p\":${p.tls.reality.present},\"pk\":")
    appendJsonStr(sb, p.tls.reality.publicKey)
    sb.append(",\"sid\":"); appendJsonStr(sb, p.tls.reality.shortId)
    sb.append(",\"mlkem\":${p.tls.reality.supportX25519MLKEM768}}}")
    // ws / grpc / h2 / smux
    if (p.ws.present) {
        sb.append(",\"ws\":{\"path\":"); appendJsonStr(sb, p.ws.path)
        sb.append(",\"headers\":"); appendJsonStrMap(sb, p.ws.headers)
        sb.append(",\"med\":${p.ws.maxEarlyData},\"edhn\":")
        appendJsonStr(sb, p.ws.earlyDataHeaderName)
        sb.append(",\"hu\":${p.ws.v2rayHttpUpgrade},\"hufo\":${p.ws.v2rayHttpUpgradeFastOpen}}")
    }
    if (p.grpc.present) {
        sb.append(",\"grpc\":{\"sn\":"); appendJsonStr(sb, p.grpc.grpcServiceName)
        sb.append(",\"ua\":"); appendJsonStr(sb, p.grpc.grpcUserAgent)
        sb.append(",\"pi\":${p.grpc.pingInterval},\"mc\":${p.grpc.maxConnections},\"mins\":${p.grpc.minStreams},\"maxs\":${p.grpc.maxStreams}}")
    }
    if (p.h2.present) {
        sb.append(",\"h2\":{\"host\":"); appendJsonStrList(sb, p.h2.host)
        sb.append(",\"path\":"); appendJsonStr(sb, p.h2.path)
        sb.append("}")
    }
    if (p.xhttp.present) {
        sb.append(",\"xhttp\":{\"path\":"); appendJsonStr(sb, p.xhttp.path)
        sb.append(",\"host\":"); appendJsonStr(sb, p.xhttp.host)
        sb.append(",\"mode\":"); appendJsonStr(sb, p.xhttp.mode)
        sb.append(",\"headers\":[")
        var hi: Int64 = 0
        for (hdr in p.xhttp.headers) {
            if (hi > 0) { sb.append(",") }
            sb.append("{\"k\":"); appendJsonStr(sb, hdr.key)
            sb.append(",\"v\":"); appendJsonStr(sb, hdr.value)
            sb.append("}")
            hi += 1
        }
        sb.append("],\"ngh\":${p.xhttp.noGrpcHeader},\"nsh\":${p.xhttp.noSseHeader}")
        sb.append(",\"xpb\":"); appendJsonStr(sb, p.xhttp.xPaddingBytes)
        sb.append(",\"mep\":${p.xhttp.scMaxEachPostBytes},\"mpi\":${p.xhttp.scMinPostsIntervalMs},\"mbp\":${p.xhttp.scMaxBufferedPosts},\"hds\":${p.xhttp.hasDownloadSettings}}")
    }
    if (p.smux.present) {
        sb.append(",\"smux\":{\"en\":${p.smux.enabled},\"proto\":")
        appendJsonStr(sb, p.smux.protocol)
        sb.append(",\"mc\":${p.smux.maxConnections},\"mins\":${p.smux.minStreams},\"maxs\":${p.smux.maxStreams},\"pad\":${p.smux.padding},\"stat\":${p.smux.statistic},\"tcp\":${p.smux.onlyTcp},\"brutal\":{\"en\":${p.smux.brutal.enabled},\"up\":")
        appendJsonStr(sb, p.smux.brutal.up)
        sb.append(",\"down\":"); appendJsonStr(sb, p.smux.brutal.down)
        sb.append("}}")
    }
    if (let Some(hm) <- p.httpHeaders) {
        sb.append(",\"http_headers\":"); appendJsonStrMap(sb, hm)
    }
    if (p.proxyType == "rematch") {
        sb.append(",\"rematch\":{\"rn\":")
        match (p.rematch.targetRematchName) {
            case Some(v) => appendJsonStr(sb, v)
            case None => sb.append("null")
        }
        sb.append(",\"sr\":")
        match (p.rematch.targetSubRule) {
            case Some(v) => appendJsonStr(sb, v)
            case None => sb.append("null")
        }
        sb.append("}")
    } else if (p.proxyType == "ss" && p.plugin != "") {
        sb.append(",\"ss_plugin\":{\"mode\":"); appendJsonStr(sb, p.ssPlugin.mode)
        sb.append(",\"host\":"); appendJsonStr(sb, p.ssPlugin.host)
        sb.append(",\"path\":"); appendJsonStr(sb, p.ssPlugin.path)
        sb.append(",\"tls\":${p.ssPlugin.tls},\"skip\":${p.ssPlugin.skipCertVerify},\"ncv\":")
        appendJsonStr(sb, p.ssPlugin.nameCertVerify)
        sb.append(",\"cert\":"); appendJsonStr(sb, p.ssPlugin.certificate)
        sb.append(",\"key\":"); appendJsonStr(sb, p.ssPlugin.privateKey)
        sb.append(",\"fp\":"); appendJsonStr(sb, p.ssPlugin.fingerprint)
        sb.append(",\"mux\":${p.ssPlugin.mux},\"headers\":")
        appendJsonStrMap(sb, p.ssPlugin.headers)
        sb.append(",\"hu\":${p.ssPlugin.v2rayHttpUpgrade},\"hufo\":${p.ssPlugin.v2rayHttpUpgradeFastOpen},\"pw\":")
        appendJsonStr(sb, p.ssPlugin.password)
        sb.append(",\"ver\":${p.ssPlugin.version},\"alpn\":")
        appendJsonStrList(sb, p.ssPlugin.alpn)
        sb.append("}")
    } else if (p.proxyType == "trojan" && p.trojanSs.enabled) {
        sb.append(",\"trojan_ss\":{\"en\":${p.trojanSs.enabled},\"m\":")
        appendJsonStr(sb, p.trojanSs.method)
        sb.append(",\"pw\":"); appendJsonStr(sb, p.trojanSs.password)
        sb.append("}")
    } else if (p.proxyType == "hysteria2" || p.proxyType == "hy2") {
        sb.append(",\"hy2\":{\"ports\":"); appendJsonStr(sb, p.hysteria2.ports)
        sb.append(",\"hop\":"); appendJsonStr(sb, p.hysteria2.hopInterval)
        sb.append(",\"obfs\":"); appendJsonStr(sb, p.hysteria2.obfs)
        sb.append(",\"opw\":"); appendJsonStr(sb, p.hysteria2.obfsPassword)
        sb.append(",\"min\":${p.hysteria2.obfsMinPacketSize},\"max\":${p.hysteria2.obfsMaxPacketSize},\"up\":")
        appendJsonStr(sb, p.hysteria2.up)
        sb.append(",\"down\":"); appendJsonStr(sb, p.hysteria2.down)
        sb.append("}")
    } else if (p.proxyType == "tuic") {
        sb.append(",\"tuic\":{\"urm\":"); appendJsonStr(sb, p.tuic.udpRelayMode)
        sb.append(",\"hb\":${p.tuic.heartbeatInterval},\"rt\":${p.tuic.requestTimeout},\"max\":${p.tuic.maxUdpRelayPacketSize}}")
    } else if (p.proxyType == "shadowsocksr" || p.proxyType == "ssr") {
        sb.append(",\"ssr\":{\"obfs\":"); appendJsonStr(sb, p.ssr.obfs)
        sb.append(",\"op\":"); appendJsonStr(sb, p.ssr.obfsParam)
        sb.append(",\"proto\":"); appendJsonStr(sb, p.ssr.protocol)
        sb.append(",\"pp\":"); appendJsonStr(sb, p.ssr.protocolParam)
        sb.append("}")
    } else if (p.proxyType == "snell") {
        sb.append(",\"snell\":{\"psk\":"); appendJsonStr(sb, p.snell.psk)
        sb.append(",\"uk\":"); appendJsonStr(sb, p.snell.userKey)
        sb.append(",\"ver\":${p.snell.version},\"reuse\":${p.snell.reuse},\"mode\":")
        appendJsonStr(sb, p.snell.mode)
        sb.append(",\"om\":"); appendJsonStr(sb, p.snell.obfs.mode)
        sb.append(",\"oh\":"); appendJsonStr(sb, p.snell.obfs.host)
        sb.append("}")
    } else if (p.proxyType == "ssh") {
        sb.append(",\"ssh\":{\"pk\":"); appendJsonStr(sb, p.ssh.privateKey)
        sb.append(",\"pp\":"); appendJsonStr(sb, p.ssh.privateKeyPassphrase)
        sb.append(",\"hk\":"); appendJsonStrList(sb, p.ssh.hostKey)
        sb.append(",\"hka\":"); appendJsonStrList(sb, p.ssh.hostKeyAlgorithms)
        sb.append("}")
    } else if (p.proxyType == "anytls") {
        sb.append(",\"anytls\":{\"cm\":"); appendJsonStr(sb, p.anyTls.clientMetadata)
        sb.append(",\"dr\":${p.anyTls.disableReuse},\"ci\":${p.anyTls.idleSessionCheckInterval},\"to\":${p.anyTls.idleSessionTimeout},\"min\":${p.anyTls.minIdleSession}}")
    } else if (p.proxyType == "trusttunnel") {
        sb.append(",\"tt\":{\"mc\":${p.trustTunnel.maxConnections},\"mins\":${p.trustTunnel.minStreams},\"maxs\":${p.trustTunnel.maxStreams}}")
    } else if (p.proxyType == "gost-relay" || p.proxyType == "gostrelay") {
        sb.append(",\"gr\":{\"fwd\":${p.gostRelay.forward},\"ws\":${p.gostRelay.ws},\"mux\":${p.gostRelay.mux}}")
    }
    sb.append("}")
}

func appendProxyGroupSpecJson(sb: StringBuilder, g: ProxyGroupSpec): Unit {
    sb.append("{\"name\":"); appendJsonStr(sb, g.name)
    sb.append(",\"type\":"); appendJsonStr(sb, g.groupType)
    sb.append(",\"proxies\":"); appendJsonStrList(sb, g.proxies)
    sb.append(",\"use\":"); appendJsonStrList(sb, g.use)
    sb.append(",\"url\":"); appendJsonStr(sb, g.url)
    sb.append(",\"interval\":${g.interval},\"timeout\":${g.timeout},\"mft\":${g.maxFailedTimes}")
    sb.append(",\"ef\":"); appendJsonStr(sb, g.emptyFallback)
    sb.append(",\"lazy\":${g.lazy},\"du\":${g.disableUdp}")
    sb.append(",\"filter\":"); appendJsonStr(sb, g.filter)
    sb.append(",\"exf\":"); appendJsonStr(sb, g.excludeFilter)
    sb.append(",\"ext\":"); appendJsonStr(sb, g.excludeType)
    sb.append(",\"es\":"); appendJsonStr(sb, g.expectedStatus)
    sb.append(",\"ia\":${g.includeAll},\"iap\":${g.includeAllProxies},\"iapr\":${g.includeAllProviders}")
    sb.append(",\"hidden\":${g.hidden},\"icon\":"); appendJsonStr(sb, g.icon)
    sb.append(",\"tol\":${g.tolerance},\"ds\":"); appendJsonStr(sb, g.defaultSelected)
    sb.append(",\"strat\":"); appendJsonStr(sb, g.strategy)
    sb.append(",\"hk\":"); appendJsonStr(sb, g.hashKey)
    sb.append(",\"hrm\":${g.hasRoutingMark},\"hin\":${g.hasInterfaceName},\"hdp\":${g.hasDialerProxy}}")
}

func appendJsonHeaderMap(sb: StringBuilder, hm: HashMap<String, ArrayList<String>>): Unit {
    sb.append("{")
    var i: Int64 = 0
    for ((k, vs) in hm) {
        if (i > 0) { sb.append(",") }
        appendJsonStr(sb, k)
        sb.append(":")
        appendJsonStrList(sb, vs)
        i += 1
    }
    sb.append("}")
}

func appendProxyProviderSpecJson(sb: StringBuilder, p: ProxyProviderSpec): Unit {
    sb.append("{\"name\":"); appendJsonStr(sb, p.name)
    sb.append(",\"type\":"); appendJsonStr(sb, p.providerType)
    sb.append(",\"path\":"); appendJsonStr(sb, p.path)
    sb.append(",\"url\":"); appendJsonStr(sb, p.url)
    sb.append(",\"proxy\":"); appendJsonStr(sb, p.proxy)
    sb.append(",\"interval\":${p.interval}")
    sb.append(",\"filter\":"); appendJsonStr(sb, p.filter)
    sb.append(",\"exf\":"); appendJsonStr(sb, p.excludeFilter)
    sb.append(",\"ext\":"); appendJsonStr(sb, p.excludeType)
    sb.append(",\"dp\":"); appendJsonStr(sb, p.dialerProxy)
    sb.append(",\"sl\":${p.sizeLimit}")
    sb.append(",\"age\":"); appendJsonStr(sb, p.ageSecretKey)
    sb.append(",\"oe\":${p.hasOverrideExpr}")
    sb.append(",\"hc\":{\"en\":${p.healthCheck.enable},\"url\":")
    appendJsonStr(sb, p.healthCheck.url)
    sb.append(",\"iv\":${p.healthCheck.interval},\"to\":${p.healthCheck.timeout},\"lazy\":${p.healthCheck.lazy},\"es\":")
    appendJsonStr(sb, p.healthCheck.expectedStatus)
    sb.append("},\"ov\":{")
    var first = true
    func sep(): Unit { if (!first) { sb.append(",") }; first = false }
    if (let Some(v) <- p.overrideSpec.tfo) { sep(); sb.append("\"tfo\":${v}") }
    if (let Some(v) <- p.overrideSpec.mptcp) { sep(); sb.append("\"mptcp\":${v}") }
    if (let Some(v) <- p.overrideSpec.udp) { sep(); sb.append("\"udp\":${v}") }
    if (let Some(v) <- p.overrideSpec.udpOverTcp) { sep(); sb.append("\"uot\":${v}") }
    if (let Some(v) <- p.overrideSpec.up) { sep(); sb.append("\"up\":"); appendJsonStr(sb, v) }
    if (let Some(v) <- p.overrideSpec.down) { sep(); sb.append("\"down\":"); appendJsonStr(sb, v) }
    if (let Some(v) <- p.overrideSpec.dialerProxy) { sep(); sb.append("\"dp\":"); appendJsonStr(sb, v) }
    if (let Some(v) <- p.overrideSpec.skipCertVerify) { sep(); sb.append("\"skip\":${v}") }
    if (let Some(v) <- p.overrideSpec.nameCertVerify) { sep(); sb.append("\"ncv\":"); appendJsonStr(sb, v) }
    if (let Some(v) <- p.overrideSpec.interfaceName) { sep(); sb.append("\"iface\":"); appendJsonStr(sb, v) }
    if (let Some(v) <- p.overrideSpec.routingMark) { sep(); sb.append("\"mark\":${v}") }
    if (let Some(v) <- p.overrideSpec.ipVersion) { sep(); sb.append("\"ipv\":"); appendJsonStr(sb, v) }
    if (let Some(v) <- p.overrideSpec.additionalPrefix) { sep(); sb.append("\"ap\":"); appendJsonStr(sb, v) }
    if (let Some(v) <- p.overrideSpec.additionalSuffix) { sep(); sb.append("\"as\":"); appendJsonStr(sb, v) }
    if (p.overrideSpec.proxyName.size > 0) {
        sep()
        sb.append("\"pn\":[")
        var pi: Int64 = 0
        for (pn in p.overrideSpec.proxyName) {
            if (pi > 0) { sb.append(",") }
            sb.append("{\"p\":"); appendJsonStr(sb, pn.pattern)
            sb.append(",\"t\":"); appendJsonStr(sb, pn.target)
            sb.append("}")
            pi += 1
        }
        sb.append("]")
    }
    sb.append("},\"header\":"); appendJsonHeaderMap(sb, p.header)
    sb.append(",\"payload\":[")
    var k: Int64 = 0
    for (px in p.payload) {
        if (k > 0) { sb.append(",") }
        appendProxySpecJson(sb, px)
        k += 1
    }
    sb.append("]}")
}

func appendRuleProviderSpecJson(sb: StringBuilder, r: RuleProviderSpec): Unit {
    sb.append("{\"name\":"); appendJsonStr(sb, r.name)
    sb.append(",\"type\":"); appendJsonStr(sb, r.providerType)
    sb.append(",\"beh\":"); appendJsonStr(sb, r.behavior)
    sb.append(",\"path\":"); appendJsonStr(sb, r.path)
    sb.append(",\"url\":"); appendJsonStr(sb, r.url)
    sb.append(",\"proxy\":"); appendJsonStr(sb, r.proxy)
    sb.append(",\"fmt\":"); appendJsonStr(sb, r.format)
    sb.append(",\"iv\":${r.interval},\"sl\":${r.sizeLimit}")
    sb.append(",\"payload\":"); appendJsonStrList(sb, r.payload)
    sb.append(",\"header\":"); appendJsonHeaderMap(sb, r.header)
    sb.append("}")
}

func appendShadowTLSJson(sb: StringBuilder, s: ShadowTLSSpec): Unit {
    sb.append("{\"en\":${s.enable},\"ver\":${s.version},\"pw\":")
    appendJsonStr(sb, s.password)
    sb.append(",\"sm\":${s.strictMode},\"wsni\":")
    appendJsonStr(sb, s.wildcardSni)
    sb.append(",\"users\":[")
    var i: Int64 = 0
    for (u in s.users) {
        if (i > 0) { sb.append(",") }
        sb.append("{\"n\":"); appendJsonStr(sb, u.name)
        sb.append(",\"pw\":"); appendJsonStr(sb, u.password)
        sb.append("}")
        i += 1
    }
    sb.append("],\"hs\":{\"d\":"); appendJsonStr(sb, s.handshake.dest)
    sb.append(",\"p\":"); appendJsonStr(sb, s.handshake.proxy)
    sb.append("},\"hfsn\":{")
    i = 0
    for ((host, hs) in s.handshakeForServerName) {
        if (i > 0) { sb.append(",") }
        appendJsonStr(sb, host)
        sb.append(":{\"d\":"); appendJsonStr(sb, hs.dest)
        sb.append(",\"p\":"); appendJsonStr(sb, hs.proxy)
        sb.append("}")
        i += 1
    }
    sb.append("}}")
}

func appendRealityConfigJson(sb: StringBuilder, r: RealityConfigSpec): Unit {
    sb.append("{\"d\":"); appendJsonStr(sb, r.dest)
    sb.append(",\"pk\":"); appendJsonStr(sb, r.privateKey)
    sb.append(",\"sid\":"); appendJsonStrList(sb, r.shortId)
    sb.append(",\"sn\":"); appendJsonStrList(sb, r.serverNames)
    sb.append(",\"mtd\":${r.maxTimeDifference},\"p\":")
    appendJsonStr(sb, r.proxy)
    sb.append(",\"lfu\":{\"a\":${r.limitFallbackUpload.afterBytes},\"b\":${r.limitFallbackUpload.bytesPerSec},\"bu\":${r.limitFallbackUpload.burstBytesPerSec}}")
    sb.append(",\"lfd\":{\"a\":${r.limitFallbackDownload.afterBytes},\"b\":${r.limitFallbackDownload.bytesPerSec},\"bu\":${r.limitFallbackDownload.burstBytesPerSec}}}")
}

func appendListenerSpecJson(sb: StringBuilder, l: ListenerSpec): Unit {
    sb.append("{\"type\":"); appendJsonStr(sb, l.listenerType)
    sb.append(",\"name\":"); appendJsonStr(sb, l.name)
    sb.append(",\"listen\":"); appendJsonStr(sb, l.listen)
    sb.append(",\"port\":"); appendJsonStr(sb, l.port)
    sb.append(",\"rule\":"); appendJsonStr(sb, l.rule)
    sb.append(",\"proxy\":"); appendJsonStr(sb, l.proxy)
    sb.append(",\"mark\":${l.routingMark},\"udp\":${l.udp},\"hudp\":${l.hasUdp}")
    sb.append(",\"au\":[")
    var i: Int64 = 0
    for (u in l.authUsers) {
        if (i > 0) { sb.append(",") }
        sb.append("{\"u\":"); appendJsonStr(sb, u.username)
        sb.append(",\"pw\":"); appendJsonStr(sb, u.password)
        sb.append("}")
        i += 1
    }
    sb.append("],\"tu\":[")
    i = 0
    for (u in l.typedUsers) {
        if (i > 0) { sb.append(",") }
        sb.append("{\"u\":"); appendJsonStr(sb, u.username)
        sb.append(",\"pw\":"); appendJsonStr(sb, u.password)
        sb.append(",\"id\":"); appendJsonStr(sb, u.uuid)
        sb.append(",\"fl\":"); appendJsonStr(sb, u.flow)
        sb.append(",\"aid\":${u.alterId}}")
        i += 1
    }
    sb.append("],\"um\":"); appendJsonStrMap(sb, l.userMap)
    sb.append(",\"cert\":"); appendJsonStr(sb, l.certificate)
    sb.append(",\"key\":"); appendJsonStr(sb, l.privateKey)
    sb.append(",\"ai\":${l.allowInsecure},\"cat\":")
    appendJsonStr(sb, l.clientAuthType)
    sb.append(",\"cac\":"); appendJsonStr(sb, l.clientAuthCert)
    sb.append(",\"alpn\":"); appendJsonStrList(sb, l.alpn)
    sb.append(",\"rc\":"); appendRealityConfigJson(sb, l.realityConfig)
    sb.append(",\"stls\":"); appendShadowTLSJson(sb, l.shadowTls)
    sb.append(",\"wp\":"); appendJsonStr(sb, l.wsPath)
    sb.append(",\"gsn\":"); appendJsonStr(sb, l.grpcServiceName)
    sb.append(",\"net\":"); appendJsonStrList(sb, l.network)
    sb.append(",\"tgt\":"); appendJsonStr(sb, l.target)
    sb.append(",\"sso\":{\"en\":${l.ssOption.enabled},\"m\":")
    appendJsonStr(sb, l.ssOption.method)
    sb.append(",\"pw\":"); appendJsonStr(sb, l.ssOption.password)
    sb.append("},\"pw\":"); appendJsonStr(sb, l.password)
    sb.append(",\"ci\":"); appendJsonStr(sb, l.cipher)
    sb.append(",\"so\":{\"en\":${l.simpleObfs.enable},\"m\":")
    appendJsonStr(sb, l.simpleObfs.mode)
    sb.append("},\"ps\":"); appendJsonStr(sb, l.paddingScheme)
    sb.append(",\"psk\":"); appendJsonStr(sb, l.psk)
    sb.append(",\"ver\":${l.version},\"mode\":"); appendJsonStr(sb, l.mode)
    sb.append(",\"obf\":{\"m\":"); appendJsonStr(sb, l.obfs.mode)
    sb.append(",\"h\":"); appendJsonStr(sb, l.obfs.host)
    sb.append("},\"tok\":"); appendJsonStrList(sb, l.token)
    sb.append(",\"cc\":"); appendJsonStr(sb, l.congestionController)
    sb.append(",\"mit\":${l.maxIdleTime},\"at\":${l.authenticationTimeout},\"mur\":${l.maxUdpRelayPacketSize},\"cwnd\":${l.cwnd},\"bbr\":")
    appendJsonStr(sb, l.bbrProfile)
    sb.append(",\"on\":"); appendJsonStr(sb, l.obfsName)
    sb.append(",\"opw\":"); appendJsonStr(sb, l.obfsPassword)
    sb.append(",\"omin\":${l.obfsMinPacketSize},\"omax\":${l.obfsMaxPacketSize},\"up\":")
    appendJsonStr(sb, l.up)
    sb.append(",\"dn\":"); appendJsonStr(sb, l.down)
    sb.append(",\"icb\":${l.ignoreClientBandwidth},\"masq\":")
    appendJsonStr(sb, l.masquerade)
    sb.append(",\"umtu\":${l.udpMtu}}")
}

public func serializeClashConfigIR(cfg: ClashConfigIR, sourceSha256: String, report: TranslationReport): String {
    let sb = StringBuilder()
    sb.append("{\"schema_version\":${IR_SNAPSHOT_SCHEMA_VERSION}")
    sb.append(",\"source_sha256\":"); appendJsonStr(sb, sourceSha256)
    sb.append(",\"general\":{")
    sb.append("\"port\":${cfg.Port},\"socks_port\":${cfg.SocksPort},\"redir_port\":${cfg.RedirPort}")
    sb.append(",\"tproxy_port\":${cfg.TProxyPort},\"mixed_port\":${cfg.MixedPort}")
    sb.append(",\"ss_cfg\":"); appendJsonStr(sb, cfg.ShadowSocksConfig)
    sb.append(",\"vm_cfg\":"); appendJsonStr(sb, cfg.VmessConfig)
    sb.append(",\"allow_lan\":${cfg.AllowLan},\"bind_address\":"); appendJsonStr(sb, cfg.BindAddress)
    sb.append(",\"mode\":"); appendJsonStr(sb, cfg.Mode)
    sb.append(",\"log_level\":"); appendJsonStr(sb, cfg.LogLevel)
    sb.append(",\"ipv6\":${cfg.IPv6},\"unified_delay\":${cfg.UnifiedDelay},\"tcp_concurrent\":${cfg.TCPConcurrent}")
    sb.append(",\"find_process_mode\":"); appendJsonStr(sb, cfg.FindProcessMode)
    sb.append(",\"ext_ctrl\":"); appendJsonStr(sb, cfg.ExternalController)
    sb.append(",\"ext_ctrl_tls\":"); appendJsonStr(sb, cfg.ExternalControllerTLS)
    sb.append(",\"ext_ctrl_unix\":"); appendJsonStr(sb, cfg.ExternalControllerUnix)
    sb.append(",\"secret\":"); appendJsonStr(sb, cfg.Secret)
    sb.append(",\"iface\":"); appendJsonStr(sb, cfg.Interface)
    sb.append(",\"mark\":${cfg.RoutingMark}")
    sb.append(",\"geo_mode\":${cfg.GeodataMode},\"global_ua\":"); appendJsonStr(sb, cfg.GlobalUA)
    sb.append("}")
    // DNS
    sb.append(",\"dns\":{\"en\":${cfg.DNS.Enable},\"ipv6\":${cfg.DNS.IPv6},\"to\":${cfg.DNS.IPv6Timeout}")
    sb.append(",\"uh\":${cfg.DNS.UseHosts},\"ush\":${cfg.DNS.UseSystemHosts},\"rr\":${cfg.DNS.RespectRules}")
    sb.append(",\"listen\":"); appendJsonStr(sb, cfg.DNS.Listen)
    sb.append(",\"em\":"); appendJsonStr(sb, cfg.DNS.EnhancedMode)
    sb.append(",\"fir\":"); appendJsonStr(sb, cfg.DNS.FakeIPRange)
    sb.append(",\"fir6\":"); appendJsonStr(sb, cfg.DNS.FakeIPRange6)
    sb.append(",\"dns\":"); appendJsonStrList(sb, cfg.DNS.DefaultNameserver)
    sb.append(",\"ns\":"); appendJsonStrList(sb, cfg.DNS.NameServer)
    sb.append(",\"fb\":"); appendJsonStrList(sb, cfg.DNS.Fallback)
    sb.append(",\"fif\":"); appendJsonStrList(sb, cfg.DNS.FakeIPFilter)
    sb.append("}")
    // Tun
    sb.append(",\"tun\":{\"en\":${cfg.Tun.Enable},\"dev\":"); appendJsonStr(sb, cfg.Tun.Device)
    sb.append(",\"stack\":"); appendJsonStr(sb, cfg.Tun.Stack)
    sb.append(",\"ar\":${cfg.Tun.AutoRoute},\"ad\":${cfg.Tun.AutoRedirect},\"adi\":${cfg.Tun.AutoDetectInterface}")
    sb.append(",\"mtu\":${cfg.Tun.MTU},\"sr\":${cfg.Tun.StrictRoute},\"dh\":")
    appendJsonStrList(sb, cfg.Tun.DNSHijack)
    sb.append("}")
    // Sniffer
    sb.append(",\"sniffer\":{\"en\":${cfg.Sniffer.Enable},\"od\":${cfg.Sniffer.OverrideDest}")
    sb.append(",\"fdm\":${cfg.Sniffer.ForceDnsMapping},\"ppi\":${cfg.Sniffer.ParsePureIp}")
    sb.append(",\"fd\":"); appendJsonStrList(sb, cfg.Sniffer.ForceDomain)
    sb.append(",\"sd\":"); appendJsonStrList(sb, cfg.Sniffer.SkipDomain)
    sb.append("}")
    // Proxies
    sb.append(",\"proxies\":[")
    var i: Int64 = 0
    for (p in cfg.Proxy) {
        if (i > 0) { sb.append(",") }
        appendProxySpecJson(sb, p)
        i += 1
    }
    sb.append("]")
    // Proxy groups
    sb.append(",\"proxy_groups\":[")
    i = 0
    for (g in cfg.ProxyGroup) {
        if (i > 0) { sb.append(",") }
        appendProxyGroupSpecJson(sb, g)
        i += 1
    }
    sb.append("]")
    // Proxy providers
    sb.append(",\"proxy_providers\":{")
    i = 0
    for ((pk, pv) in cfg.ProxyProvider) {
        if (i > 0) { sb.append(",") }
        appendJsonStr(sb, pk)
        sb.append(":")
        appendProxyProviderSpecJson(sb, pv)
        i += 1
    }
    sb.append("}")
    // Rule providers
    sb.append(",\"rule_providers\":{")
    i = 0
    for ((rk, rv) in cfg.RuleProvider) {
        if (i > 0) { sb.append(",") }
        appendJsonStr(sb, rk)
        sb.append(":")
        appendRuleProviderSpecJson(sb, rv)
        i += 1
    }
    sb.append("}")
    // Listeners
    sb.append(",\"listeners\":[")
    i = 0
    for (ls in cfg.Listeners) {
        if (i > 0) { sb.append(",") }
        appendListenerSpecJson(sb, ls)
        i += 1
    }
    sb.append("]")
    // Rules
    sb.append(",\"rules\":"); appendJsonStrList(sb, cfg.Rule)
    // Hosts (string entries)
    sb.append(",\"hosts\":{")
    i = 0
    for ((hk, hv) in cfg.Hosts) {
        if (hv is String) {
            if (i > 0) { sb.append(",") }
            appendJsonStr(sb, hk)
            sb.append(":")
            appendJsonStr(sb, (hv as String).getOrThrow())
            i += 1
        }
    }
    sb.append("}")
    // Report
    sb.append(",\"report\":{\"total\":${report.totalProxies},\"accepted\":${report.acceptedProxies},\"dur\":${report.parseDurationUs},\"skipped\":[")
    i = 0
    for (sp in report.skippedProxies) {
        if (i > 0) { sb.append(",") }
        sb.append("{\"i\":${sp.index},\"l\":${sp.line},\"n\":"); appendJsonStr(sb, sp.name)
        sb.append(",\"t\":"); appendJsonStr(sb, sp.proxyType)
        sb.append(",\"r\":"); appendJsonStr(sb, sp.reason)
        sb.append("}")
        i += 1
    }
    sb.append("],\"pruned\":[")
    i = 0
    for (pg in report.prunedGroups) {
        if (i > 0) { sb.append(",") }
        sb.append("{\"g\":"); appendJsonStr(sb, pg.groupName)
        sb.append(",\"rm\":${pg.removedProxies},\"fb\":${pg.fallbackDirect}}")
        i += 1
    }
    sb.append("],\"warnings\":"); appendJsonStrList(sb, report.warnings)
    sb.append("}}")
    return sb.toString()
}

func jStr(m: HashMap<String, Any>, k: String, def: String): String {
    match (m.get(k)) {
        case Some(v) =>
            if (v is String) { return (v as String).getOrThrow() }
        case None => ()
    }
    return def
}

func jInt(m: HashMap<String, Any>, k: String, def: Int64): Int64 {
    match (m.get(k)) {
        case Some(v) =>
            if (v is Int64) { return (v as Int64).getOrThrow() }
            if (v is Float64) { return Int64((v as Float64).getOrThrow()) }
        case None => ()
    }
    return def
}

func jBool(m: HashMap<String, Any>, k: String, def: Bool): Bool {
    match (m.get(k)) {
        case Some(v) =>
            if (v is Bool) { return (v as Bool).getOrThrow() }
        case None => ()
    }
    return def
}

func jMap(m: HashMap<String, Any>, k: String): Option<HashMap<String, Any>> {
    match (m.get(k)) {
        case Some(v) =>
            if (v is HashMap<String, Any>) { return Some((v as HashMap<String, Any>).getOrThrow()) }
        case None => ()
    }
    return None
}

func jStrList(m: HashMap<String, Any>, k: String): ArrayList<String> {
    let out = ArrayList<String>()
    match (m.get(k)) {
        case Some(v) =>
            if (v is ArrayList<Any>) {
                for (e in (v as ArrayList<Any>).getOrThrow()) {
                    if (e is String) { out.add((e as String).getOrThrow()) }
                }
            }
        case None => ()
    }
    return out
}

func jStrMap(m: HashMap<String, Any>, k: String): HashMap<String, String> {
    let out = HashMap<String, String>()
    if (let Some(sub) <- jMap(m, k)) {
        for ((sk, sv) in sub) {
            if (sv is String) { out.add(sk, (sv as String).getOrThrow()) }
        }
    }
    return out
}

func decodeProxySpecJson(m: HashMap<String, Any>): ProxySpec {
    let p = ProxySpec()
    p.name = jStr(m, "name", "")
    p.proxyType = jStr(m, "type", "")
    p.server = jStr(m, "server", "")
    p.port = jInt(m, "port", 0)
    p.hasPort = jBool(m, "has_port", false)
    p.uuid = jStr(m, "uuid", "")
    p.username = jStr(m, "username", "")
    p.password = jStr(m, "password", "")
    p.cipher = jStr(m, "cipher", "")
    p.alterId = jInt(m, "alter_id", 0)
    p.flow = jStr(m, "flow", "")
    p.encryption = jStr(m, "encryption", "")
    p.network = jStr(m, "network", "")
    p.udp = jBool(m, "udp", false)
    p.hasUdp = jBool(m, "has_udp", false)
    p.packetAddr = jBool(m, "packet_addr", false)
    p.xudp = jBool(m, "xudp", false)
    p.packetEncoding = jStr(m, "packet_encoding", "")
    p.plugin = jStr(m, "plugin", "")
    p.udpOverTcp = jBool(m, "udp_over_tcp", false)
    if (let Some(d) <- jMap(m, "dialer")) {
        p.dialer.tfo = jBool(d, "tfo", false)
        p.dialer.mptcp = jBool(d, "mptcp", false)
        p.dialer.interfaceName = jStr(d, "iface", "")
        p.dialer.routingMark = jInt(d, "mark", 0)
        p.dialer.ipVersion = jStr(d, "ip_ver", "")
        p.dialer.dialerProxy = jStr(d, "dp", "")
    }
    if (let Some(t) <- jMap(m, "tls")) {
        p.tls.enabled = jBool(t, "en", false)
        p.tls.sni = jStr(t, "sni", "")
        p.tls.alpn = jStrList(t, "alpn")
        p.tls.skipCertVerify = jBool(t, "skip", false)
        p.tls.nameCertVerify = jStr(t, "ncv", "")
        p.tls.fingerprint = jStr(t, "fp", "")
        p.tls.certificate = jStr(t, "cert", "")
        p.tls.privateKey = jStr(t, "key", "")
        p.tls.clientFingerprint = jStr(t, "cfp", "")
        if (let Some(r) <- jMap(t, "reality")) {
            p.tls.reality.present = jBool(r, "p", false)
            p.tls.reality.publicKey = jStr(r, "pk", "")
            p.tls.reality.shortId = jStr(r, "sid", "")
            p.tls.reality.supportX25519MLKEM768 = jBool(r, "mlkem", false)
        }
    }
    if (let Some(w) <- jMap(m, "ws")) {
        p.ws.present = true
        p.ws.path = jStr(w, "path", "")
        p.ws.headers = jStrMap(w, "headers")
        p.ws.maxEarlyData = jInt(w, "med", 0)
        p.ws.earlyDataHeaderName = jStr(w, "edhn", "")
        p.ws.v2rayHttpUpgrade = jBool(w, "hu", false)
        p.ws.v2rayHttpUpgradeFastOpen = jBool(w, "hufo", false)
    }
    if (let Some(g) <- jMap(m, "grpc")) {
        p.grpc.present = true
        p.grpc.grpcServiceName = jStr(g, "sn", "")
        p.grpc.grpcUserAgent = jStr(g, "ua", "")
        p.grpc.pingInterval = jInt(g, "pi", 0)
        p.grpc.maxConnections = jInt(g, "mc", 0)
        p.grpc.minStreams = jInt(g, "mins", 0)
        p.grpc.maxStreams = jInt(g, "maxs", 0)
    }
    if (let Some(h) <- jMap(m, "h2")) {
        p.h2.present = true
        p.h2.host = jStrList(h, "host")
        p.h2.path = jStr(h, "path", "")
    }
    if (let Some(x) <- jMap(m, "xhttp")) {
        p.xhttp.present = true
        p.xhttp.path = jStr(x, "path", "/")
        p.xhttp.host = jStr(x, "host", "")
        p.xhttp.mode = jStr(x, "mode", "auto")
        if (let Some(hAny) <- x.get("headers")) {
            if (hAny is ArrayList<Any>) {
                for (item in (hAny as ArrayList<Any>).getOrThrow()) {
                    if (item is HashMap<String, Any>) {
                        let hm = (item as HashMap<String, Any>).getOrThrow()
                        p.xhttp.headers.add(XhttpHeaderSpec(jStr(hm, "k", ""), jStr(hm, "v", "")))
                    }
                }
            }
        }
        p.xhttp.noGrpcHeader = jBool(x, "ngh", false)
        p.xhttp.noSseHeader = jBool(x, "nsh", false)
        p.xhttp.xPaddingBytes = jStr(x, "xpb", "")
        p.xhttp.scMaxEachPostBytes = jInt(x, "mep", 0)
        p.xhttp.scMinPostsIntervalMs = jInt(x, "mpi", 0)
        p.xhttp.scMaxBufferedPosts = jInt(x, "mbp", 0)
        p.xhttp.hasDownloadSettings = jBool(x, "hds", false)
    }
    if (let Some(s) <- jMap(m, "smux")) {
        p.smux.present = true
        p.smux.enabled = jBool(s, "en", false)
        p.smux.protocol = jStr(s, "proto", "")
        p.smux.maxConnections = jInt(s, "mc", 0)
        p.smux.minStreams = jInt(s, "mins", 0)
        p.smux.maxStreams = jInt(s, "maxs", 0)
        p.smux.padding = jBool(s, "pad", false)
        p.smux.statistic = jBool(s, "stat", false)
        p.smux.onlyTcp = jBool(s, "tcp", false)
        if (let Some(b) <- jMap(s, "brutal")) {
            p.smux.brutal.enabled = jBool(b, "en", false)
            p.smux.brutal.up = jStr(b, "up", "")
            p.smux.brutal.down = jStr(b, "down", "")
        }
    }
    if (m.contains("http_headers")) {
        p.httpHeaders = Some(jStrMap(m, "http_headers"))
    }
    if (let Some(rm) <- jMap(m, "rematch")) {
        match (rm.get("rn")) {
            case Some(v) => if (v is String) { p.rematch.targetRematchName = Some((v as String).getOrThrow()) }
            case None => ()
        }
        match (rm.get("sr")) {
            case Some(v) => if (v is String) { p.rematch.targetSubRule = Some((v as String).getOrThrow()) }
            case None => ()
        }
    }
    if (let Some(sp) <- jMap(m, "ss_plugin")) {
        p.ssPlugin.mode = jStr(sp, "mode", "")
        p.ssPlugin.host = jStr(sp, "host", "")
        p.ssPlugin.path = jStr(sp, "path", "")
        p.ssPlugin.tls = jBool(sp, "tls", false)
        p.ssPlugin.skipCertVerify = jBool(sp, "skip", false)
        p.ssPlugin.nameCertVerify = jStr(sp, "ncv", "")
        p.ssPlugin.certificate = jStr(sp, "cert", "")
        p.ssPlugin.privateKey = jStr(sp, "key", "")
        p.ssPlugin.fingerprint = jStr(sp, "fp", "")
        p.ssPlugin.mux = jBool(sp, "mux", true)
        p.ssPlugin.headers = jStrMap(sp, "headers")
        p.ssPlugin.v2rayHttpUpgrade = jBool(sp, "hu", false)
        p.ssPlugin.v2rayHttpUpgradeFastOpen = jBool(sp, "hufo", false)
        p.ssPlugin.password = jStr(sp, "pw", "")
        p.ssPlugin.version = jInt(sp, "ver", 2)
        p.ssPlugin.alpn = jStrList(sp, "alpn")
    }
    if (let Some(ts) <- jMap(m, "trojan_ss")) {
        p.trojanSs.enabled = jBool(ts, "en", false)
        p.trojanSs.method = jStr(ts, "m", "")
        p.trojanSs.password = jStr(ts, "pw", "")
    }
    if (let Some(hy) <- jMap(m, "hy2")) {
        p.hysteria2.ports = jStr(hy, "ports", "")
        p.hysteria2.hopInterval = jStr(hy, "hop", "")
        p.hysteria2.obfs = jStr(hy, "obfs", "")
        p.hysteria2.obfsPassword = jStr(hy, "opw", "")
        p.hysteria2.obfsMinPacketSize = jInt(hy, "min", 512)
        p.hysteria2.obfsMaxPacketSize = jInt(hy, "max", 1200)
        p.hysteria2.up = jStr(hy, "up", "")
        p.hysteria2.down = jStr(hy, "down", "")
    }
    if (let Some(tu) <- jMap(m, "tuic")) {
        p.tuic.udpRelayMode = jStr(tu, "urm", "")
        p.tuic.heartbeatInterval = jInt(tu, "hb", 0)
        p.tuic.requestTimeout = jInt(tu, "rt", 0)
        p.tuic.maxUdpRelayPacketSize = jInt(tu, "max", 0)
    }
    if (let Some(sr) <- jMap(m, "ssr")) {
        p.ssr.obfs = jStr(sr, "obfs", "")
        p.ssr.obfsParam = jStr(sr, "op", "")
        p.ssr.protocol = jStr(sr, "proto", "")
        p.ssr.protocolParam = jStr(sr, "pp", "")
    }
    if (let Some(sn) <- jMap(m, "snell")) {
        p.snell.psk = jStr(sn, "psk", "")
        p.snell.userKey = jStr(sn, "uk", "")
        p.snell.version = jInt(sn, "ver", 0)
        p.snell.reuse = jBool(sn, "reuse", false)
        p.snell.mode = jStr(sn, "mode", "")
        p.snell.obfs.mode = jStr(sn, "om", "")
        p.snell.obfs.host = jStr(sn, "oh", "")
    }
    if (let Some(sh) <- jMap(m, "ssh")) {
        p.ssh.privateKey = jStr(sh, "pk", "")
        p.ssh.privateKeyPassphrase = jStr(sh, "pp", "")
        p.ssh.hostKey = jStrList(sh, "hk")
        p.ssh.hostKeyAlgorithms = jStrList(sh, "hka")
    }
    if (let Some(at) <- jMap(m, "anytls")) {
        p.anyTls.clientMetadata = jStr(at, "cm", "")
        p.anyTls.disableReuse = jBool(at, "dr", false)
        p.anyTls.idleSessionCheckInterval = jInt(at, "ci", 30)
        p.anyTls.idleSessionTimeout = jInt(at, "to", 30)
        p.anyTls.minIdleSession = jInt(at, "min", 0)
    }
    if (let Some(tt) <- jMap(m, "tt")) {
        p.trustTunnel.maxConnections = jInt(tt, "mc", 0)
        p.trustTunnel.minStreams = jInt(tt, "mins", 0)
        p.trustTunnel.maxStreams = jInt(tt, "maxs", 0)
    }
    if (let Some(gr) <- jMap(m, "gr")) {
        p.gostRelay.forward = jBool(gr, "fwd", false)
        p.gostRelay.ws = jBool(gr, "ws", false)
        p.gostRelay.mux = jBool(gr, "mux", false)
    }
    return p
}

func decodeProxyGroupSpecJson(m: HashMap<String, Any>): ProxyGroupSpec {
    let g = ProxyGroupSpec()
    g.name = jStr(m, "name", "")
    g.groupType = jStr(m, "type", "")
    g.proxies = jStrList(m, "proxies")
    g.use = jStrList(m, "use")
    g.url = jStr(m, "url", "")
    g.interval = jInt(m, "interval", 0)
    g.timeout = jInt(m, "timeout", 0)
    g.maxFailedTimes = jInt(m, "mft", 0)
    g.emptyFallback = jStr(m, "ef", "")
    g.lazy = jBool(m, "lazy", true)
    g.disableUdp = jBool(m, "du", false)
    g.filter = jStr(m, "filter", "")
    g.excludeFilter = jStr(m, "exf", "")
    g.excludeType = jStr(m, "ext", "")
    g.expectedStatus = jStr(m, "es", "")
    g.includeAll = jBool(m, "ia", false)
    g.includeAllProxies = jBool(m, "iap", false)
    g.includeAllProviders = jBool(m, "iapr", false)
    g.hidden = jBool(m, "hidden", false)
    g.icon = jStr(m, "icon", "")
    let tv = jInt(m, "tol", 0)
    if (tv >= 0 && tv <= 65535) { g.tolerance = UInt16(tv) }
    g.defaultSelected = jStr(m, "ds", "")
    g.strategy = jStr(m, "strat", "")
    g.hashKey = jStr(m, "hk", "")
    g.hasRoutingMark = jBool(m, "hrm", false)
    g.hasInterfaceName = jBool(m, "hin", false)
    g.hasDialerProxy = jBool(m, "hdp", false)
    return g
}

func jHeaderMap(m: HashMap<String, Any>, k: String): HashMap<String, ArrayList<String>> {
    let out = HashMap<String, ArrayList<String>>()
    if (let Some(sub) <- jMap(m, k)) {
        for ((hk, hv) in sub) {
            let list = ArrayList<String>()
            if (hv is ArrayList<Any>) {
                for (item in (hv as ArrayList<Any>).getOrThrow()) {
                    if (item is String) { list.add((item as String).getOrThrow()) }
                }
            }
            out.add(hk, list)
        }
    }
    return out
}

func decodeProxyProviderSpecJson(m: HashMap<String, Any>): ProxyProviderSpec {
    let p = ProxyProviderSpec()
    p.name = jStr(m, "name", "")
    p.providerType = jStr(m, "type", "")
    p.path = jStr(m, "path", "")
    p.url = jStr(m, "url", "")
    p.proxy = jStr(m, "proxy", "")
    p.interval = jInt(m, "interval", 0)
    p.filter = jStr(m, "filter", "")
    p.excludeFilter = jStr(m, "exf", "")
    p.excludeType = jStr(m, "ext", "")
    p.dialerProxy = jStr(m, "dp", "")
    p.sizeLimit = jInt(m, "sl", 0)
    p.ageSecretKey = jStr(m, "age", "")
    p.hasOverrideExpr = jBool(m, "oe", false)
    if (let Some(hc) <- jMap(m, "hc")) {
        p.healthCheck.enable = jBool(hc, "en", false)
        p.healthCheck.url = jStr(hc, "url", "")
        p.healthCheck.interval = jInt(hc, "iv", 0)
        p.healthCheck.timeout = jInt(hc, "to", 0)
        p.healthCheck.lazy = jBool(hc, "lazy", true)
        p.healthCheck.expectedStatus = jStr(hc, "es", "")
    }
    if (let Some(ov) <- jMap(m, "ov")) {
        if (ov.contains("tfo")) { p.overrideSpec.tfo = Some(jBool(ov, "tfo", false)) }
        if (ov.contains("mptcp")) { p.overrideSpec.mptcp = Some(jBool(ov, "mptcp", false)) }
        if (ov.contains("udp")) { p.overrideSpec.udp = Some(jBool(ov, "udp", false)) }
        if (ov.contains("uot")) { p.overrideSpec.udpOverTcp = Some(jBool(ov, "uot", false)) }
        if (ov.contains("up")) { p.overrideSpec.up = Some(jStr(ov, "up", "")) }
        if (ov.contains("down")) { p.overrideSpec.down = Some(jStr(ov, "down", "")) }
        if (ov.contains("dp")) { p.overrideSpec.dialerProxy = Some(jStr(ov, "dp", "")) }
        if (ov.contains("skip")) { p.overrideSpec.skipCertVerify = Some(jBool(ov, "skip", false)) }
        if (ov.contains("ncv")) { p.overrideSpec.nameCertVerify = Some(jStr(ov, "ncv", "")) }
        if (ov.contains("iface")) { p.overrideSpec.interfaceName = Some(jStr(ov, "iface", "")) }
        if (ov.contains("mark")) { p.overrideSpec.routingMark = Some(jInt(ov, "mark", 0)) }
        if (ov.contains("ipv")) { p.overrideSpec.ipVersion = Some(jStr(ov, "ipv", "")) }
        if (ov.contains("ap")) { p.overrideSpec.additionalPrefix = Some(jStr(ov, "ap", "")) }
        if (ov.contains("as")) { p.overrideSpec.additionalSuffix = Some(jStr(ov, "as", "")) }
        if (let Some(pnAny) <- ov.get("pn")) {
            if (pnAny is ArrayList<Any>) {
                for (item in (pnAny as ArrayList<Any>).getOrThrow()) {
                    if (item is HashMap<String, Any>) {
                        let pm = (item as HashMap<String, Any>).getOrThrow()
                        p.overrideSpec.proxyName.add(OverrideProxyNameSpec(jStr(pm, "p", ""), jStr(pm, "t", "")))
                    }
                }
            }
        }
    }
    p.header = jHeaderMap(m, "header")
    if (let Some(plAny) <- m.get("payload")) {
        if (plAny is ArrayList<Any>) {
            for (item in (plAny as ArrayList<Any>).getOrThrow()) {
                if (item is HashMap<String, Any>) {
                    p.payload.add(decodeProxySpecJson((item as HashMap<String, Any>).getOrThrow()))
                }
            }
        }
    }
    return p
}

func decodeRuleProviderSpecJson(m: HashMap<String, Any>): RuleProviderSpec {
    let r = RuleProviderSpec()
    r.name = jStr(m, "name", "")
    r.providerType = jStr(m, "type", "")
    r.behavior = jStr(m, "beh", "")
    r.path = jStr(m, "path", "")
    r.url = jStr(m, "url", "")
    r.proxy = jStr(m, "proxy", "")
    r.format = jStr(m, "fmt", "")
    r.interval = jInt(m, "iv", 0)
    r.sizeLimit = jInt(m, "sl", 0)
    r.payload = jStrList(m, "payload")
    r.header = jHeaderMap(m, "header")
    return r
}

func decodeShadowTLSJson(m: HashMap<String, Any>): ShadowTLSSpec {
    let s = ShadowTLSSpec()
    s.enable = jBool(m, "en", false)
    s.version = jInt(m, "ver", 0)
    s.password = jStr(m, "pw", "")
    s.strictMode = jBool(m, "sm", false)
    s.wildcardSni = jStr(m, "wsni", "")
    if (let Some(uAny) <- m.get("users")) {
        if (uAny is ArrayList<Any>) {
            for (item in (uAny as ArrayList<Any>).getOrThrow()) {
                if (item is HashMap<String, Any>) {
                    let um = (item as HashMap<String, Any>).getOrThrow()
                    s.users.add(ShadowTLSUserSpec(jStr(um, "n", ""), jStr(um, "pw", "")))
                }
            }
        }
    }
    if (let Some(hs) <- jMap(m, "hs")) {
        s.handshake.dest = jStr(hs, "d", "")
        s.handshake.proxy = jStr(hs, "p", "")
    }
    if (let Some(hfsn) <- jMap(m, "hfsn")) {
        for ((host, hv) in hfsn) {
            if (hv is HashMap<String, Any>) {
                let hm = (hv as HashMap<String, Any>).getOrThrow()
                s.handshakeForServerName.add(host, ShadowTLSHandshakeSpec(jStr(hm, "d", ""), jStr(hm, "p", "")))
            }
        }
    }
    return s
}

func decodeRealityConfigJson(m: HashMap<String, Any>): RealityConfigSpec {
    let r = RealityConfigSpec()
    r.dest = jStr(m, "d", "")
    r.privateKey = jStr(m, "pk", "")
    r.shortId = jStrList(m, "sid")
    r.serverNames = jStrList(m, "sn")
    r.maxTimeDifference = jInt(m, "mtd", 0)
    r.proxy = jStr(m, "p", "")
    if (let Some(lfu) <- jMap(m, "lfu")) {
        r.limitFallbackUpload.afterBytes = jInt(lfu, "a", 0)
        r.limitFallbackUpload.bytesPerSec = jInt(lfu, "b", 0)
        r.limitFallbackUpload.burstBytesPerSec = jInt(lfu, "bu", 0)
    }
    if (let Some(lfd) <- jMap(m, "lfd")) {
        r.limitFallbackDownload.afterBytes = jInt(lfd, "a", 0)
        r.limitFallbackDownload.bytesPerSec = jInt(lfd, "b", 0)
        r.limitFallbackDownload.burstBytesPerSec = jInt(lfd, "bu", 0)
    }
    return r
}

func decodeListenerSpecJson(m: HashMap<String, Any>): ListenerSpec {
    let l = ListenerSpec()
    l.listenerType = jStr(m, "type", "")
    l.name = jStr(m, "name", "")
    l.listen = jStr(m, "listen", "")
    l.port = jStr(m, "port", "")
    l.rule = jStr(m, "rule", "")
    l.proxy = jStr(m, "proxy", "")
    l.routingMark = jInt(m, "mark", 0)
    l.udp = jBool(m, "udp", false)
    l.hasUdp = jBool(m, "hudp", false)
    if (let Some(auAny) <- m.get("au")) {
        if (auAny is ArrayList<Any>) {
            for (item in (auAny as ArrayList<Any>).getOrThrow()) {
                if (item is HashMap<String, Any>) {
                    let um = (item as HashMap<String, Any>).getOrThrow()
                    l.authUsers.add(AuthUserSpec(jStr(um, "u", ""), jStr(um, "pw", "")))
                }
            }
        }
    }
    if (let Some(tuAny) <- m.get("tu")) {
        if (tuAny is ArrayList<Any>) {
            for (item in (tuAny as ArrayList<Any>).getOrThrow()) {
                if (item is HashMap<String, Any>) {
                    let um = (item as HashMap<String, Any>).getOrThrow()
                    let u = ListenerUserSpec()
                    u.username = jStr(um, "u", "")
                    u.password = jStr(um, "pw", "")
                    u.uuid = jStr(um, "id", "")
                    u.flow = jStr(um, "fl", "")
                    u.alterId = jInt(um, "aid", 0)
                    l.typedUsers.add(u)
                }
            }
        }
    }
    l.userMap = jStrMap(m, "um")
    l.certificate = jStr(m, "cert", "")
    l.privateKey = jStr(m, "key", "")
    l.allowInsecure = jBool(m, "ai", false)
    l.clientAuthType = jStr(m, "cat", "")
    l.clientAuthCert = jStr(m, "cac", "")
    l.alpn = jStrList(m, "alpn")
    if (let Some(rc) <- jMap(m, "rc")) { l.realityConfig = decodeRealityConfigJson(rc) }
    if (let Some(stls) <- jMap(m, "stls")) { l.shadowTls = decodeShadowTLSJson(stls) }
    l.wsPath = jStr(m, "wp", "")
    l.grpcServiceName = jStr(m, "gsn", "")
    l.network = jStrList(m, "net")
    l.target = jStr(m, "tgt", "")
    if (let Some(sso) <- jMap(m, "sso")) {
        l.ssOption.enabled = jBool(sso, "en", false)
        l.ssOption.method = jStr(sso, "m", "")
        l.ssOption.password = jStr(sso, "pw", "")
    }
    l.password = jStr(m, "pw", "")
    l.cipher = jStr(m, "ci", "")
    if (let Some(so) <- jMap(m, "so")) {
        l.simpleObfs.enable = jBool(so, "en", false)
        l.simpleObfs.mode = jStr(so, "m", "")
    }
    l.paddingScheme = jStr(m, "ps", "")
    l.psk = jStr(m, "psk", "")
    l.version = jInt(m, "ver", 0)
    l.mode = jStr(m, "mode", "")
    if (let Some(obf) <- jMap(m, "obf")) {
        l.obfs.mode = jStr(obf, "m", "")
        l.obfs.host = jStr(obf, "h", "")
    }
    l.token = jStrList(m, "tok")
    l.congestionController = jStr(m, "cc", "")
    l.maxIdleTime = jInt(m, "mit", 0)
    l.authenticationTimeout = jInt(m, "at", 0)
    l.maxUdpRelayPacketSize = jInt(m, "mur", 0)
    l.cwnd = jInt(m, "cwnd", 0)
    l.bbrProfile = jStr(m, "bbr", "")
    l.obfsName = jStr(m, "on", "")
    l.obfsPassword = jStr(m, "opw", "")
    l.obfsMinPacketSize = jInt(m, "omin", 0)
    l.obfsMaxPacketSize = jInt(m, "omax", 0)
    l.up = jStr(m, "up", "")
    l.down = jStr(m, "dn", "")
    l.ignoreClientBandwidth = jBool(m, "icb", false)
    l.masquerade = jStr(m, "masq", "")
    l.udpMtu = jInt(m, "umtu", 0)
    return l
}

public func deserializeClashConfigIR(text: String, expectedSha256: String): Option<(ClashConfigIR, TranslationReport)> {
    try {
        let rootAny = json.Parse(text)
        if (!(rootAny is HashMap<String, Any>)) {
            return None
        }
        let root = (rootAny as HashMap<String, Any>).getOrThrow()
        if (jInt(root, "schema_version", -1) != IR_SNAPSHOT_SCHEMA_VERSION) {
            return None
        }
        if (jStr(root, "source_sha256", "") != expectedSha256) {
            return None
        }
        let cfg = ClashConfigIR()
        if (let Some(g) <- jMap(root, "general")) {
            cfg.Port = jInt(g, "port", 0)
            cfg.SocksPort = jInt(g, "socks_port", 0)
            cfg.RedirPort = jInt(g, "redir_port", 0)
            cfg.TProxyPort = jInt(g, "tproxy_port", 0)
            cfg.MixedPort = jInt(g, "mixed_port", 0)
            cfg.ShadowSocksConfig = jStr(g, "ss_cfg", "")
            cfg.ShadowSocksSpec = parseShadowsocksConfigSpec(cfg.ShadowSocksConfig)
            cfg.VmessConfig = jStr(g, "vm_cfg", "")
            cfg.AllowLan = jBool(g, "allow_lan", false)
            cfg.BindAddress = jStr(g, "bind_address", "*")
            cfg.Mode = jStr(g, "mode", "rule")
            cfg.LogLevel = jStr(g, "log_level", "info")
            cfg.IPv6 = jBool(g, "ipv6", true)
            cfg.UnifiedDelay = jBool(g, "unified_delay", false)
            cfg.TCPConcurrent = jBool(g, "tcp_concurrent", false)
            cfg.FindProcessMode = jStr(g, "find_process_mode", "strict")
            cfg.ExternalController = jStr(g, "ext_ctrl", "")
            cfg.ExternalControllerTLS = jStr(g, "ext_ctrl_tls", "")
            cfg.ExternalControllerUnix = jStr(g, "ext_ctrl_unix", "")
            cfg.Secret = jStr(g, "secret", "")
            cfg.Interface = jStr(g, "iface", "")
            cfg.RoutingMark = jInt(g, "mark", 0)
            cfg.GeodataMode = jBool(g, "geo_mode", false)
            cfg.GlobalUA = jStr(g, "global_ua", "clash.meta/1.0")
        }
        if (let Some(d) <- jMap(root, "dns")) {
            cfg.DNS.Enable = jBool(d, "en", false)
            cfg.DNS.IPv6 = jBool(d, "ipv6", false)
            cfg.DNS.IPv6Timeout = UInt64(jInt(d, "to", 100))
            cfg.DNS.UseHosts = jBool(d, "uh", true)
            cfg.DNS.UseSystemHosts = jBool(d, "ush", true)
            cfg.DNS.RespectRules = jBool(d, "rr", false)
            cfg.DNS.Listen = jStr(d, "listen", "")
            cfg.DNS.EnhancedMode = jStr(d, "em", "redir-host")
            cfg.DNS.FakeIPRange = jStr(d, "fir", "198.18.0.1/16")
            cfg.DNS.FakeIPRange6 = jStr(d, "fir6", "")
            let dnsL = jStrList(d, "dns")
            if (dnsL.size > 0) { cfg.DNS.DefaultNameserver = dnsL }
            cfg.DNS.NameServer = jStrList(d, "ns")
            cfg.DNS.Fallback = jStrList(d, "fb")
            let fifL = jStrList(d, "fif")
            if (fifL.size > 0) { cfg.DNS.FakeIPFilter = fifL }
        }
        if (let Some(t) <- jMap(root, "tun")) {
            cfg.Tun.Enable = jBool(t, "en", false)
            cfg.Tun.Device = jStr(t, "dev", "")
            cfg.Tun.Stack = jStr(t, "stack", "mips")
            cfg.Tun.AutoRoute = jBool(t, "ar", true)
            cfg.Tun.AutoRedirect = jBool(t, "ad", false)
            cfg.Tun.AutoDetectInterface = jBool(t, "adi", true)
            cfg.Tun.MTU = UInt32(jInt(t, "mtu", 0))
            cfg.Tun.StrictRoute = jBool(t, "sr", false)
            let dhL = jStrList(t, "dh")
            if (dhL.size > 0) { cfg.Tun.DNSHijack = dhL }
        }
        if (let Some(sn) <- jMap(root, "sniffer")) {
            cfg.Sniffer.Enable = jBool(sn, "en", false)
            cfg.Sniffer.OverrideDest = jBool(sn, "od", true)
            cfg.Sniffer.ForceDnsMapping = jBool(sn, "fdm", true)
            cfg.Sniffer.ParsePureIp = jBool(sn, "ppi", true)
            cfg.Sniffer.ForceDomain = jStrList(sn, "fd")
            cfg.Sniffer.SkipDomain = jStrList(sn, "sd")
        }
        if (let Some(pxAny) <- root.get("proxies")) {
            if (pxAny is ArrayList<Any>) {
                for (item in (pxAny as ArrayList<Any>).getOrThrow()) {
                    if (item is HashMap<String, Any>) {
                        cfg.Proxy.add(decodeProxySpecJson((item as HashMap<String, Any>).getOrThrow()))
                    }
                }
            }
        }
        if (let Some(pgAny) <- root.get("proxy_groups")) {
            if (pgAny is ArrayList<Any>) {
                for (item in (pgAny as ArrayList<Any>).getOrThrow()) {
                    if (item is HashMap<String, Any>) {
                        cfg.ProxyGroup.add(decodeProxyGroupSpecJson((item as HashMap<String, Any>).getOrThrow()))
                    }
                }
            }
        }
        if (let Some(ppMap) <- jMap(root, "proxy_providers")) {
            for ((pk, pv) in ppMap) {
                if (pv is HashMap<String, Any>) {
                    cfg.ProxyProvider.add(pk, decodeProxyProviderSpecJson((pv as HashMap<String, Any>).getOrThrow()))
                }
            }
        }
        if (let Some(rpMap) <- jMap(root, "rule_providers")) {
            for ((rk, rv) in rpMap) {
                if (rv is HashMap<String, Any>) {
                    cfg.RuleProvider.add(rk, decodeRuleProviderSpecJson((rv as HashMap<String, Any>).getOrThrow()))
                }
            }
        }
        if (let Some(lsAny) <- root.get("listeners")) {
            if (lsAny is ArrayList<Any>) {
                for (item in (lsAny as ArrayList<Any>).getOrThrow()) {
                    if (item is HashMap<String, Any>) {
                        cfg.Listeners.add(decodeListenerSpecJson((item as HashMap<String, Any>).getOrThrow()))
                    }
                }
            }
        }
        cfg.Rule = jStrList(root, "rules")
        if (let Some(hm) <- jMap(root, "hosts")) {
            for ((hk, hv) in hm) {
                if (hv is String) { cfg.Hosts.add(hk, (hv as String).getOrThrow()) }
            }
        }
        let rep = TranslationReport()
        if (let Some(rm) <- jMap(root, "report")) {
            rep.totalProxies = jInt(rm, "total", 0)
            rep.acceptedProxies = jInt(rm, "accepted", 0)
            rep.parseDurationUs = jInt(rm, "dur", 0)
            if (let Some(skAny) <- rm.get("skipped")) {
                if (skAny is ArrayList<Any>) {
                    for (it in (skAny as ArrayList<Any>).getOrThrow()) {
                        if (it is HashMap<String, Any>) {
                            let sm = (it as HashMap<String, Any>).getOrThrow()
                            rep.skippedProxies.add(SkippedProxyReport(
                                jInt(sm, "i", 0), jStr(sm, "n", ""), jStr(sm, "t", ""), jStr(sm, "r", ""), line: jInt(sm, "l", 0)
                            ))
                        }
                    }
                }
            }
            if (let Some(prAny) <- rm.get("pruned")) {
                if (prAny is ArrayList<Any>) {
                    for (it in (prAny as ArrayList<Any>).getOrThrow()) {
                        if (it is HashMap<String, Any>) {
                            let pm = (it as HashMap<String, Any>).getOrThrow()
                            rep.prunedGroups.add(PrunedGroupReport(
                                jStr(pm, "g", ""), jInt(pm, "rm", 0), jBool(pm, "fb", false)
                            ))
                        }
                    }
                }
            }
            rep.warnings = jStrList(rm, "warnings")
        }
        return Some((cfg, rep))
    } catch (_: Exception) {
        return None
    }
}

func writeSnapshotAtomic(cachePath: String, content: String): Unit {
    let tmpPath = "${cachePath}.tmp"
    try {
        fs.File.writeTo(tmpPath, content.toArray())
        fs.rename(tmpPath, to: cachePath, overwrite: true)
    } catch (_: Exception) {
        try {
            if (fs.exists(tmpPath)) {
                fs.remove(tmpPath)
            }
        } catch (_: Exception) {}
    }
}

// Offline IR snapshot cache entry: skips YAML AST parsing when snapshot exists,
// schema_version matches, and raw config SHA-256 matches exactly.
// Returns (configIR, error, cacheHit).
public func UnmarshalClashConfigWithCache(
    buf: Array<Byte>,
    cachePath: String,
    defaultGeodataMode!: Bool = false,
    defaultUA!: String = "clash.meta/1.0"
): (ClashConfigIR, Option<Exception>, Bool) {
    if (cachePath == "" || buf.size == 0) {
        let (cfg, err) = UnmarshalClashConfig(buf, defaultGeodataMode: defaultGeodataMode, defaultUA: defaultUA)
        return (cfg, err, false)
    }
    let sha = computeConfigSha256(buf)
    try {
        if (fs.exists(cachePath)) {
            let cachedBytes = fs.File.readFrom(cachePath)
            let cachedText = String.fromUtf8(cachedBytes)
            if (let Some((cfg, rep)) <- deserializeClashConfigIR(cachedText, sha)) {
                SetLatestReport(rep)
                return (cfg, None, true)
            }
        }
    } catch (_: Exception) {
        // Corrupted/unreadable cache falls back cleanly to full YAML parse.
    }
    let (cfg, err) = UnmarshalClashConfig(buf, defaultGeodataMode: defaultGeodataMode, defaultUA: defaultUA)
    if (err.isNone()) {
        let rep = GetLatestReport()
        writeSnapshotAtomic(cachePath, serializeClashConfigIR(cfg, sha, rep))
    }
    return (cfg, err, false)
}
