package mutsumi_schema.common.convert

import mutsumi_contract.ProxySpec
import mutsumi_base.common.url
import mutsumi_base.common.utils
import std.collection.ArrayList
import std.collection.HashMap

func idxOf(s: String, sub: String): Int64 {
    let r = s.indexOf(sub)
    match (r) {
        case Some(v) =>
            return v
        case None =>
            return -1
    }
}

func lastIdxOf(s: String, sub: String): Int64 {
    let r = s.lastIndexOf(sub)
    match (r) {
        case Some(v) =>
            return v
        case None =>
            return -1
    }
}

func getStr(m: HashMap<String, Any>, k: String): Option<String> {
    let v = m.get(k)
    if (let Some(x) <- v) {
        let s = x as String
        if (let Some(ss) <- s) {
            return Some(ss)
        }
    }
    return None
}

func parseBoolStrict(s: String): Option<Bool> {
    if (s == "1" || s == "t" || s == "T" || s == "true" || s == "TRUE" || s == "True") {
        return Some(true)
    }
    if (s == "0" || s == "f" || s == "F" || s == "false" || s == "FALSE" || s == "False") {
        return Some(false)
    }
    return None
}

func parseBoolLoose(s: String): Bool {
    let b = parseBoolStrict(s)
    if (let Some(v) <- b) {
        return v
    }
    return false
}

func atoi(s: String): Option<Int64> {
    if (s.size == 0) {
        return None
    }
    let b = s.toArray()
    var i = 0
    var neg = false
    if (b[0] == 0x2d) {
        neg = true
        i = 1
    }
    if (i >= b.size) {
        return None
    }
    var v: Int64 = 0
    while (i < b.size) {
        if (b[i] < 0x30 || b[i] > 0x39) {
            return None
        }
        let d = Int64(b[i] - 0x30)
        if (v > (Int64.Max - d) / 10) {
            return None
        }
        v = v * 10 + d
        i += 1
    }
    if (neg) {
        v = -v
    }
    return Some(v)
}

func indexAny(s: String, chars: String): Int64 {
    let b = s.toArray()
    let set = chars.toArray()
    for (i in 0..b.size) {
        for (j in 0..set.size) {
            if (b[i] == set[j]) {
                return i
            }
        }
    }
    return -1
}

func containsAny(s: String, chars: String): Bool {
    return indexAny(s, chars) >= 0
}

func cutStr(s: String, sep: String): (String, String, Bool) {
    let i = idxOf(s, sep)
    if (i < 0) {
        return (s, "", false)
    }
    return (s[0..i], s[(i + sep.size)..s.size], true)
}

func trimRightSpaceCr(s: String): String {
    let b = s.toArray()
    var e = b.size
    while (e > 0 && (b[e - 1] == 0x20 || b[e - 1] == 0x0d)) {
        e -= 1
    }
    return utils.SafeFromUtf8(b[0..e])
}

func pathUnescapeOrEmpty(s: String): String {
    try {
        return url.PathUnescape(s)
    } catch (e: Exception) {
        return ""
    }
}

func userInfoString(u: url.URL): String {
    if (let Some(ui) <- u.user) {
        return ui.String()
    }
    return ""
}

func splitHysteria2Ports(line: String): (String, String) {
    let i = idxOf(line, "://")
    if (i < 0) {
        return (line, "")
    }
    let head = line[0..(i + 3)]
    let rest = line[(i + 3)..line.size]
    var auth = rest
    var tail = ""
    let j = indexAny(rest, "/?#")
    if (j >= 0) {
        auth = rest[0..j]
        tail = rest[j..rest.size]
    }
    var userinfo = ""
    let at = lastIdxOf(auth, "@")
    if (at >= 0) {
        userinfo = auth[0..(at + 1)]
        auth = auth[(at + 1)..auth.size]
    }
    let colon = lastIdxOf(auth, ":")
    // 冒号落在 "]" 之前说明它是 IPv6 字面量内部的冒号，而非端口分隔符
    // （上游 4b229ff6：仅此时放弃，保留 [v6]:port-range 的跳跃端口）。
    if (colon < 0 || colon < lastIdxOf(auth, "]")) {
        return (line, "")
    }
    let host = auth[0..colon]
    let ports = auth[(colon + 1)..auth.size]
    if (!containsAny(ports, ",-")) {
        return (line, "")
    }
    var first = ports
    let k = indexAny(ports, ",-")
    if (k >= 0) {
        first = ports[0..k]
    }
    if (first == "") {
        return (line, "")
    }
    return (head + userinfo + host + ":" + first + tail, ports)
}

