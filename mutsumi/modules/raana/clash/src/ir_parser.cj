package raana_clash

import std.collection.{ArrayList, HashMap, HashSet}
import std.time.MonoTime
import mutsumi_schema.common.json.JsonNull
import mutsumi_contract.{ProxySpec, ProxyGroupSpec, XhttpHeaderSpec}
import raana_clash.yaml
import mutsumi_log.log

func isYamlNull(v: Any): Bool {
    if (v is JsonNull) {
        return true
    }
    return false
}

func asString(v: Any): Option<String> {
    if (isYamlNull(v)) {
        return None
    }
    if (v is String) {
        return Some((v as String).getOrThrow())
    }
    if (v is Int64) {
        return Some("${(v as Int64).getOrThrow()}")
    }
    if (v is Bool) {
        return Some("${(v as Bool).getOrThrow()}")
    }
    if (v is Float64) {
        return Some("${(v as Float64).getOrThrow()}")
    }
    return None
}

func asInt64(v: Any, fallback: Int64): Int64 {
    if (isYamlNull(v)) {
        return fallback
    }
    if (v is Int64) {
        return (v as Int64).getOrThrow()
    }
    if (v is Float64) {
        return Int64((v as Float64).getOrThrow())
    }
    if (v is String) {
        return parseIntScalar((v as String).getOrThrow(), fallback)
    }
    return fallback
}

func asBool(v: Any, fallback: Bool): Bool {
    if (isYamlNull(v)) {
        return fallback
    }
    if (v is Bool) {
        return (v as Bool).getOrThrow()
    }
    if (v is Int64) {
        return (v as Int64).getOrThrow() != 0
    }
    if (v is String) {
        return parseBoolScalar((v as String).getOrThrow(), fallback)
    }
    return fallback
}

func parseIntScalar(raw: String, fallback: Int64): Int64 {
    let s = raw.trimAscii()
    if (s.size == 0) {
        return fallback
    }
    let bytes = s.toArray()
    var i: Int64 = 0
    var neg = false
    if (bytes[0] == 45) {
        neg = true
        i = 1
    }
    if (i >= bytes.size) {
        return fallback
    }
    var acc: Int64 = 0
    while (i < bytes.size) {
        let c = bytes[i]
        if (c >= 48 && c <= 57) {
            acc = acc * 10 + Int64(c - 48)
        } else {
            return fallback
        }
        i += 1
    }
    return if (neg) { -acc } else { acc }
}

func parseBoolScalar(raw: String, fallback: Bool): Bool {
    let s = lowerAscii(raw.trimAscii())
    if (s == "true" || s == "yes" || s == "on" || s == "1") {
        return true
    }
    if (s == "false" || s == "no" || s == "off" || s == "0") {
        return false
    }
    return fallback
}

func appendStringList(target: ArrayList<String>, v: Any): Unit {
    if (v is ArrayList<Any>) {
        for (item in (v as ArrayList<Any>).getOrThrow()) {
            if (let Some(s) <- asString(item)) {
                let t = s.trimAscii()
                if (t != "") {
                    target.add(t)
                }
            }
        }
    }
}

func applyStringMap(target: HashMap<String, String>, v: Any): Unit {
    if (v is HashMap<String, Any>) {
        for ((hk, hv) in (v as HashMap<String, Any>).getOrThrow()) {
            if (let Some(s) <- asString(hv)) {
                target.add(hk, s)
            }
        }
    }
}

func applyGeneralField(gen: GeneralIR, key: String, val: Any): Unit {
    if (isYamlNull(val)) {
        return
    }
    if (key == "port") { gen.port = asInt64(val, gen.port) }
    else if (key == "socks-port") { gen.socksPort = asInt64(val, gen.socksPort) }
    else if (key == "redir-port") { gen.redirPort = asInt64(val, gen.redirPort) }
    else if (key == "tproxy-port") { gen.tproxyPort = asInt64(val, gen.tproxyPort) }
    else if (key == "mixed-port") { gen.mixedPort = asInt64(val, gen.mixedPort) }
    else if (key == "allow-lan") { gen.allowLan = asBool(val, gen.allowLan) }
    else if (key == "bind-address") { if (let Some(s) <- asString(val)) { gen.bindAddress = s } }
    else if (key == "mode") { if (let Some(s) <- asString(val)) { gen.mode = lowerAscii(s) } }
    else if (key == "log-level") { if (let Some(s) <- asString(val)) { gen.logLevel = lowerAscii(s) } }
    else if (key == "ipv6") { gen.ipv6 = asBool(val, gen.ipv6) }
    else if (key == "unified-delay") { gen.unifiedDelay = asBool(val, gen.unifiedDelay) }
    else if (key == "tcp-concurrent") { gen.tcpConcurrent = asBool(val, gen.tcpConcurrent) }
    else if (key == "find-process-mode") { if (let Some(s) <- asString(val)) { gen.findProcessMode = lowerAscii(s) } }
    else if (key == "external-controller") { if (let Some(s) <- asString(val)) { gen.externalController = s } }
    else if (key == "external-controller-tls") { if (let Some(s) <- asString(val)) { gen.externalControllerTls = s } }
    else if (key == "external-controller-unix") { if (let Some(s) <- asString(val)) { gen.externalControllerUnix = s } }
    else if (key == "secret") { if (let Some(s) <- asString(val)) { gen.secret = s } }
    else if (key == "interface-name") { if (let Some(s) <- asString(val)) { gen.interfaceName = s } }
    else if (key == "routing-mark") { gen.routingMark = asInt64(val, gen.routingMark) }
}

func applyWsOpts(p: ProxySpec, m: HashMap<String, Any>): Unit {
    p.ws.present = true
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "path") { if (let Some(s) <- asString(v)) { p.ws.path = s } }
        else if (lk == "headers") { applyStringMap(p.ws.headers, v) }
        else if (lk == "max-early-data") { p.ws.maxEarlyData = asInt64(v, p.ws.maxEarlyData) }
        else if (lk == "early-data-header-name") { if (let Some(s) <- asString(v)) { p.ws.earlyDataHeaderName = s } }
        else if (lk == "v2ray-http-upgrade") { p.ws.v2rayHttpUpgrade = asBool(v, p.ws.v2rayHttpUpgrade) }
        else if (lk == "v2ray-http-upgrade-fast-open") { p.ws.v2rayHttpUpgradeFastOpen = asBool(v, p.ws.v2rayHttpUpgradeFastOpen) }
    }
}

