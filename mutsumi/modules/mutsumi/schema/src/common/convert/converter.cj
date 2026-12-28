package mutsumi_schema.common.convert

import mutsumi_base.common.base64.RawStdEncoding
import mutsumi_base.common.base64.RawURLEncoding
import mutsumi_base.common.base64.StdEncoding
import mutsumi_contract.ProxySpec
import mutsumi_schema.common.json
import mutsumi_log.log
import mutsumi_base.common.url
import mutsumi_base.common.utils
import std.collection.ArrayList
import std.collection.HashMap

func parseURLOrNull(s: String): Option<url.URL> {
    try {
        return Some(url.Parse(s))
    } catch (_: Exception) {
        return None
    }
}

func parseQueryOrNull(s: String): Option<url.Values> {
    try {
        return Some(url.ParseQuery(s))
    } catch (_: Exception) {
        return None
    }
}

func tryDecodeBase64OrNull(buf: Array<Byte>): Option<Array<Byte>> {
    try {
        return Some(tryDecodeBase64(buf))
    } catch (_: Exception) {
        return None
    }
}

func anyIsStr(m: HashMap<String, Any>, k: String, expect: String): Bool {
    if (let Some(x) <- m.get(k)) {
        if (let Some(ss) <- (x as String)) {
            return ss == expect
        }
    }
    return false
}

func setSpecPort(spec: ProxySpec, portStr: String, fallback: Int64): Unit {
    if (portStr != "") {
        if (let Some(pn) <- atoi(portStr)) {
            spec.port = pn
            spec.hasPort = true
            return
        }
    }
    if (fallback > 0) {
        spec.port = fallback
        spec.hasPort = true
    }
}

func getIntOrStr(m: HashMap<String, Any>, k: String): Option<Int64> {
    if (let Some(x) <- m.get(k)) {
        if (let Some(n) <- (x as Int64)) {
            return Some(n)
        }
        if (let Some(f) <- (x as Float64)) {
            return Some(Int64(f))
        }
        if (let Some(s) <- (x as String)) {
            return atoi(s)
        }
    }
    return None
}

func uniqueName(names: HashMap<String, Int64>, name: String): String {
    if (let Some(index) <- names.get(name)) {
        let newIndex = index + 1
        names.add(name, newIndex)
        var suffix = newIndex.toString()
        if (newIndex < 10) {
            suffix = "0" + suffix
        }
        return name + "-" + suffix
    }
    names.add(name, 0)
    return name
}

