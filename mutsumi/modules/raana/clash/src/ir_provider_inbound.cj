package raana_clash

import std.collection.{ArrayList, HashMap}
import mutsumi_contract.{
    AuthUserSpec,
    HealthCheckSpec,
    ListenerSpec,
    ListenerUserSpec,
    OverrideProxyNameSpec,
    OverrideSpec,
    ProxyProviderSpec,
    ProxySpec,
    RealityConfigSpec,
    RealityLimitFallbackSpec,
    RuleProviderSpec,
    ShadowTLSHandshakeSpec,
    ShadowTLSSpec,
    ShadowTLSUserSpec,
    ShadowsocksServerSpec,
    ShadowsocksSimpleObfsSpec
}
import mutsumi_schema.common.json
import raana_clash.yaml

func applyHeaderMap(target: HashMap<String, ArrayList<String>>, v: Any): Unit {
    if (v is HashMap<String, Any>) {
        for ((hk, hv) in (v as HashMap<String, Any>).getOrThrow()) {
            let list = ArrayList<String>()
            if (hv is ArrayList<Any>) {
                for (item in (hv as ArrayList<Any>).getOrThrow()) {
                    if (let Some(s) <- asString(item)) {
                        list.add(s)
                    }
                }
            } else if (let Some(s) <- asString(hv)) {
                list.add(s)
            }
            if (list.size > 0) {
                target.add(hk, list)
            }
        }
    }
}

func applyHealthCheck(hc: HealthCheckSpec, m: HashMap<String, Any>): Unit {
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "enable") { hc.enable = asBool(v, hc.enable) }
        else if (lk == "url") { if (let Some(s) <- asString(v)) { hc.url = s } }
        else if (lk == "interval") { hc.interval = asInt64(v, hc.interval) }
        else if (lk == "timeout") { hc.timeout = asInt64(v, hc.timeout) }
        else if (lk == "lazy") { hc.lazy = asBool(v, hc.lazy) }
        else if (lk == "expected-status") { if (let Some(s) <- asString(v)) { hc.expectedStatus = s } }
    }
}

func applyOverride(ov: OverrideSpec, m: HashMap<String, Any>): Bool {
    var hasOverrideExpr = false
    for ((k, v) in m) {
        let lk = lowerAscii(k)
        if (lk == "override-expr") {
            hasOverrideExpr = true
            continue
        }
        if (isYamlNull(v)) { continue }
        if (lk == "tfo") { ov.tfo = Some(asBool(v, false)) }
        else if (lk == "mptcp") { ov.mptcp = Some(asBool(v, false)) }
        else if (lk == "udp") { ov.udp = Some(asBool(v, false)) }
        else if (lk == "udp-over-tcp") { ov.udpOverTcp = Some(asBool(v, false)) }
        else if (lk == "up") { if (let Some(s) <- asString(v)) { ov.up = Some(s) } }
        else if (lk == "down") { if (let Some(s) <- asString(v)) { ov.down = Some(s) } }
        else if (lk == "dialer-proxy") { if (let Some(s) <- asString(v)) { ov.dialerProxy = Some(s) } }
        else if (lk == "skip-cert-verify") { ov.skipCertVerify = Some(asBool(v, false)) }
        else if (lk == "name-cert-verify") { if (let Some(s) <- asString(v)) { ov.nameCertVerify = Some(s) } }
        else if (lk == "interface-name") { if (let Some(s) <- asString(v)) { ov.interfaceName = Some(s) } }
        else if (lk == "routing-mark") { ov.routingMark = Some(asInt64(v, 0)) }
        else if (lk == "ip-version") { if (let Some(s) <- asString(v)) { ov.ipVersion = Some(s) } }
        else if (lk == "additional-prefix") { if (let Some(s) <- asString(v)) { ov.additionalPrefix = Some(s) } }
        else if (lk == "additional-suffix") { if (let Some(s) <- asString(v)) { ov.additionalSuffix = Some(s) } }
        else if (lk == "proxy-name") {
            if (v is ArrayList<Any>) {
                for (item in (v as ArrayList<Any>).getOrThrow()) {
                    if (item is HashMap<String, Any>) {
                        let em = (item as HashMap<String, Any>).getOrThrow()
                        let pn = OverrideProxyNameSpec()
                        for ((ek, ev) in em) {
                            if (isYamlNull(ev)) { continue }
                            let elk = lowerAscii(ek)
                            if (elk == "pattern") { if (let Some(s) <- asString(ev)) { pn.pattern = s } }
                            else if (elk == "target") { if (let Some(s) <- asString(ev)) { pn.target = s } }
                        }
                        ov.proxyName.add(pn)
                    }
                }
            }
        }
    }
    return hasOverrideExpr
}