func applyGrpcOpts(p: ProxySpec, m: HashMap<String, Any>): Unit {
    p.grpc.present = true
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "grpc-service-name") { if (let Some(s) <- asString(v)) { p.grpc.grpcServiceName = s } }
        else if (lk == "grpc-user-agent") { if (let Some(s) <- asString(v)) { p.grpc.grpcUserAgent = s } }
        else if (lk == "ping-interval") { p.grpc.pingInterval = asInt64(v, p.grpc.pingInterval) }
        else if (lk == "max-connections") { p.grpc.maxConnections = asInt64(v, p.grpc.maxConnections) }
        else if (lk == "min-streams") { p.grpc.minStreams = asInt64(v, p.grpc.minStreams) }
        else if (lk == "max-streams") { p.grpc.maxStreams = asInt64(v, p.grpc.maxStreams) }
    }
}

func applyH2Opts(p: ProxySpec, m: HashMap<String, Any>): Unit {
    p.h2.present = true
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "path") { if (let Some(s) <- asString(v)) { p.h2.path = s } }
        else if (lk == "host") { appendStringList(p.h2.host, v) }
    }
}

func normalizeXhttpPath(raw: String): String {
    let t = raw.trimAscii()
    if (t == "") {
        return "/"
    }
    if (t.startsWith("/")) {
        return t
    }
    return "/${t}"
}

func applyXhttpOpts(p: ProxySpec, m: HashMap<String, Any>): Unit {
    p.xhttp.present = true
    for ((k, v) in m) {
        let lk = lowerAscii(k)
        if (lk == "download-settings" || lk == "downloadsettings") {
            if (!isYamlNull(v)) {
                p.xhttp.hasDownloadSettings = true
            }
            continue
        }
        if (isYamlNull(v)) { continue }
        if (lk == "path") {
            if (let Some(s) <- asString(v)) { p.xhttp.path = normalizeXhttpPath(s) }
        } else if (lk == "host") {
            if (let Some(s) <- asString(v)) { p.xhttp.host = s.trimAscii() }
        } else if (lk == "mode") {
            if (let Some(s) <- asString(v)) { p.xhttp.mode = lowerAscii(s.trimAscii()) }
        } else if (lk == "headers") {
            if (v is HashMap<String, Any>) {
                for ((hk, hv) in (v as HashMap<String, Any>).getOrThrow()) {
                    if (let Some(s) <- asString(hv)) {
                        p.xhttp.headers.add(XhttpHeaderSpec(hk, s))
                    }
                }
            }
        } else if (lk == "no-grpc-header") {
            p.xhttp.noGrpcHeader = asBool(v, p.xhttp.noGrpcHeader)
        } else if (lk == "no-sse-header") {
            p.xhttp.noSseHeader = asBool(v, p.xhttp.noSseHeader)
        } else if (lk == "x-padding-bytes") {
            if (let Some(s) <- asString(v)) { p.xhttp.xPaddingBytes = s.trimAscii() }
        } else if (lk == "sc-max-each-post-bytes") {
            p.xhttp.scMaxEachPostBytes = asInt64(v, p.xhttp.scMaxEachPostBytes)
        } else if (lk == "sc-min-posts-interval-ms") {
            p.xhttp.scMinPostsIntervalMs = asInt64(v, p.xhttp.scMinPostsIntervalMs)
        } else if (lk == "sc-max-buffered-posts") {
            p.xhttp.scMaxBufferedPosts = asInt64(v, p.xhttp.scMaxBufferedPosts)
        } else if (lk == "extra") {
            if (v is HashMap<String, Any>) {
                for ((ek, ev) in (v as HashMap<String, Any>).getOrThrow()) {
                    let elk = lowerAscii(ek)
                    if ((elk == "downloadsettings" || elk == "download-settings") && !isYamlNull(ev)) {
                        p.xhttp.hasDownloadSettings = true
                    } else if (isYamlNull(ev)) {
                        continue
                    } else if (elk == "xpaddingbytes" || elk == "x-padding-bytes") {
                        if (let Some(s) <- asString(ev)) { p.xhttp.xPaddingBytes = s.trimAscii() }
                    } else if (elk == "nogrpcheader" || elk == "no-grpc-header") {
                        p.xhttp.noGrpcHeader = asBool(ev, p.xhttp.noGrpcHeader)
                    } else if (elk == "nosseheader" || elk == "no-sse-header") {
                        p.xhttp.noSseHeader = asBool(ev, p.xhttp.noSseHeader)
                    } else if (elk == "scmaxeachpostbytes" || elk == "sc-max-each-post-bytes") {
                        p.xhttp.scMaxEachPostBytes = asInt64(ev, p.xhttp.scMaxEachPostBytes)
                    } else if (elk == "scminpostsintervalms" || elk == "sc-min-posts-interval-ms") {
                        p.xhttp.scMinPostsIntervalMs = asInt64(ev, p.xhttp.scMinPostsIntervalMs)
                    } else if (elk == "scmaxbufferedposts" || elk == "sc-max-buffered-posts") {
                        p.xhttp.scMaxBufferedPosts = asInt64(ev, p.xhttp.scMaxBufferedPosts)
                    } else if (elk == "headers" && ev is HashMap<String, Any>) {
                        for ((hk, hv) in (ev as HashMap<String, Any>).getOrThrow()) {
                            if (let Some(s) <- asString(hv)) {
                                p.xhttp.headers.add(XhttpHeaderSpec(hk, s))
                            }
                        }
                    }
                }
            }
        }
    }
    if (p.xhttp.mode == "") {
        p.xhttp.mode = "auto"
    }
    if (p.xhttp.path == "") {
        p.xhttp.path = "/"
    }
}

func applyRealityOpts(p: ProxySpec, m: HashMap<String, Any>): Unit {
    p.tls.reality.present = true
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "public-key") { if (let Some(s) <- asString(v)) { p.tls.reality.publicKey = s } }
        else if (lk == "short-id") { if (let Some(s) <- asString(v)) { p.tls.reality.shortId = s } }
        else if (lk == "support-x25519mlkem768") { p.tls.reality.supportX25519MLKEM768 = asBool(v, p.tls.reality.supportX25519MLKEM768) }
    }
}