func handleVShareLink(names: HashMap<String, Int64>, u: url.URL, scheme: String, spec: ProxySpec): Unit {
    let query = u.Query()
    spec.name = uniqueName(names, u.fragment)
    if (u.Hostname() == "") {
        throw IllegalArgumentException("url.Hostname() is empty")
    }
    if (u.Port() == "") {
        throw IllegalArgumentException("url.Port() is empty")
    }
    spec.proxyType = scheme
    spec.server = u.Hostname()
    if (let Some(pn) <- atoi(u.Port())) {
        spec.port = pn
        spec.hasPort = true
    }
    if (let Some(ui) <- u.user) {
        spec.uuid = ui.username
    }
    spec.udp = true
    spec.hasUdp = true
    let tls = utils.ToLower(query.Get("security"))
    if (tls.endsWith("tls") || tls == "reality") {
        spec.tls.enabled = true
        let fingerprint = query.Get("fp")
        spec.tls.clientFingerprint = if (fingerprint == "") { "chrome" } else { fingerprint }
        let alpn = query.Get("alpn")
        if (alpn != "") {
            spec.tls.alpn = ArrayList<String>(alpn.split(","))
        }
        let pcs = query.Get("pcs")
        if (pcs != "") {
            spec.tls.fingerprint = pcs
        }
    }
    let sni = query.Get("sni")
    if (sni != "") {
        spec.tls.sni = sni
    }
    let realityPublicKey = query.Get("pbk")
    if (realityPublicKey != "") {
        spec.tls.reality.present = true
        spec.tls.reality.publicKey = realityPublicKey
        spec.tls.reality.shortId = query.Get("sid")
        let value = query.Get("support-x25519mlkem768")
        if (value != "") {
            if (let Some(v) <- parseBoolStrict(value)) {
                spec.tls.reality.supportX25519MLKEM768 = v
            }
        }
    }
    let packetEncoding = query.Get("packetEncoding")
    if (packetEncoding == "none") {
    } else if (packetEncoding == "packet") {
        spec.packetAddr = true
    } else {
        spec.xudp = true
    }
    var network = utils.ToLower(query.Get("type"))
    if (network == "") {
        network = "tcp"
    }
    let fakeType = utils.ToLower(query.Get("headerType"))
    if (network == "tcp" && fakeType == "http") {
        network = "http"
    } else if (network == "http") {
        network = "h2"
    }
    spec.network = network
    if (network == "h2") {
        spec.h2.present = true
        let path = query.Get("path")
        spec.h2.path = if (path != "") { path } else { "/" }
        let host = query.Get("host")
        if (host != "") {
            spec.h2.host = ArrayList<String>([host])
        }
    } else if (network == "ws" || network == "httpupgrade") {
        spec.ws.present = true
        spec.ws.headers.add("User-Agent", RandUserAgent())
        spec.ws.headers.add("Host", query.Get("host"))
        spec.ws.path = query.Get("path")
        if (network == "httpupgrade") {
            spec.network = "ws"
            spec.ws.v2rayHttpUpgrade = true
        }
        let earlyData = query.Get("ed")
        if (earlyData != "") {
            if (let Some(v) <- atoi(earlyData)) {
                if (network == "ws") {
                    spec.ws.maxEarlyData = v
                    spec.ws.earlyDataHeaderName = "Sec-WebSocket-Protocol"
                } else if (network == "httpupgrade") {
                    spec.ws.v2rayHttpUpgradeFastOpen = true
                }
            } else {
                throw IllegalArgumentException("bad WebSocket max early data size")
            }
        }
        let earlyDataHeader = query.Get("eh")
        if (earlyDataHeader != "") {
            spec.ws.earlyDataHeaderName = earlyDataHeader
        }
    } else if (network == "grpc") {
        spec.grpc.present = true
        spec.grpc.grpcServiceName = query.Get("serviceName")
    } else if (network == "xhttp" || network == "splithttp") {
        spec.network = "xhttp"
        spec.xhttp.present = true
        let path = query.Get("path")
        spec.xhttp.path = if (path != "") { path } else { "/" }
        let host = query.Get("host")
        if (host != "") {
            spec.xhttp.host = host
        }
        let mode = utils.ToLower(query.Get("mode"))
        spec.xhttp.mode = if (mode != "") { mode } else { "auto" }
        let extra = query.Get("extra")
        if (extra != "") {
            if (extra.contains("downloadSettings") || extra.contains("download-settings")) {
                spec.xhttp.hasDownloadSettings = true
            }
        }
    }
}