func parseProxyProviderNode(name: String, m: HashMap<String, Any>): ProxyProviderSpec {
    let spec = ProxyProviderSpec()
    spec.name = name
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "type") { if (let Some(s) <- asString(v)) { spec.providerType = s.trimAscii() } }
        else if (lk == "path") { if (let Some(s) <- asString(v)) { spec.path = s } }
        else if (lk == "url") { if (let Some(s) <- asString(v)) { spec.url = s } }
        else if (lk == "proxy") { if (let Some(s) <- asString(v)) { spec.proxy = s } }
        else if (lk == "interval") { spec.interval = asInt64(v, spec.interval) }
        else if (lk == "filter") { if (let Some(s) <- asString(v)) { spec.filter = s } }
        else if (lk == "exclude-filter") { if (let Some(s) <- asString(v)) { spec.excludeFilter = s } }
        else if (lk == "exclude-type") { if (let Some(s) <- asString(v)) { spec.excludeType = s } }
        else if (lk == "dialer-proxy") { if (let Some(s) <- asString(v)) { spec.dialerProxy = s } }
        else if (lk == "size-limit") { spec.sizeLimit = asInt64(v, spec.sizeLimit) }
        else if (lk == "age-secret-key") { if (let Some(s) <- asString(v)) { spec.ageSecretKey = s } }
        else if (lk == "health-check") {
            if (v is HashMap<String, Any>) {
                applyHealthCheck(spec.healthCheck, (v as HashMap<String, Any>).getOrThrow())
            }
        } else if (lk == "override") {
            if (v is HashMap<String, Any>) {
                if (applyOverride(spec.overrideSpec, (v as HashMap<String, Any>).getOrThrow())) {
                    spec.hasOverrideExpr = true
                }
            }
        } else if (lk == "header") {
            applyHeaderMap(spec.header, v)
        } else if (lk == "payload") {
            if (v is ArrayList<Any>) {
                for (item in (v as ArrayList<Any>).getOrThrow()) {
                    if (item is HashMap<String, Any>) {
                        spec.payload.add(parseProxyNode((item as HashMap<String, Any>).getOrThrow()))
                    }
                }
            }
        }
    }
    return spec
}

func parseRuleProviderNode(name: String, m: HashMap<String, Any>): RuleProviderSpec {
    let spec = RuleProviderSpec()
    spec.name = name
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "type") { if (let Some(s) <- asString(v)) { spec.providerType = s.trimAscii() } }
        else if (lk == "behavior") { if (let Some(s) <- asString(v)) { spec.behavior = s.trimAscii() } }
        else if (lk == "path") { if (let Some(s) <- asString(v)) { spec.path = s } }
        else if (lk == "url") { if (let Some(s) <- asString(v)) { spec.url = s } }
        else if (lk == "proxy") { if (let Some(s) <- asString(v)) { spec.proxy = s } }
        else if (lk == "format") { if (let Some(s) <- asString(v)) { spec.format = s.trimAscii() } }
        else if (lk == "interval") { spec.interval = asInt64(v, spec.interval) }
        else if (lk == "size-limit") { spec.sizeLimit = asInt64(v, spec.sizeLimit) }
        else if (lk == "payload") { appendStringList(spec.payload, v) }
        else if (lk == "header") { applyHeaderMap(spec.header, v) }
    }
    return spec
}