func applySmuxOpts(p: ProxySpec, m: HashMap<String, Any>): Unit {
    p.smux.present = true
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "enabled") { p.smux.enabled = asBool(v, p.smux.enabled) }
        else if (lk == "protocol") { if (let Some(s) <- asString(v)) { p.smux.protocol = s } }
        else if (lk == "max-connections") { p.smux.maxConnections = asInt64(v, p.smux.maxConnections) }
        else if (lk == "min-streams") { p.smux.minStreams = asInt64(v, p.smux.minStreams) }
        else if (lk == "max-streams") { p.smux.maxStreams = asInt64(v, p.smux.maxStreams) }
        else if (lk == "padding") { p.smux.padding = asBool(v, p.smux.padding) }
        else if (lk == "statistic") { p.smux.statistic = asBool(v, p.smux.statistic) }
        else if (lk == "only-tcp") { p.smux.onlyTcp = asBool(v, p.smux.onlyTcp) }
        else if (lk == "brutal-opts") {
            if (v is HashMap<String, Any>) {
                for ((bk, bv) in (v as HashMap<String, Any>).getOrThrow()) {
                    if (isYamlNull(bv)) { continue }
                    let blk = lowerAscii(bk)
                    if (blk == "enabled") { p.smux.brutal.enabled = asBool(bv, p.smux.brutal.enabled) }
                    else if (blk == "up") { if (let Some(s) <- asString(bv)) { p.smux.brutal.up = s } }
                    else if (blk == "down") { if (let Some(s) <- asString(bv)) { p.smux.brutal.down = s } }
                }
            }
        }
    }
}

func applyPluginOpts(p: ProxySpec, m: HashMap<String, Any>): Unit {
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "mode") { if (let Some(s) <- asString(v)) { p.ssPlugin.mode = s } }
        else if (lk == "host") { if (let Some(s) <- asString(v)) { p.ssPlugin.host = s } }
        else if (lk == "path") { if (let Some(s) <- asString(v)) { p.ssPlugin.path = s } }
        else if (lk == "tls") { p.ssPlugin.tls = asBool(v, p.ssPlugin.tls) }
        else if (lk == "skip-cert-verify") { p.ssPlugin.skipCertVerify = asBool(v, p.ssPlugin.skipCertVerify) }
        else if (lk == "name-cert-verify") { if (let Some(s) <- asString(v)) { p.ssPlugin.nameCertVerify = s } }
        else if (lk == "certificate") { if (let Some(s) <- asString(v)) { p.ssPlugin.certificate = s } }
        else if (lk == "private-key") { if (let Some(s) <- asString(v)) { p.ssPlugin.privateKey = s } }
        else if (lk == "fingerprint") { if (let Some(s) <- asString(v)) { p.ssPlugin.fingerprint = s } }
        else if (lk == "mux") { p.ssPlugin.mux = asBool(v, p.ssPlugin.mux) }
        else if (lk == "headers") { applyStringMap(p.ssPlugin.headers, v) }
        else if (lk == "v2ray-http-upgrade") { p.ssPlugin.v2rayHttpUpgrade = asBool(v, p.ssPlugin.v2rayHttpUpgrade) }
        else if (lk == "v2ray-http-upgrade-fast-open") { p.ssPlugin.v2rayHttpUpgradeFastOpen = asBool(v, p.ssPlugin.v2rayHttpUpgradeFastOpen) }
        else if (lk == "password") { if (let Some(s) <- asString(v)) { p.ssPlugin.password = s } }
        else if (lk == "version") { p.ssPlugin.version = asInt64(v, p.ssPlugin.version) }
        else if (lk == "alpn") { appendStringList(p.ssPlugin.alpn, v) }
    }
}