public func ConvertsV2Ray(buf: Array<Byte>): ArrayList<ProxySpec> {
    let data = DecodeBase64(buf)
    let dataStr = utils.SafeFromUtf8(data)
    let rawLines = dataStr.split("\n")
    let proxies = ArrayList<ProxySpec>()
    let names = HashMap<String, Int64>()
    for (raw in rawLines) {
        let line = trimRightSpaceCr(raw)
        if (line == "") {
            continue
        }
        let (schemeRaw, body, found) = cutStr(line, "://")
        if (!found) {
            continue
        }
        let scheme = utils.ToLower(schemeRaw)
        match (scheme) {
            case "hysteria" =>
                if (let Some(urlHysteria) <- parseURLOrNull(line)) {
                    let query = urlHysteria.Query()
                    let spec = ProxySpec()
                    spec.name = uniqueName(names, urlHysteria.fragment)
                    spec.proxyType = scheme
                    spec.server = urlHysteria.Hostname()
                    setSpecPort(spec, urlHysteria.Port(), 0)
                    spec.tls.sni = query.Get("peer")
                    spec.hysteria2.obfs = query.Get("obfs")
                    let alpn = query.Get("alpn")
                    if (alpn != "") {
                        spec.tls.alpn = ArrayList<String>(alpn.split(","))
                    }
                    spec.password = query.Get("auth")
                    spec.ssr.protocol = query.Get("protocol")
                    var up = query.Get("up")
                    var down = query.Get("down")
                    if (up == "") { up = query.Get("upmbps") }
                    if (down == "") { down = query.Get("downmbps") }
                    spec.hysteria2.down = down
                    spec.hysteria2.up = up
                    spec.tls.skipCertVerify = parseBoolLoose(query.Get("insecure"))
                    proxies.add(spec)
                }
            case "hysteria2" | "hy2" | "hysteria2+realm" | "hy2+realm" =>
                let realmMode = scheme.endsWith("+realm")
                let (hopLine, ports) = splitHysteria2Ports(line)
                if (let Some(urlHysteria2) <- parseURLOrNull(hopLine)) {
                    let query = urlHysteria2.Query()
                    let spec = ProxySpec()
                    spec.name = uniqueName(names, urlHysteria2.fragment)
                    spec.proxyType = "hysteria2"
                    spec.server = urlHysteria2.Hostname()
                    setSpecPort(spec, urlHysteria2.Port(), 443)
                    if (ports != "") {
                        spec.hysteria2.ports = ports
                    }
                    spec.hysteria2.obfs = query.Get("obfs")
                    spec.hysteria2.obfsPassword = query.Get("obfs-password")
                    spec.tls.sni = query.Get("sni")
                    spec.tls.skipCertVerify = parseBoolLoose(query.Get("insecure"))
                    let alpn = query.Get("alpn")
                    if (alpn != "") {
                        spec.tls.alpn = ArrayList<String>(alpn.split(","))
                    }
                    spec.tls.fingerprint = query.Get("pinSHA256")
                    spec.hysteria2.down = query.Get("down")
                    spec.hysteria2.up = query.Get("up")
                    if (realmMode) {
                        let auth = query.Get("auth")
                        if (auth != "") {
                            spec.password = auth
                        }
                    } else {
                        let auth = userInfoString(urlHysteria2)
                        if (auth != "") {
                            spec.password = pathUnescapeOrEmpty(auth)
                        }
                    }
                    proxies.add(spec)
                }
            case "tuic" =>
                if (let Some(urlTUIC) <- parseURLOrNull(line)) {
                    let query = urlTUIC.Query()
                    let spec = ProxySpec()
                    spec.name = uniqueName(names, urlTUIC.fragment)
                    spec.proxyType = scheme
                    spec.server = urlTUIC.Hostname()
                    setSpecPort(spec, urlTUIC.Port(), 0)
                    spec.udp = true
                    spec.hasUdp = true
                    var userStr = ""
                    var password = ""
                    var hasPassword = false
                    if (let Some(ui) <- urlTUIC.user) {
                        userStr = ui.Username()
                        let (p, ok) = ui.Password()
                        password = p
                        hasPassword = ok
                    }
                    if (hasPassword) {
                        spec.uuid = userStr
                        spec.password = password
                    } else {
                        spec.password = userStr
                    }
                    let alpn = query.Get("alpn")
                    if (alpn != "") {
                        spec.tls.alpn = ArrayList<String>(alpn.split(","))
                    }
                    let sni = query.Get("sni")
                    if (sni != "") {
                        spec.tls.sni = sni
                    }
                    let udpRelayMode = query.Get("udp_relay_mode")
                    if (udpRelayMode != "") {
                        spec.tuic.udpRelayMode = udpRelayMode
                    }
                    proxies.add(spec)
                }
            case "trojan" =>
                if (let Some(urlTrojan) <- parseURLOrNull(line)) {
                    let query = urlTrojan.Query()
                    let spec = ProxySpec()
                    spec.name = uniqueName(names, urlTrojan.fragment)
                    spec.proxyType = scheme
                    spec.server = urlTrojan.Hostname()
                    setSpecPort(spec, urlTrojan.Port(), 0)
                    if (let Some(ui) <- urlTrojan.user) {
                        spec.password = ui.Username()
                    }
                    spec.udp = true
                    spec.hasUdp = true
                    spec.tls.skipCertVerify = parseBoolLoose(query.Get("allowInsecure"))
                    let sni = query.Get("sni")
                    if (sni != "") {
                        spec.tls.sni = sni
                    }
                    let alpn = query.Get("alpn")
                    if (alpn != "") {
                        spec.tls.alpn = ArrayList<String>(alpn.split(","))
                    }
                    let network = utils.ToLower(query.Get("type"))
                    if (network != "") {
                        spec.network = network
                    }
                    match (network) {
                        case "ws" | "httpupgrade" =>
                            spec.ws.present = true
                            spec.ws.headers.add("User-Agent", RandUserAgent())
                            spec.ws.path = query.Get("path")
                            if (network == "httpupgrade") {
                                spec.network = "ws"
                                spec.ws.v2rayHttpUpgrade = true
                            }
                        case "grpc" =>
                            spec.grpc.present = true
                            spec.grpc.grpcServiceName = query.Get("serviceName")
                        case _ => ()
                    }
                    let fingerprint = query.Get("fp")
                    spec.tls.clientFingerprint = if (fingerprint == "") { "chrome" } else { fingerprint }
                    let pcs = query.Get("pcs")
                    if (pcs != "") {
                        spec.tls.fingerprint = pcs
                    }
                    proxies.add(spec)
                }
            case "vless" =>
                if (let Some(urlVLess) <- parseURLOrNull(line)) {
                    if (let Some(dh) <- tryDecodeBase64OrNull(urlVLess.host.toArray())) {
                        urlVLess.host = utils.SafeFromUtf8(dh)
                    }
                    let query = urlVLess.Query()
                    let spec = ProxySpec()
                    var handleOK = true
                    try {
                        handleVShareLink(names, urlVLess, scheme, spec)
                    } catch (e: Exception) {
                        log.Warnln("error:" + e.message + " line:" + line)
                        handleOK = false
                    }
                    if (handleOK) {
                        let flow = query.Get("flow")
                        if (flow != "") {
                            spec.flow = utils.ToLower(flow)
                        }
                        let encryption = query.Get("encryption")
                        if (encryption != "") {
                            spec.encryption = encryption
                        }
                        proxies.add(spec)
                    }
                }
            case "vmess" =>
                var dcOpt: Option<Array<Byte>> = None
                try {
                    dcOpt = Some(tryDecodeBase64(body.toArray()))
                } catch (_: Exception) {
                    dcOpt = None
                }
                if (let Some(dc) <- dcOpt) {
                    var valuesOpt: Option<HashMap<String, Any>> = None
                    try {
                        let parsed = json.ParseFirst(utils.SafeFromUtf8(dc))
                        if (let Some(mm) <- (parsed as HashMap<String, Any>)) {
                            valuesOpt = Some(mm)
                        }
                    } catch (_: Exception) {
                        valuesOpt = None
                    }
                    if (let Some(values) <- valuesOpt) {
                        if (let Some(tempName) <- getStr(values, "ps")) {
                            let spec = ProxySpec()
                            spec.name = uniqueName(names, tempName)
                            spec.proxyType = scheme
                            if (let Some(s) <- getStr(values, "add")) {
                                spec.server = s
                            }
                            if (let Some(p) <- getIntOrStr(values, "port")) {
                                spec.port = p
                                spec.hasPort = true
                            }
                            if (let Some(i) <- getStr(values, "id")) {
                                spec.uuid = i
                            }
                            if (let Some(aid) <- getIntOrStr(values, "aid")) {
                                spec.alterId = aid
                            }
                            spec.udp = true
                            spec.hasUdp = true
                            spec.xudp = true
                            spec.tls.enabled = false
                            spec.tls.skipCertVerify = false
                            spec.cipher = "auto"
                            if (let Some(cipher) <- getStr(values, "scy")) {
                                if (cipher != "") { spec.cipher = cipher }
                            }
                            if (let Some(sniStr) <- getStr(values, "sni")) {
                                if (sniStr != "") { spec.tls.sni = sniStr }
                            }
                            var network = ""
                            if (let Some(net) <- getStr(values, "net")) {
                                network = utils.ToLower(net)
                                if (anyIsStr(values, "type", "http")) {
                                    network = "http"
                                } else if (network == "http") {
                                    network = "h2"
                                }
                                spec.network = network
                            }
                            if (let Some(tlsRaw) <- getStr(values, "tls")) {
                                if (utils.ToLower(tlsRaw).endsWith("tls")) {
                                    spec.tls.enabled = true
                                }
                                if (let Some(alpn) <- getStr(values, "alpn")) {
                                    spec.tls.alpn = ArrayList<String>(alpn.split(","))
                                }
                            }
                            match (network) {
                                case "h2" =>
                                    spec.h2.present = true
                                    spec.h2.path = "/"
                                    if (let Some(pathStr) <- getStr(values, "path")) {
                                        if (pathStr != "") { spec.h2.path = pathStr }
                                    }
                                    if (let Some(host) <- getStr(values, "host")) {
                                        if (host != "") { spec.h2.host = ArrayList<String>([host]) }
                                    }
                                case "ws" | "httpupgrade" =>
                                    spec.ws.present = true
                                    spec.ws.path = "/"
                                    if (network == "httpupgrade") {
                                        spec.network = "ws"
                                        spec.ws.v2rayHttpUpgrade = true
                                    }
                                    if (let Some(host) <- getStr(values, "host")) {
                                        if (host != "") { spec.ws.headers.add("Host", host) }
                                    }
                                    var wsPath = ""
                                    if (let Some(pathStr) <- getStr(values, "path")) {
                                        wsPath = pathStr
                                    }
                                    if (wsPath != "") {
                                        var path = wsPath
                                        if (let Some(pathURL) <- parseURLOrNull(path)) {
                                            let query = pathURL.Query()
                                            let earlyData = query.Get("ed")
                                            if (earlyData != "") {
                                                if (let Some(med) <- atoi(earlyData)) {
                                                    if (network == "ws") {
                                                        spec.ws.maxEarlyData = med
                                                        spec.ws.earlyDataHeaderName = "Sec-WebSocket-Protocol"
                                                    } else if (network == "httpupgrade") {
                                                        spec.ws.v2rayHttpUpgradeFastOpen = true
                                                    }
                                                    query.Del("ed")
                                                    pathURL.rawQuery = query.Encode()
                                                    path = pathURL.String()
                                                }
                                            }
                                            let earlyDataHeader = query.Get("eh")
                                            if (earlyDataHeader != "") {
                                                spec.ws.earlyDataHeaderName = earlyDataHeader
                                            }
                                        }
                                        spec.ws.path = path
                                    }
                                case "grpc" =>
                                    spec.grpc.present = true
                                    if (let Some(p) <- getStr(values, "path")) {
                                        spec.grpc.grpcServiceName = p
                                    }
                                case _ => ()
                            }
                            proxies.add(spec)
                        }
                    }
                } else {
                    if (let Some(urlVMess) <- parseURLOrNull(line)) {
                        let query = urlVMess.Query()
                        let spec = ProxySpec()
                        var handleOK = true
                        try {
                            handleVShareLink(names, urlVMess, scheme, spec)
                        } catch (e: Exception) {
                            log.Warnln("error:" + e.message + " line:" + line)
                            handleOK = false
                        }
                        if (handleOK) {
                            spec.alterId = 0
                            let encryption = query.Get("encryption")
                            spec.cipher = if (encryption != "") { encryption } else { "auto" }
                            proxies.add(spec)
                        }
                    }
                }
            case "ss" =>
                if (let Some(urlSS0) <- parseURLOrNull(line)) {
                    var urlSS = urlSS0
                    var ok = true
                    let name = uniqueName(names, urlSS0.fragment)
                    if (urlSS.Port() == "") {
                        ok = false
                        var dcOpt: Option<Array<Byte>> = None
                        try {
                            dcOpt = Some(RawStdEncoding.decode(urlSS.host))
                        } catch (_: Exception) {
                            dcOpt = None
                        }
                        if (let Some(dc) <- dcOpt) {
                            if (let Some(u2) <- parseURLOrNull("ss://" + utils.SafeFromUtf8(dc))) {
                                urlSS = u2
                                ok = true
                            }
                        }
                    }
                    if (ok) {
                        var cipherRaw = ""
                        var password = ""
                        var foundPass = false
                        if (let Some(ui) <- urlSS.user) {
                            cipherRaw = ui.Username()
                            let (p, f) = ui.Password()
                            password = p
                            foundPass = f
                        }
                        var cipher = cipherRaw
                        if (!foundPass) {
                            var dcBuf = Array<Byte>(0, repeat: 0)
                            try {
                                dcBuf = RawURLEncoding.decode(cipherRaw)
                            } catch (_: Exception) {
                                try {
                                    dcBuf = StdEncoding.decode(cipherRaw)
                                } catch (_: Exception) {
                                    dcBuf = Array<Byte>(0, repeat: 0)
                                }
                            }
                            let (c2, p2, f2) = cutStr(utils.SafeFromUtf8(dcBuf), ":")
                            cipher = c2
                            password = p2
                            if (f2) {
                                try {
                                    VerifyMethod(cipher, password)
                                } catch (_: Exception) {
                                    var dcBuf2 = Array<Byte>(0, repeat: 0)
                                    try {
                                        dcBuf2 = RawStdEncoding.decode(cipherRaw)
                                    } catch (_: Exception) {
                                        dcBuf2 = Array<Byte>(0, repeat: 0)
                                    }
                                    let (c3, p3, _) = cutStr(utils.SafeFromUtf8(dcBuf2), ":")
                                    cipher = c3
                                    password = p3
                                }
                            } else {
                                ok = false
                            }
                        }
                        if (ok) {
                            let spec = ProxySpec()
                            spec.name = name
                            spec.proxyType = scheme
                            spec.server = urlSS.Hostname()
                            setSpecPort(spec, urlSS.Port(), 0)
                            spec.cipher = cipher
                            spec.password = password
                            let query = urlSS.Query()
                            spec.udp = true
                            spec.hasUdp = true
                            if (query.Get("udp-over-tcp") == "true" || query.Get("uot") == "1") {
                                spec.udpOverTcp = true
                            }
                            let plugin = query.Get("plugin")
                            if (plugin.contains(";")) {
                                var pluginInfo = url.Values()
                                try {
                                    pluginInfo = url.ParseQuery("pluginName=" + plugin.replace(";", "&"))
                                } catch (_: Exception) {
                                    pluginInfo = url.Values()
                                }
                                let pluginName = pluginInfo.Get("pluginName")
                                if (pluginName.contains("obfs")) {
                                    spec.plugin = "obfs"
                                    spec.ssPlugin.mode = pluginInfo.Get("obfs")
                                    spec.ssPlugin.host = pluginInfo.Get("obfs-host")
                                } else if (pluginName.contains("v2ray-plugin")) {
                                    var mode = pluginInfo.Get("mode")
                                    if (mode == "") { mode = pluginInfo.Get("obfs") }
                                    var pluginHost = pluginInfo.Get("host")
                                    if (pluginHost == "") { pluginHost = pluginInfo.Get("obfs-host") }
                                    spec.plugin = "v2ray-plugin"
                                    spec.ssPlugin.mode = mode
                                    spec.ssPlugin.host = pluginHost
                                    spec.ssPlugin.path = pluginInfo.Get("path")
                                    spec.ssPlugin.tls = plugin.contains("tls")
                                }
                            }
                            proxies.add(spec)
                        }
                    }
                }
            case "ssr" =>
                var dcOpt: Option<Array<Byte>> = None
                try {
                    dcOpt = Some(TryDecodeBase64(body))
                } catch (_: Exception) {
                    dcOpt = None
                }
                if (let Some(dc) <- dcOpt) {
                    let (before, after, okCut) = cutStr(utils.SafeFromUtf8(dc), "/?")
                    if (okCut) {
                        let beforeArr = before.split(":")
                        if (beforeArr.size == 6) {
                            let host = beforeArr[0]
                            let port = beforeArr[1]
                            let protocol = beforeArr[2]
                            let method = beforeArr[3]
                            let obfs = beforeArr[4]
                            let password = decodeUrlSafe(urlSafe(beforeArr[5]))
                            if (let Some(query) <- parseQueryOrNull(urlSafe(after))) {
                                let remarks = decodeUrlSafe(query.Get("remarks"))
                                let spec = ProxySpec()
                                spec.name = uniqueName(names, remarks)
                                spec.proxyType = scheme
                                spec.server = host
                                setSpecPort(spec, port, 0)
                                spec.cipher = method
                                spec.password = password
                                spec.ssr.obfs = obfs
                                spec.ssr.protocol = protocol
                                spec.udp = true
                                spec.hasUdp = true
                                let obfsParam = decodeUrlSafe(query.Get("obfsparam"))
                                if (obfsParam != "") { spec.ssr.obfsParam = obfsParam }
                                let protocolParam = decodeUrlSafe(query.Get("protoparam"))
                                if (protocolParam != "") { spec.ssr.protocolParam = protocolParam }
                                proxies.add(spec)
                            }
                        }
                    }
                }
            case "socks" | "socks5" | "socks5h" | "http" | "https" =>
                if (let Some(link) <- parseURLOrNull(line)) {
                    let server = link.Hostname()
                    let portStr = link.Port()
                    if (server != "" && portStr != "") {
                        var remarks = link.fragment
                        if (remarks == "") { remarks = server + ":" + portStr }
                        let spec = ProxySpec()
                        spec.name = uniqueName(names, remarks)
                        spec.proxyType = if (scheme == "socks" || scheme == "socks5" || scheme == "socks5h") {
                            "socks5"
                        } else {
                            "http"
                        }
                        spec.server = server
                        setSpecPort(spec, portStr, 0)
                        let encodeStr = userInfoString(link)
                        if (encodeStr != "") {
                            let decodeStr = utils.SafeFromUtf8(DecodeBase64(encodeStr.toArray()))
                            let splitStr = decodeStr.split(":")
                            spec.username = splitStr[0]
                            if (splitStr.size == 2) {
                                spec.password = splitStr[1]
                            }
                        }
                        spec.tls.skipCertVerify = true
                        if (scheme == "https") {
                            spec.tls.enabled = true
                        }
                        proxies.add(spec)
                    }
                }
            case "anytls" =>
                if (let Some(link) <- parseURLOrNull(line)) {
                    let query = link.Query()
                    var username = ""
                    var password = ""
                    var hasPassword = false
                    if (let Some(ui) <- link.user) {
                        username = ui.Username()
                        let (p, ok) = ui.Password()
                        if (ok) {
                            password = p
                            hasPassword = true
                        }
                    }
                    if (!hasPassword) { password = username }
                    let server = link.Hostname()
                    let portStr = link.Port()
                    if (server != "" && portStr != "") {
                        var remarks = link.fragment
                        if (remarks == "") { remarks = server + ":" + portStr }
                        let spec = ProxySpec()
                        spec.name = uniqueName(names, remarks)
                        spec.proxyType = "anytls"
                        spec.server = server
                        setSpecPort(spec, portStr, 0)
                        spec.username = username
                        spec.password = password
                        spec.tls.sni = query.Get("sni")
                        spec.tls.fingerprint = query.Get("hpkp")
                        spec.tls.skipCertVerify = (query.Get("insecure") == "1")
                        spec.udp = true
                        spec.hasUdp = true
                        proxies.add(spec)
                    }
                }
            case "mierus" =>
                if (let Some(urlMieru) <- parseURLOrNull(line)) {
                    let query = urlMieru.Query()
                    let server = urlMieru.Hostname()
                    if (server != "") {
                        var username = ""
                        var password = ""
                        if (let Some(ui) <- urlMieru.user) {
                            username = ui.Username()
                            let (p, _) = ui.Password()
                            password = p
                        }
                        var baseName = urlMieru.fragment
                        if (baseName == "") { baseName = query.Get("profile") }
                        if (baseName == "") { baseName = server }
                        let portList = query.Values("port")
                        let protocolList = query.Values("protocol")
                        if (portList.size != 0 && portList.size == protocolList.size) {
                            for (i in 0..portList.size) {
                                let port = portList[i]
                                let protocol = protocolList[i]
                                if (!port.contains("-")) {
                                    if (let Some(pn) <- atoi(port)) {
                                        let spec = ProxySpec()
                                        spec.name = uniqueName(names, baseName + ":" + port + "/" + protocol)
                                        spec.proxyType = "mieru"
                                        spec.server = server
                                        spec.port = pn
                                        spec.hasPort = true
                                        spec.udp = true
                                        spec.hasUdp = true
                                        spec.username = username
                                        spec.password = password
                                        proxies.add(spec)
                                    }
                                }
                            }
                        }
                    }
                }
            case _ => ()
        }
    }
    if (proxies.size == 0) {
        throw IllegalStateException("convert v2ray subscribe error: format invalid")
    }
    return proxies
}