func applyRealityLimitMap(dst: RealityLimitFallbackSpec, m: HashMap<String, Any>): Unit {
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "after-bytes") { dst.afterBytes = asInt64(v, dst.afterBytes) }
        else if (lk == "bytes-per-sec") { dst.bytesPerSec = asInt64(v, dst.bytesPerSec) }
        else if (lk == "burst-bytes-per-sec") { dst.burstBytesPerSec = asInt64(v, dst.burstBytesPerSec) }
    }
}

func applyRealityConfigMap(dst: RealityConfigSpec, m: HashMap<String, Any>): Unit {
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "dest") { if (let Some(s) <- asString(v)) { dst.dest = s } }
        else if (lk == "private-key") { if (let Some(s) <- asString(v)) { dst.privateKey = s } }
        else if (lk == "short-id") { appendStringList(dst.shortId, v) }
        else if (lk == "server-names") { appendStringList(dst.serverNames, v) }
        else if (lk == "max-time-difference") { dst.maxTimeDifference = asInt64(v, dst.maxTimeDifference) }
        else if (lk == "proxy") { if (let Some(s) <- asString(v)) { dst.proxy = s } }
        else if (lk == "limit-fallback-upload") {
            if (v is HashMap<String, Any>) {
                applyRealityLimitMap(dst.limitFallbackUpload, (v as HashMap<String, Any>).getOrThrow())
            }
        } else if (lk == "limit-fallback-download") {
            if (v is HashMap<String, Any>) {
                applyRealityLimitMap(dst.limitFallbackDownload, (v as HashMap<String, Any>).getOrThrow())
            }
        }
    }
}

func applySimpleObfsMap(dst: ShadowsocksSimpleObfsSpec, m: HashMap<String, Any>): Unit {
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "enable") { dst.enable = asBool(v, dst.enable) }
        else if (lk == "mode") { if (let Some(s) <- asString(v)) { dst.mode = s } }
    }
}

func applyShadowTLSHandshakeMap(dst: ShadowTLSHandshakeSpec, m: HashMap<String, Any>): Unit {
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "dest") { if (let Some(s) <- asString(v)) { dst.dest = s } }
        else if (lk == "proxy") { if (let Some(s) <- asString(v)) { dst.proxy = s } }
    }
}

func applyShadowTLSMap(dst: ShadowTLSSpec, m: HashMap<String, Any>): Unit {
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "enable") { dst.enable = asBool(v, dst.enable) }
        else if (lk == "version") { dst.version = asInt64(v, dst.version) }
        else if (lk == "password") { if (let Some(s) <- asString(v)) { dst.password = s } }
        else if (lk == "strict-mode") { dst.strictMode = asBool(v, dst.strictMode) }
        else if (lk == "wildcard-sni") { if (let Some(s) <- asString(v)) { dst.wildcardSni = s } }
        else if (lk == "users") {
            if (v is ArrayList<Any>) {
                for (item in (v as ArrayList<Any>).getOrThrow()) {
                    if (item is HashMap<String, Any>) {
                        let um = (item as HashMap<String, Any>).getOrThrow()
                        let u = ShadowTLSUserSpec()
                        for ((uk, uv) in um) {
                            if (isYamlNull(uv)) { continue }
                            let ulk = lowerAscii(uk)
                            if (ulk == "name") { if (let Some(s) <- asString(uv)) { u.name = s } }
                            else if (ulk == "password") { if (let Some(s) <- asString(uv)) { u.password = s } }
                        }
                        dst.users.add(u)
                    }
                }
            }
        } else if (lk == "handshake") {
            if (v is HashMap<String, Any>) {
                applyShadowTLSHandshakeMap(dst.handshake, (v as HashMap<String, Any>).getOrThrow())
            }
        } else if (lk == "handshake-for-server-name") {
            if (v is HashMap<String, Any>) {
                for ((hk, hv) in (v as HashMap<String, Any>).getOrThrow()) {
                    if (hv is HashMap<String, Any>) {
                        let hs = ShadowTLSHandshakeSpec()
                        applyShadowTLSHandshakeMap(hs, (hv as HashMap<String, Any>).getOrThrow())
                        dst.handshakeForServerName.add(hk, hs)
                    }
                }
            }
        }
    }
}