func parseProxyNode(m: HashMap<String, Any>): ProxySpec {
    let p = ProxySpec()
    for ((k, v) in m) {
        if (k == "<<" || isYamlNull(v)) {
            continue
        }
        let lk = lowerAscii(k)
        // Core identity & auth
        if (lk == "name") { if (let Some(s) <- asString(v)) { p.name = s.trimAscii() } }
        else if (lk == "type") { if (let Some(s) <- asString(v)) { p.proxyType = lowerAscii(s.trimAscii()) } }
        else if (lk == "server") { if (let Some(s) <- asString(v)) { p.server = s.trimAscii() } }
        else if (lk == "port") {
            p.port = asInt64(v, p.port)
            p.hasPort = true
        }
        else if (lk == "uuid") { if (let Some(s) <- asString(v)) { p.uuid = s.trimAscii() } }
        else if (lk == "username") { if (let Some(s) <- asString(v)) { p.username = s } }
        else if (lk == "password") { if (let Some(s) <- asString(v)) { p.password = s } }
        else if (lk == "cipher") { if (let Some(s) <- asString(v)) { p.cipher = s.trimAscii() } }
        else if (lk == "alterid") { p.alterId = asInt64(v, p.alterId) }
        else if (lk == "flow") { if (let Some(s) <- asString(v)) { p.flow = s.trimAscii() } }
        else if (lk == "encryption") { if (let Some(s) <- asString(v)) { p.encryption = s } }
        else if (lk == "network") { if (let Some(s) <- asString(v)) { p.network = lowerAscii(s.trimAscii()) } }
        else if (lk == "udp") {
            p.udp = asBool(v, p.udp)
            p.hasUdp = true
        }
        else if (lk == "packet-addr") { p.packetAddr = asBool(v, p.packetAddr) }
        else if (lk == "xudp") { p.xudp = asBool(v, p.xudp) }
        else if (lk == "packet-encoding") { if (let Some(s) <- asString(v)) { p.packetEncoding = s } }
        else if (lk == "plugin") { if (let Some(s) <- asString(v)) { p.plugin = s } }
        else if (lk == "udp-over-tcp") { p.udpOverTcp = asBool(v, p.udpOverTcp) }
        // Dialer basic options
        else if (lk == "tfo") { p.dialer.tfo = asBool(v, p.dialer.tfo) }
        else if (lk == "mptcp") { p.dialer.mptcp = asBool(v, p.dialer.mptcp) }
        else if (lk == "interface-name") { if (let Some(s) <- asString(v)) { p.dialer.interfaceName = s } }
        else if (lk == "routing-mark") { p.dialer.routingMark = asInt64(v, p.dialer.routingMark) }
        else if (lk == "ip-version") { if (let Some(s) <- asString(v)) { p.dialer.ipVersion = s } }
        else if (lk == "dialer-proxy") { if (let Some(s) <- asString(v)) { p.dialer.dialerProxy = s } }
        // TLS options
        else if (lk == "tls") { p.tls.enabled = asBool(v, p.tls.enabled) }
        else if (lk == "sni" || lk == "servername") { if (let Some(s) <- asString(v)) { p.tls.sni = s.trimAscii() } }
        else if (lk == "alpn") { appendStringList(p.tls.alpn, v) }
        else if (lk == "skip-cert-verify") { p.tls.skipCertVerify = asBool(v, p.tls.skipCertVerify) }
        else if (lk == "name-cert-verify") { if (let Some(s) <- asString(v)) { p.tls.nameCertVerify = s } }
        else if (lk == "fingerprint") { if (let Some(s) <- asString(v)) { p.tls.fingerprint = s } }
        else if (lk == "certificate") { if (let Some(s) <- asString(v)) { p.tls.certificate = s } }
        else if (lk == "private-key") {
            if (let Some(s) <- asString(v)) {
                p.tls.privateKey = s
                p.ssh.privateKey = s
            }
        }
        else if (lk == "client-fingerprint") { if (let Some(s) <- asString(v)) { p.tls.clientFingerprint = s } }
        // Transport & mux sub-maps
        else if (lk == "ws-opts") { if (v is HashMap<String, Any>) { applyWsOpts(p, (v as HashMap<String, Any>).getOrThrow()) } }
        else if (lk == "grpc-opts") { if (v is HashMap<String, Any>) { applyGrpcOpts(p, (v as HashMap<String, Any>).getOrThrow()) } }
        else if (lk == "h2-opts") { if (v is HashMap<String, Any>) { applyH2Opts(p, (v as HashMap<String, Any>).getOrThrow()) } }
        else if (lk == "xhttp-opts" || lk == "splithttp-opts") { if (v is HashMap<String, Any>) { applyXhttpOpts(p, (v as HashMap<String, Any>).getOrThrow()) } }
        else if (lk == "reality-opts") { if (v is HashMap<String, Any>) { applyRealityOpts(p, (v as HashMap<String, Any>).getOrThrow()) } }
        else if (lk == "smux") { if (v is HashMap<String, Any>) { applySmuxOpts(p, (v as HashMap<String, Any>).getOrThrow()) } }
        else if (lk == "headers") {
            let hm = HashMap<String, String>()
            applyStringMap(hm, v)
            p.httpHeaders = Some(hm)
        }
        // Rematch
        else if (lk == "target-rematch-name") { if (let Some(s) <- asString(v)) { p.rematch.targetRematchName = Some(s) } }
        else if (lk == "target-sub-rule") { if (let Some(s) <- asString(v)) { p.rematch.targetSubRule = Some(s) } }
        // SS plugin
        else if (lk == "plugin-opts") { if (v is HashMap<String, Any>) { applyPluginOpts(p, (v as HashMap<String, Any>).getOrThrow()) } }
        // Trojan ss-opts
        else if (lk == "ss-opts") {
            if (v is HashMap<String, Any>) {
                for ((sk, sv) in (v as HashMap<String, Any>).getOrThrow()) {
                    if (isYamlNull(sv)) { continue }
                    let slk = lowerAscii(sk)
                    if (slk == "enabled") { p.trojanSs.enabled = asBool(sv, p.trojanSs.enabled) }
                    else if (slk == "method") { if (let Some(s) <- asString(sv)) { p.trojanSs.method = s } }
                    else if (slk == "password") { if (let Some(s) <- asString(sv)) { p.trojanSs.password = s } }
                }
            }
        }
        // Hysteria2
        else if (lk == "ports") { if (let Some(s) <- asString(v)) { p.hysteria2.ports = s } }
        else if (lk == "hop-interval") { if (let Some(s) <- asString(v)) { p.hysteria2.hopInterval = s } }
        else if (lk == "obfs") {
            if (let Some(s) <- asString(v)) {
                p.hysteria2.obfs = s
                p.ssr.obfs = s
            }
        }
        else if (lk == "obfs-password") { if (let Some(s) <- asString(v)) { p.hysteria2.obfsPassword = s } }
        else if (lk == "obfs-min-packet-size") { p.hysteria2.obfsMinPacketSize = asInt64(v, p.hysteria2.obfsMinPacketSize) }
        else if (lk == "obfs-max-packet-size") { p.hysteria2.obfsMaxPacketSize = asInt64(v, p.hysteria2.obfsMaxPacketSize) }
        else if (lk == "up") { if (let Some(s) <- asString(v)) { p.hysteria2.up = s } }
        else if (lk == "down") { if (let Some(s) <- asString(v)) { p.hysteria2.down = s } }
        // TUIC
        else if (lk == "udp-relay-mode") { if (let Some(s) <- asString(v)) { p.tuic.udpRelayMode = s } }
        else if (lk == "heartbeat-interval") { p.tuic.heartbeatInterval = asInt64(v, p.tuic.heartbeatInterval) }
        else if (lk == "request-timeout") { p.tuic.requestTimeout = asInt64(v, p.tuic.requestTimeout) }
        else if (lk == "max-udp-relay-packet-size") { p.tuic.maxUdpRelayPacketSize = asInt64(v, p.tuic.maxUdpRelayPacketSize) }
        // SSR
        else if (lk == "obfs-param") { if (let Some(s) <- asString(v)) { p.ssr.obfsParam = s } }
        else if (lk == "protocol") { if (let Some(s) <- asString(v)) { p.ssr.protocol = s } }
        else if (lk == "protocol-param") { if (let Some(s) <- asString(v)) { p.ssr.protocolParam = s } }
        // Snell
        else if (lk == "psk") { if (let Some(s) <- asString(v)) { p.snell.psk = s } }
        else if (lk == "userkey") { if (let Some(s) <- asString(v)) { p.snell.userKey = s } }
        else if (lk == "version") { p.snell.version = asInt64(v, p.snell.version) }
        else if (lk == "reuse") { p.snell.reuse = asBool(v, p.snell.reuse) }
        else if (lk == "mode") { if (let Some(s) <- asString(v)) { p.snell.mode = s } }
        else if (lk == "obfs-opts") {
            if (v is HashMap<String, Any>) {
                for ((ok, ov) in (v as HashMap<String, Any>).getOrThrow()) {
                    if (isYamlNull(ov)) { continue }
                    let olk = lowerAscii(ok)
                    if (olk == "mode") { if (let Some(s) <- asString(ov)) { p.snell.obfs.mode = s } }
                    else if (olk == "host") { if (let Some(s) <- asString(ov)) { p.snell.obfs.host = s } }
                }
            }
        }
        // SSH
        else if (lk == "private-key-passphrase") { if (let Some(s) <- asString(v)) { p.ssh.privateKeyPassphrase = s } }
        else if (lk == "host-key") { appendStringList(p.ssh.hostKey, v) }
        else if (lk == "host-key-algorithms") { appendStringList(p.ssh.hostKeyAlgorithms, v) }
        // AnyTLS
        else if (lk == "client-metadata") { if (let Some(s) <- asString(v)) { p.anyTls.clientMetadata = s } }
        else if (lk == "disable-reuse") { p.anyTls.disableReuse = asBool(v, p.anyTls.disableReuse) }
        else if (lk == "idle-session-check-interval") { p.anyTls.idleSessionCheckInterval = asInt64(v, p.anyTls.idleSessionCheckInterval) }
        else if (lk == "idle-session-timeout") { p.anyTls.idleSessionTimeout = asInt64(v, p.anyTls.idleSessionTimeout) }
        else if (lk == "min-idle-session") { p.anyTls.minIdleSession = asInt64(v, p.anyTls.minIdleSession) }
        // TrustTunnel
        else if (lk == "max-connections") { p.trustTunnel.maxConnections = asInt64(v, p.trustTunnel.maxConnections) }
        else if (lk == "min-streams") { p.trustTunnel.minStreams = asInt64(v, p.trustTunnel.minStreams) }
        else if (lk == "max-streams") { p.trustTunnel.maxStreams = asInt64(v, p.trustTunnel.maxStreams) }
        // GostRelay
        else if (lk == "forward") { p.gostRelay.forward = asBool(v, p.gostRelay.forward) }
        else if (lk == "ws") { p.gostRelay.ws = asBool(v, p.gostRelay.ws) }
        else if (lk == "mux") { p.gostRelay.mux = asBool(v, p.gostRelay.mux) }
    }
    return p
}

func parseProxyGroupNode(m: HashMap<String, Any>): ProxyGroupSpec {
    let g = ProxyGroupSpec()
    for ((k, v) in m) {
        if (k == "<<") {
            continue
        }
        let lk = lowerAscii(k)
        // Track deprecated keys even if null (matching upstream config.contains check)
        if (lk == "routing-mark") { g.hasRoutingMark = true; continue }
        if (lk == "interface-name") { g.hasInterfaceName = true; continue }
        if (lk == "dialer-proxy") { g.hasDialerProxy = true; continue }
        if (isYamlNull(v)) {
            continue
        }
        if (lk == "name") { if (let Some(s) <- asString(v)) { g.name = s.trimAscii() } }
        else if (lk == "type") { if (let Some(s) <- asString(v)) { g.groupType = lowerAscii(s.trimAscii()) } }
        else if (lk == "proxies") { appendStringList(g.proxies, v) }
        else if (lk == "use") { appendStringList(g.use, v) }
        else if (lk == "url") { if (let Some(s) <- asString(v)) { g.url = s.trimAscii() } }
        else if (lk == "interval") { g.interval = asInt64(v, g.interval) }
        else if (lk == "timeout") { g.timeout = asInt64(v, g.timeout) }
        else if (lk == "max-failed-times") { g.maxFailedTimes = asInt64(v, g.maxFailedTimes) }
        else if (lk == "empty-fallback") { if (let Some(s) <- asString(v)) { g.emptyFallback = s.trimAscii() } }
        else if (lk == "lazy") { g.lazy = asBool(v, g.lazy) }
        else if (lk == "disable-udp") { g.disableUdp = asBool(v, g.disableUdp) }
        else if (lk == "filter") { if (let Some(s) <- asString(v)) { g.filter = s } }
        else if (lk == "exclude-filter") { if (let Some(s) <- asString(v)) { g.excludeFilter = s } }
        else if (lk == "exclude-type") { if (let Some(s) <- asString(v)) { g.excludeType = s } }
        else if (lk == "expected-status") { if (let Some(s) <- asString(v)) { g.expectedStatus = s } }
        else if (lk == "include-all") { g.includeAll = asBool(v, g.includeAll) }
        else if (lk == "include-all-proxies") { g.includeAllProxies = asBool(v, g.includeAllProxies) }
        else if (lk == "include-all-providers") { g.includeAllProviders = asBool(v, g.includeAllProviders) }
        else if (lk == "hidden") { g.hidden = asBool(v, g.hidden) }
        else if (lk == "icon") { if (let Some(s) <- asString(v)) { g.icon = s } }
        else if (lk == "tolerance") {
            let tv = asInt64(v, Int64(g.tolerance))
            if (tv >= 0 && tv <= 65535) {
                g.tolerance = UInt16(tv)
            }
        }
        else if (lk == "default-selected") { if (let Some(s) <- asString(v)) { g.defaultSelected = s } }
        else if (lk == "strategy") { if (let Some(s) <- asString(v)) { g.strategy = s.trimAscii() } }
        else if (lk == "hash-key") { if (let Some(s) <- asString(v)) { g.hashKey = s } }
    }
    return g
}

func applyDnsMap(dns: DnsIR, m: HashMap<String, Any>): Unit {
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "enable") { dns.enable = asBool(v, dns.enable) }
        else if (lk == "ipv6") { dns.ipv6 = asBool(v, dns.ipv6) }
        else if (lk == "listen") { if (let Some(s) <- asString(v)) { dns.listen = s } }
        else if (lk == "enhanced-mode") { if (let Some(s) <- asString(v)) { dns.enhancedMode = lowerAscii(s) } }
        else if (lk == "fake-ip-range") { if (let Some(s) <- asString(v)) { dns.fakeIpRange = s } }
        else if (lk == "fake-ip-range6") { if (let Some(s) <- asString(v)) { dns.fakeIpRange6 = s } }
        else if (lk == "respect-rules") { dns.respectRules = asBool(v, dns.respectRules) }
        else if (lk == "use-hosts") { dns.useHosts = asBool(v, dns.useHosts) }
        else if (lk == "use-system-hosts") { dns.useSystemHosts = asBool(v, dns.useSystemHosts) }
        else if (lk == "ipv6-timeout") { dns.ipv6Timeout = asInt64(v, dns.ipv6Timeout) }
        else if (lk == "nameserver") { appendStringList(dns.nameserver, v) }
        else if (lk == "fallback") { appendStringList(dns.fallback, v) }
        else if (lk == "default-nameserver") { appendStringList(dns.defaultNameserver, v) }
        else if (lk == "fake-ip-filter") { appendStringList(dns.fakeIpFilter, v) }
    }
}