func parseListenerNode(m: HashMap<String, Any>): ListenerSpec {
    let spec = ListenerSpec()
    // Pre-read type so users parsing knows whether array maps to AuthUserSpec vs ListenerUserSpec
    if (let Some(tv) <- m.get("type")) {
        if (let Some(s) <- asString(tv)) {
            spec.listenerType = s.trimAscii()
        }
    }
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "type") { if (let Some(s) <- asString(v)) { spec.listenerType = s.trimAscii() } }
        else if (lk == "name") { if (let Some(s) <- asString(v)) { spec.name = s } }
        else if (lk == "listen") { if (let Some(s) <- asString(v)) { spec.listen = s } }
        else if (lk == "port") { if (let Some(s) <- asString(v)) { spec.port = s } }
        else if (lk == "rule") { if (let Some(s) <- asString(v)) { spec.rule = s } }
        else if (lk == "proxy") { if (let Some(s) <- asString(v)) { spec.proxy = s } }
        else if (lk == "routing-mark") { spec.routingMark = asInt64(v, spec.routingMark) }
        else if (lk == "udp") {
            spec.udp = asBool(v, spec.udp)
            spec.hasUdp = true
        } else if (lk == "users") {
            if (v is HashMap<String, Any>) {
                applyStringMap(spec.userMap, v)
            } else if (v is ArrayList<Any>) {
                for (item in (v as ArrayList<Any>).getOrThrow()) {
                    if (item is HashMap<String, Any>) {
                        let um = (item as HashMap<String, Any>).getOrThrow()
                        let au = AuthUserSpec()
                        let lu = ListenerUserSpec()
                        for ((uk, uv) in um) {
                            if (isYamlNull(uv)) { continue }
                            let ulk = lowerAscii(uk)
                            if (ulk == "username") {
                                if (let Some(s) <- asString(uv)) { au.username = s; lu.username = s }
                            } else if (ulk == "password") {
                                if (let Some(s) <- asString(uv)) { au.password = s; lu.password = s }
                            } else if (ulk == "uuid") {
                                if (let Some(s) <- asString(uv)) { lu.uuid = s }
                            } else if (ulk == "flow") {
                                if (let Some(s) <- asString(uv)) { lu.flow = s }
                            } else if (ulk == "alterid") {
                                lu.alterId = asInt64(uv, lu.alterId)
                            }
                        }
                        spec.authUsers.add(au)
                        spec.typedUsers.add(lu)
                    }
                }
            }
        } else if (lk == "certificate") { if (let Some(s) <- asString(v)) { spec.certificate = s } }
        else if (lk == "private-key") { if (let Some(s) <- asString(v)) { spec.privateKey = s } }
        else if (lk == "allow-insecure") { spec.allowInsecure = asBool(v, spec.allowInsecure) }
        else if (lk == "client-auth-type") { if (let Some(s) <- asString(v)) { spec.clientAuthType = s } }
        else if (lk == "client-auth-cert") { if (let Some(s) <- asString(v)) { spec.clientAuthCert = s } }
        else if (lk == "alpn") { appendStringList(spec.alpn, v) }
        else if (lk == "reality-config") {
            if (v is HashMap<String, Any>) {
                applyRealityConfigMap(spec.realityConfig, (v as HashMap<String, Any>).getOrThrow())
            }
        } else if (lk == "shadow-tls") {
            if (v is HashMap<String, Any>) {
                applyShadowTLSMap(spec.shadowTls, (v as HashMap<String, Any>).getOrThrow())
            }
        } else if (lk == "ws-path") { if (let Some(s) <- asString(v)) { spec.wsPath = s } }
        else if (lk == "grpc-service-name") { if (let Some(s) <- asString(v)) { spec.grpcServiceName = s } }
        else if (lk == "network") {
            if (v is ArrayList<Any>) {
                appendStringList(spec.network, v)
            } else if (let Some(s) <- asString(v)) {
                spec.network.add(s)
            }
        } else if (lk == "target") { if (let Some(s) <- asString(v)) { spec.target = s } }
        else if (lk == "ss-option") {
            if (v is HashMap<String, Any>) {
                for ((sk, sv) in (v as HashMap<String, Any>).getOrThrow()) {
                    if (isYamlNull(sv)) { continue }
                    let slk = lowerAscii(sk)
                    if (slk == "enabled") { spec.ssOption.enabled = asBool(sv, spec.ssOption.enabled) }
                    else if (slk == "method") { if (let Some(s) <- asString(sv)) { spec.ssOption.method = s } }
                    else if (slk == "password") { if (let Some(s) <- asString(sv)) { spec.ssOption.password = s } }
                }
            }
        } else if (lk == "password") { if (let Some(s) <- asString(v)) { spec.password = s } }
        else if (lk == "cipher") { if (let Some(s) <- asString(v)) { spec.cipher = s } }
        else if (lk == "simple-obfs") {
            if (v is HashMap<String, Any>) {
                applySimpleObfsMap(spec.simpleObfs, (v as HashMap<String, Any>).getOrThrow())
            }
        } else if (lk == "padding-scheme") { if (let Some(s) <- asString(v)) { spec.paddingScheme = s } }
        else if (lk == "psk") { if (let Some(s) <- asString(v)) { spec.psk = s } }
        else if (lk == "version") { spec.version = asInt64(v, spec.version) }
        else if (lk == "mode") { if (let Some(s) <- asString(v)) { spec.mode = s } }
        else if (lk == "obfs-opts") {
            if (v is HashMap<String, Any>) {
                for ((ok, ov) in (v as HashMap<String, Any>).getOrThrow()) {
                    if (isYamlNull(ov)) { continue }
                    let olk = lowerAscii(ok)
                    if (olk == "mode") { if (let Some(s) <- asString(ov)) { spec.obfs.mode = s } }
                    else if (olk == "host") { if (let Some(s) <- asString(ov)) { spec.obfs.host = s } }
                }
            }
        } else if (lk == "token") { appendStringList(spec.token, v) }
        else if (lk == "congestion-controller") { if (let Some(s) <- asString(v)) { spec.congestionController = s } }
        else if (lk == "max-idle-time") { spec.maxIdleTime = asInt64(v, spec.maxIdleTime) }
        else if (lk == "authentication-timeout") { spec.authenticationTimeout = asInt64(v, spec.authenticationTimeout) }
        else if (lk == "max-udp-relay-packet-size") { spec.maxUdpRelayPacketSize = asInt64(v, spec.maxUdpRelayPacketSize) }
        else if (lk == "cwnd") { spec.cwnd = asInt64(v, spec.cwnd) }
        else if (lk == "bbr-profile") { if (let Some(s) <- asString(v)) { spec.bbrProfile = s } }
        else if (lk == "obfs") { if (let Some(s) <- asString(v)) { spec.obfsName = s } }
        else if (lk == "obfs-password") { if (let Some(s) <- asString(v)) { spec.obfsPassword = s } }
        else if (lk == "obfs-min-packet-size") { spec.obfsMinPacketSize = asInt64(v, spec.obfsMinPacketSize) }
        else if (lk == "obfs-max-packet-size") { spec.obfsMaxPacketSize = asInt64(v, spec.obfsMaxPacketSize) }
        else if (lk == "up") { if (let Some(s) <- asString(v)) { spec.up = s } }
        else if (lk == "down") { if (let Some(s) <- asString(v)) { spec.down = s } }
        else if (lk == "ignore-client-bandwidth") { spec.ignoreClientBandwidth = asBool(v, spec.ignoreClientBandwidth) }
        else if (lk == "masquerade") { if (let Some(s) <- asString(v)) { spec.masquerade = s } }
        else if (lk == "udp-mtu") { spec.udpMtu = asInt64(v, spec.udpMtu) }
    }
    return spec
}