func applyTunMap(tun: TunIR, m: HashMap<String, Any>): Unit {
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "enable") { tun.enable = asBool(v, tun.enable) }
        else if (lk == "stack") { if (let Some(s) <- asString(v)) { tun.stack = lowerAscii(s) } }
        else if (lk == "device") { if (let Some(s) <- asString(v)) { tun.device = s } }
        else if (lk == "auto-route") { tun.autoRoute = asBool(v, tun.autoRoute) }
        else if (lk == "auto-redirect") { tun.autoRedirect = asBool(v, tun.autoRedirect) }
        else if (lk == "auto-detect-interface") { tun.autoDetectInterface = asBool(v, tun.autoDetectInterface) }
        else if (lk == "mtu") { tun.mtu = asInt64(v, tun.mtu) }
        else if (lk == "strict-route") { tun.strictRoute = asBool(v, tun.strictRoute) }
        else if (lk == "dns-hijack") { appendStringList(tun.dnsHijack, v) }
    }
}

func applySnifferMap(sn: SnifferIR, m: HashMap<String, Any>): Unit {
    for ((k, v) in m) {
        if (isYamlNull(v)) { continue }
        let lk = lowerAscii(k)
        if (lk == "enable") { sn.enable = asBool(v, sn.enable) }
        else if (lk == "force-dns-mapping") { sn.forceDnsMapping = asBool(v, sn.forceDnsMapping) }
        else if (lk == "parse-pure-ip") { sn.parsePureIp = asBool(v, sn.parsePureIp) }
        else if (lk == "override-destination") { sn.overrideDestination = asBool(v, sn.overrideDestination) }
        else if (lk == "force-domain") { appendStringList(sn.forceDomain, v) }
        else if (lk == "skip-domain") { appendStringList(sn.skipDomain, v) }
    }
}

func extractLineNumber(msg: String): Int64 {
    let marker = "line "
    if (let Some(idx) <- msg.indexOf(marker)) {
        let bytes = msg.toArray()
        var p = idx + marker.size
        var acc: Int64 = 0
        var any = false
        while (p < bytes.size && bytes[p] >= 48 && bytes[p] <= 57) {
            acc = acc * 10 + Int64(bytes[p] - 48)
            any = true
            p += 1
        }
        if (any) {
            return acc
        }
    }
    return 0
}

func snippetAroundLine(rawText: String, targetLine: Int64): String {
    if (rawText.size == 0) {
        return ""
    }
    let lines = rawText.split("\n")
    let startIdx: Int64 = if (targetLine > 1) { targetLine - 2 } else { 0 }
    let endIdx: Int64 = if (targetLine > 0 && targetLine < lines.size) { targetLine + 1 } else if (lines.size < 3) { lines.size } else { 3 }
    let sb = StringBuilder()
    var i = startIdx
    while (i < endIdx && i < lines.size) {
        if (sb.size > 0) { sb.append("\n") }
        sb.append("L${i + 1}: ")
        sb.append(redactSensitiveText(lines[i]))
        i += 1
    }
    return sb.toString()
}

func findProxyLine(rawText: String, proxyName: String): Int64 {
    if (proxyName == "" || rawText.size == 0) {
        return 0
    }
    let lines = rawText.split("\n")
    var i: Int64 = 0
    while (i < lines.size) {
        if (lines[i].contains(proxyName)) {
            return i + 1
        }
        i += 1
    }
    return 0
}

func failWithReport(stage: String, location: String, reason: String, rawText: String, lineNo: Int64): (Option<ClashIR>, Option<Exception>) {
    let rep = TranslationReport()
    rep.errorStage = stage
    rep.errorLocation = location
    rep.errorReason = redactSensitiveText(reason)
    rep.errorSnippet = snippetAroundLine(rawText, lineNo)
    SetLatestReport(rep)
    let locPrefix = if (location != "") { "[${stage} @ ${location}] " } else { "[${stage}] " }
    return (None, Some(Exception("${locPrefix}${reason}")))
}

func finalizeProxy(node: ProxySpec, ir: ClashIR, proxyIdx: Int64, rawText: String): Int64 {
    ir.report.totalProxies += 1
    let dispName = if (node.name == "") { "<unnamed>" } else { node.name }
    if (node.network == "splithttp") {
        node.network = "xhttp"
    }
    var skipReason = ""
    if (node.network == "xhttp") {
        if (node.proxyType != "vless") {
            skipReason = "${node.proxyType} outbound network xhttp is not supported"
        } else if (node.xhttp.hasDownloadSettings) {
            skipReason = "vless xhttp download-settings is not supported yet"
        } else {
            let effMode = if (node.xhttp.mode == "") { "auto" } else { lowerAscii(node.xhttp.mode) }
            node.xhttp.mode = effMode
            node.xhttp.present = true
            node.xhttp.path = normalizeXhttpPath(node.xhttp.path)
            if (effMode != "auto" && effMode != "stream-one" && effMode != "packet-up") {
                skipReason = "vless xhttp mode ${effMode} is not supported yet"
            } else if (node.flow != "") {
                let lineNo = findProxyLine(rawText, node.name)
                let locStr = if (lineNo > 0) { "proxies[${proxyIdx}] (line ${lineNo})" } else { "proxies[${proxyIdx}]" }
                let w = "[raana_clash] ${locStr} (${dispName}): xhttp requires empty flow, cleared '${node.flow}'"
                ir.warnings.add(w)
                ir.report.warnings.add(w)
                log.Warnln(w)
                node.flow = ""
            }
        }
    }
    if (skipReason != "") {
        if (node.name != "") {
            ir.skippedProxyNames.add(node.name)
        }
        let lineNo = findProxyLine(rawText, node.name)
        let locStr = if (lineNo > 0) { "proxies[${proxyIdx}] (line ${lineNo})" } else { "proxies[${proxyIdx}]" }
        let w = "[raana_clash] skip unsupported ${locStr} (${dispName}): ${skipReason}"
        ir.warnings.add(w)
        ir.report.warnings.add(w)
        ir.report.skippedProxies.add(SkippedProxyReport(proxyIdx, dispName, node.proxyType, skipReason, line: lineNo))
        log.Warnln(w)
    } else {
        ir.proxies.add(node)
        ir.report.acceptedProxies += 1
    }
    return proxyIdx + 1
}

// Single-pass strongly-typed ClashIR builder over the repository's standard YAML AST parser
// (zero whole-document structure.Decoder reflection, full YAML 1.2 block/flow/anchor/null support).
public func parseClashIR(buf: Array<Byte>): (Option<ClashIR>, Option<Exception>) {
    let t0 = MonoTime.now()
    if (buf.size == 0) {
        return failWithReport("yaml_input", "root", "empty yaml config", "", 0)
    }
    let rawText = stripUtf8BomAndNormalizeEol(buf)
    if (rawText.startsWith(AgeArmorHeader)) {
        return failWithReport("yaml_decrypt", "line 1", "decrypt config error: age decrypt not supported", "", 1)
    }
    // Strip YAML directive lines (e.g. %YAML 1.2) which raana_clash.yaml does not consume.
    let cleanedSb = StringBuilder()
    var skippingDirectives = true
    var directiveLines: Int64 = 0
    for (ln in rawText.split("\n")) {
        let tr = ln.trimAscii()
        if (skippingDirectives && tr.startsWith("%")) {
            directiveLines += 1
            continue
        }
        if (tr.size > 0) {
            skippingDirectives = false
        }
        cleanedSb.append(ln)
        cleanedSb.append("\n")
    }
    let text = cleanedSb.toString()
    // FastExtractRules：顶层 rules 块序列单次流式收集（跳过逐行 YLine/Any 装箱与二遍拷贝）；
    // 结构复杂时返回 None，无缝回退通用 YAML 解析器。
    var parseText = text
    var fastRules: Option<ArrayList<String>> = None
    if (let Some((ft, fr)) <- yaml.FastExtractRules(text)) {
        parseText = ft
        fastRules = Some(fr)
    }

    let rootAny: Any
    try {
        rootAny = yaml.Unmarshal(parseText)
    } catch (e: Exception) {
        let errLine = extractLineNumber(e.message)
        let origLine = if (errLine > 0) { errLine + directiveLines } else { 0 }
        let loc = if (origLine > 0) { "line ${origLine}" } else { "document" }
        return failWithReport("yaml_parse", loc, "yaml syntax error: ${e.message}", rawText, origLine)
    }

    if (isYamlNull(rootAny)) {
        return (Some(ClashIR()), None)
    }
    if (!(rootAny is HashMap<String, Any>)) {
        return failWithReport("yaml_schema", "root", "yaml syntax error: expected mapping at document root", rawText, 1 + directiveLines)
    }
    let root = (rootAny as HashMap<String, Any>).getOrThrow()

    let ir = ClashIR()
    var proxyIdx: Int64 = 0
    if (let Some(fr) <- fastRules) {
        for (r in fr) {
            ir.rules.add(r)
        }
    }

    for ((rawKey, val) in root) {
        var onlyColons = (rawKey.size > 0)
        for (kb in rawKey.toArray()) {
            if (kb != 58) {
                onlyColons = false
                break
            }
        }
        if (onlyColons) {
            let lineNo = findProxyLine(rawText, rawKey)
            let loc = if (lineNo > 0) { "line ${lineNo} key '${rawKey}'" } else { "key '${rawKey}'" }
            return failWithReport("yaml_schema", loc, "yaml syntax error: invalid top-level key '${rawKey}'", rawText, lineNo)
        }
        let (key, renamed) = mapLegacyTopLevelKey(rawKey)
        if (renamed) {
            ir.normalizedAliases.add("${rawKey}->${key}")
        }
        if (isYamlNull(val)) {
            continue
        }
        if (key == "rules") {
            appendStringList(ir.rules, val)
        } else if (key == "proxies") {
            if (val is ArrayList<Any>) {
                for (item in (val as ArrayList<Any>).getOrThrow()) {
                    if (item is HashMap<String, Any>) {
                        let node = parseProxyNode((item as HashMap<String, Any>).getOrThrow())
                        proxyIdx = finalizeProxy(node, ir, proxyIdx, rawText)
                    }
                }
            }
        } else if (key == "proxy-groups") {
            if (val is ArrayList<Any>) {
                for (item in (val as ArrayList<Any>).getOrThrow()) {
                    if (item is HashMap<String, Any>) {
                        ir.proxyGroups.add(parseProxyGroupNode((item as HashMap<String, Any>).getOrThrow()))
                    }
                }
            }
        } else if (key == "proxy-providers") {
            if (val is HashMap<String, Any>) {
                for ((pn, pv) in (val as HashMap<String, Any>).getOrThrow()) {
                    if (pv is HashMap<String, Any>) {
                        ir.proxyProviders.add(pn, parseProxyProviderNode(pn, (pv as HashMap<String, Any>).getOrThrow()))
                    }
                }
            }
        } else if (key == "rule-providers") {
            if (val is HashMap<String, Any>) {
                for ((rn, rv) in (val as HashMap<String, Any>).getOrThrow()) {
                    if (rv is HashMap<String, Any>) {
                        ir.ruleProviders.add(rn, parseRuleProviderNode(rn, (rv as HashMap<String, Any>).getOrThrow()))
                    }
                }
            }
        } else if (key == "listeners") {
            if (val is ArrayList<Any>) {
                for (item in (val as ArrayList<Any>).getOrThrow()) {
                    if (item is HashMap<String, Any>) {
                        ir.listeners.add(parseListenerNode((item as HashMap<String, Any>).getOrThrow()))
                    }
                }
            }
        } else if (key == "ss-config") {
            if (let Some(s) <- asString(val)) {
                ir.general.shadowSocksConfig = s
                ir.shadowSocksSpec = parseShadowsocksConfigSpec(s)
            }
        } else if (key == "vmess-config") {
            if (let Some(s) <- asString(val)) {
                ir.general.vmessConfig = s
            }
        } else if (key == "dns") {
            if (val is HashMap<String, Any>) {
                applyDnsMap(ir.dns, (val as HashMap<String, Any>).getOrThrow())
            }
        } else if (key == "tun") {
            if (val is HashMap<String, Any>) {
                applyTunMap(ir.tun, (val as HashMap<String, Any>).getOrThrow())
            }
        } else if (key == "sniffer") {
            if (val is HashMap<String, Any>) {
                applySnifferMap(ir.sniffer, (val as HashMap<String, Any>).getOrThrow())
            }
        } else if (key == "tls") {
            if (val is HashMap<String, Any>) {
                let tm = (val as HashMap<String, Any>).getOrThrow()
                if (let Some(v) <- tm.get("custom-certificates")) {
                    let tmpList = ArrayList<String>()
                    appendStringList(tmpList, v)
                    for (item in tmpList) {
                        if (item.trimAscii().size > 0) {
                            ir.tls.CustomTrustCert.add(item)
                        }
                    }
                }
                if (let Some(v) <- tm.get("custom-certifactes")) {
                    let tmpList = ArrayList<String>()
                    appendStringList(tmpList, v)
                    for (item in tmpList) {
                        if (item.trimAscii().size > 0) {
                            ir.tls.CustomTrustCert.add(item)
                        }
                    }
                }
            }
        } else if (key == "hosts") {
            if (val is HashMap<String, Any>) {
                for ((hk, hv) in (val as HashMap<String, Any>).getOrThrow()) {
                    if (let Some(s) <- asString(hv)) {
                        ir.hosts.add(HostEntryIR(hk, s))
                    }
                }
            }
        } else {
            applyGeneralField(ir.general, key, val)
        }
    }

    // Prune skipped proxy references, dangling references, self-refs, duplicates, and break cycles.
    sanitizeProxyGroupsAndBreakCycles(ir)

    ir.report.parseDurationUs = (MonoTime.now() - t0).toNanoseconds() / 1000
    return (Some(ir), None)
}