func parseShadowsocksConfigSpec(rawJson: String): Option<ShadowsocksServerSpec> {
    if (rawJson.trimAscii() == "") {
        return None
    }
    try {
        let parsed = json.Parse(rawJson)
        if (!(parsed is HashMap<String, Any>)) {
            return None
        }
        let m = (parsed as HashMap<String, Any>).getOrThrow()
        let spec = ShadowsocksServerSpec()
        spec.enable = jBool(m, "enable", false)
        spec.listen = jStr(m, "listen", "")
        spec.password = jStr(m, "password", "")
        spec.cipher = jStr(m, "cipher", "")
        spec.udp = jBool(m, "udp", false)
        spec.users = jStrMap(m, "users")
        if (let Some(obfs) <- jMap(m, "simple-obfs")) {
            spec.simpleObfs.enable = jBool(obfs, "enable", false)
            spec.simpleObfs.mode = jStr(obfs, "mode", "")
        }
        if (let Some(stls) <- jMap(m, "shadow-tls")) {
            spec.shadowTls.enable = jBool(stls, "enable", false)
            spec.shadowTls.version = jInt(stls, "version", 0)
            spec.shadowTls.password = jStr(stls, "password", "")
            spec.shadowTls.strictMode = jBool(stls, "strict-mode", false)
            spec.shadowTls.wildcardSni = jStr(stls, "wildcard-sni", "")
            if (let Some(hs) <- jMap(stls, "handshake")) {
                spec.shadowTls.handshake.dest = jStr(hs, "dest", "")
                spec.shadowTls.handshake.proxy = jStr(hs, "proxy", "")
            }
            if (let Some(hsMap) <- jMap(stls, "handshake-for-server-name")) {
                for ((host, hv) in hsMap) {
                    if (hv is HashMap<String, Any>) {
                        let hm = (hv as HashMap<String, Any>).getOrThrow()
                        spec.shadowTls.handshakeForServerName.add(
                            host,
                            ShadowTLSHandshakeSpec(jStr(hm, "dest", ""), jStr(hm, "proxy", ""))
                        )
                    }
                }
            }
            if (let Some(usersAny) <- stls.get("users")) {
                if (usersAny is ArrayList<Any>) {
                    for (item in (usersAny as ArrayList<Any>).getOrThrow()) {
                        if (item is HashMap<String, Any>) {
                            let um = (item as HashMap<String, Any>).getOrThrow()
                            spec.shadowTls.users.add(ShadowTLSUserSpec(jStr(um, "name", ""), jStr(um, "password", "")))
                        }
                    }
                }
            }
        }
        return Some(spec)
    } catch (_: Exception) {
        return None
    }
}