func dfsBreakGroupCycles(
    name: String,
    groupMap: HashMap<String, ProxyGroupSpec>,
    state: HashMap<String, Int64>,
    ir: ClashIR
): Unit {
    state.add(name, 1) // visiting
    if (let Some(cur) <- groupMap.get(name)) {
        let kept = ArrayList<String>()
        var removedCount: Int64 = 0
        for (ref in cur.proxies) {
            if (groupMap.contains(ref)) {
                let st = state.get(ref) ?? 0
                if (st == 1) {
                    removedCount += 1
                    let w = "[raana_clash] break ProxyGroup cycle: removed '${ref}' from '${name}'"
                    ir.warnings.add(w)
                    ir.report.warnings.add(w)
                    log.Warnln(w)
                    continue
                }
                if (st == 0) {
                    dfsBreakGroupCycles(ref, groupMap, state, ir)
                }
            }
            kept.add(ref)
        }
        if (removedCount > 0) {
            var fallbackDirect = false
            if (kept.size == 0) {
                kept.add("DIRECT")
                fallbackDirect = true
                let w = "[raana_clash] proxy group '${name}' became empty after cycle breaking, falling back to DIRECT"
                ir.warnings.add(w)
                ir.report.warnings.add(w)
                log.Warnln(w)
            }
            ir.report.prunedGroups.add(PrunedGroupReport(name, removedCount, fallbackDirect))
            cur.proxies = kept
        }
    }
    state.add(name, 2) // done
}

func sanitizeProxyGroupsAndBreakCycles(ir: ClashIR): Unit {
    // 0. Build full valid symbol table: acceptedProxies ∪ allGroupNames ∪ built-in outbounds.
    let validSymbols = HashSet<String>()
    validSymbols.add("DIRECT")
    validSymbols.add("REJECT")
    validSymbols.add("REJECT-DROP")
    validSymbols.add("COMPATIBLE")
    validSymbols.add("PASS")
    validSymbols.add("PASS-RULE")
    for (p in ir.proxies) {
        if (p.name != "") {
            validSymbols.add(p.name)
        }
    }
    let groupMap = HashMap<String, ProxyGroupSpec>()
    for (g in ir.proxyGroups) {
        if (g.name != "" && !groupMap.contains(g.name)) {
            groupMap.add(g.name, g)
            validSymbols.add(g.name)
        }
    }

    // 1. Deduplicate, remove self-references, skipped refs, and dangling refs (preserving order).
    for (g in ir.proxyGroups) {
        if (g.proxies.size > 0) {
            let seen = HashSet<String>()
            let kept = ArrayList<String>()
            var removed: Int64 = 0
            let hasProviders = (g.use.size > 0)
            for (ref in g.proxies) {
                if (ref == g.name && g.name != "") {
                    removed += 1
                    let w = "[raana_clash] remove self-reference '${ref}' from ProxyGroup '${g.name}'"
                    ir.warnings.add(w)
                    ir.report.warnings.add(w)
                    log.Warnln(w)
                    continue
                }
                if (ir.skippedProxyNames.contains(ref)) {
                    removed += 1
                    let w = "[raana_clash] prune skipped proxy '${ref}' from ProxyGroup '${g.name}'"
                    ir.warnings.add(w)
                    ir.report.warnings.add(w)
                    log.Warnln(w)
                    continue
                }
                if (!hasProviders && !validSymbols.contains(ref)) {
                    removed += 1
                    let w = "[raana_clash] prune dangling ref '${ref}' from ProxyGroup '${g.name}'"
                    ir.warnings.add(w)
                    ir.report.warnings.add(w)
                    log.Warnln(w)
                    continue
                }
                if (seen.contains(ref)) {
                    continue
                }
                seen.add(ref)
                kept.add(ref)
            }
            if (removed > 0) {
                var fallbackDirect = false
                if (kept.size == 0) {
                    kept.add("DIRECT")
                    fallbackDirect = true
                }
                ir.report.prunedGroups.add(PrunedGroupReport(g.name, removed, fallbackDirect))
            }
            g.proxies = kept
        }
    }

    // 2. Break any remaining directed cycles deterministically using 3-color DFS (diamond-safe).
    let state = HashMap<String, Int64>()
    for (g in ir.proxyGroups) {
        if (g.name != "" && (state.get(g.name) ?? 0) == 0) {
            dfsBreakGroupCycles(g.name, groupMap, state, ir)
        }
    }
}