// Registered into mutsumi_contract.setYamlProxySpecsHook by raana_clash.registerProviderCodecs().
public func decodeYamlProxySpecsFromText(text: String): Option<ArrayList<ProxySpec>> {
    let root = yaml.Unmarshal(text)
    if (!(root is HashMap<String, Any>)) {
        throw IllegalArgumentException("yaml: cannot unmarshal into ProxySchema")
    }
    let m = (root as HashMap<String, Any>).getOrThrow()
    let pxOpt = m.get("proxies")
    if (pxOpt.isNone()) {
        return None
    }
    let px = pxOpt.getOrThrow()
    if (!(px is ArrayList<Any>)) {
        throw IllegalArgumentException("yaml: proxies is not a slice")
    }
    let list = ArrayList<ProxySpec>()
    var k: Int64 = 0
    for (e in (px as ArrayList<Any>).getOrThrow()) {
        if (!(e is HashMap<String, Any>)) {
            throw IllegalArgumentException("yaml: proxies[${k}] is not a map")
        }
        list.add(parseProxyNode((e as HashMap<String, Any>).getOrThrow()))
        k += 1
    }
    return Some(list)
}

// Registered into mutsumi_contract.setYamlRulePayloadHook by raana_clash.registerProviderCodecs().
// Prefers `payload` over `rules` when both exist.
public func decodeYamlRulePayloadFromText(text: String): ArrayList<String> {
    let root = yaml.Unmarshal(text)
    let out = ArrayList<String>()
    if (!(root is HashMap<String, Any>)) {
        return out
    }
    let m = (root as HashMap<String, Any>).getOrThrow()
    if (let Some(payload) <- m.get("payload")) {
        let tmp = ArrayList<String>()
        appendStringList(tmp, payload)
        if (tmp.size > 0) {
            return tmp
        }
    }
    if (let Some(rules) <- m.get("rules")) {
        appendStringList(out, rules)
    }
    return out
}
