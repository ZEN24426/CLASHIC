package mortis_ctl.embed

// 扁平 JSON 单节点直启：把 {protocol, server, port, ...} 转成最小安全 YAML。
// 纯仓颉实现；错误消息只含字段名/原因，不回显凭据值。

import std.collection.{ArrayList, HashMap}

import mutsumi_schema.common.json.{Parse}

private let flatSupportedProtocols: Array<String> = [
    "hysteria2", "vless", "trojan", "vmess", "shadowsocks", "tuic"
]

private func flatTrimWs(text: String): String {
    return text.trimAscii()
}

public func IsFlatNodeJsonText(text: String): Bool {
    let t = flatTrimWs(text)
    if (t.size == 0 || !t.startsWith("{")) {
        return false
    }
    return t.contains("\"protocol\"") || t.contains("\"server\"")
}

public func IsFlatNodeJsonBytes(bytes: Array<Byte>): Bool {
    if (bytes.size == 0) {
        return false
    }
    try {
        let text = String.fromUtf8(bytes)
        return IsFlatNodeJsonText(text)
    } catch (_: Exception) {
        return false
    }
}

private func flatFail(code: Int64, message: String): (String, Int64, String) {
    return ("", code, message)
}

private func flatGetString(obj: HashMap<String, Any>, key: String): Option<String> {
    match (obj.get(key)) {
        case Some(v) =>
            match (v as String) {
                case Some(s) => return Some(s)
                case None => return None
            }
        case None => return None
    }
}

private func flatGetBool(obj: HashMap<String, Any>, key: String): (Bool, Bool, String) {
    match (obj.get(key)) {
        case Some(v) =>
            match (v as Bool) {
                case Some(b) => return (true, b, "")
                case None => return (false, false, "field '${key}' must be boolean")
            }
        case None => return (true, false, "")
    }
}

private func flatGetInt(obj: HashMap<String, Any>, key: String): (Bool, Int64, String) {
    match (obj.get(key)) {
        case Some(v) =>
            match (v as Int64) {
                case Some(n) => return (true, n, "")
                case None =>
                    match (v as Float64) {
                        case Some(_) => return (false, 0, "field '${key}' must be an integer")
                        case None => return (false, 0, "field '${key}' must be an integer")
                    }
            }
        case None => return (true, 0, "")
    }
}

private func flatValidatePort(obj: HashMap<String, Any>, key: String): (Bool, Int64, String) {
    match (obj.get(key)) {
        case None => return (true, 0, "")
        case Some(_) =>
            let (ok, v, msg) = flatGetInt(obj, key)
            if (!ok) {
                return (false, 0, msg)
            }
            if (v <= 0 || v > 65535) {
                return (false, 0, "field '${key}' out of range 1..65535")
            }
            return (true, v, "")
    }
}

private func flatIsSafePlain(s: String): Bool {
    if (s.size == 0) {
        return false
    }
    let bytes = s.toArray()
    let first = bytes[0]
    if (first == 45 || first == 35 || first == 63 || first == 38 || first == 42 || first == 33) {
        return false
    }
    for (b in bytes) {
        let ok = (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) ||
            b == 46 || b == 95 || b == 45 || b == 64 || b == 43
        if (!ok) {
            return false
        }
    }
    return true
}

private func flatYamlScalar(s: String): String {
    if (flatIsSafePlain(s)) {
        return s
    }
    let out = ArrayList<Byte>()
    out.add(34)
    for (b in s.toArray()) {
        if (b == 34) {
            out.add(92); out.add(34)
        } else if (b == 92) {
            out.add(92); out.add(92)
        } else if (b == 10 || b == 13 || b == 9) {
            out.add(32)
        } else if (b < 32) {
            out.add(63)
        } else {
            out.add(b)
        }
    }
    out.add(34)
    return String.fromUtf8(out.toArray())
}

private func flatValidateText(s: String, field: String): String {
    for (b in s.toArray()) {
        if (b == 10 || b == 13 || b == 0) {
            return "field '${field}' contains invalid control character"
        }
    }
    return ""
}

private func flatStr(obj: HashMap<String, Any>, key: String, required: Bool): (Bool, String, String) {
    match (flatGetString(obj, key)) {
        case Some(raw) =>
            let s = flatTrimWs(raw)
            if (s == "") {
                if (required) {
                    return (false, "", "missing required field '${key}'")
                }
                return (true, "", "")
            }
            let bad = flatValidateText(s, key)
            if (bad != "") {
                return (false, "", bad)
            }
            return (true, s, "")
        case None =>
            if (obj.contains(key)) {
                return (false, "", "field '${key}' must be string")
            }
            if (required) {
                return (false, "", "missing required field '${key}'")
            }
            return (true, "", "")
    }
}

private func flatAppendLine(sb: StringBuilder, line: String): Unit {
    sb.append(line)
    sb.append("\n")
}

private func flatAppendProxyOpts(sb: StringBuilder, obj: HashMap<String, Any>, protocol: String): String {
    // 通用可选字段：sni / skipCertVerify / network / tls / flow / ws path
    let (_, sni, _) = flatStr(obj, "sni", false)
    let (_, sni2, _) = flatStr(obj, "servername", false)
    let effSni = if (sni != "") { sni } else { sni2 }
    let (tlsOk, tlsVal, tlsMsg) = flatGetBool(obj, "tls")
    if (!tlsOk) {
        return tlsMsg
    }
    var skipCert = false
    let skipKeys = ["skipCertVerify", "skip-cert-verify"]
    for (sk in skipKeys) {
        if (obj.contains(sk)) {
            let (ok, b, msg) = flatGetBool(obj, sk)
            if (!ok) {
                return msg
            }
            skipCert = b
        }
    }
    let (_, network, netErr) = flatStr(obj, "network", false)
    let (_, flow, flowErr) = flatStr(obj, "flow", false)
    let (_, path, pathErr) = flatStr(obj, "path", false)
    let (_, alpn, alpnErr) = flatStr(obj, "alpn", false)
    let (_, host, hostErr) = flatStr(obj, "host", false)
    let (_, obfs, obfsErr) = flatStr(obj, "obfs", false)
    let (_, obfsPassword, obfsPassErr) = flatStr(obj, "obfs-password", false)
    let (_, udpRelayMode, udpErr) = flatStr(obj, "udp-relay-mode", false)
    for (e in [netErr, flowErr, pathErr, alpnErr, hostErr, obfsErr, obfsPassErr, udpErr]) {
        if (e != "") {
            return e
        }
    }
    if (effSni != "") {
        flatAppendLine(sb, "    sni: ${flatYamlScalar(effSni)}")
    }
    if (tlsVal) {
        flatAppendLine(sb, "    tls: true")
    }
    if (skipCert) {
        flatAppendLine(sb, "    skip-cert-verify: true")
    }
    if (network != "") {
        flatAppendLine(sb, "    network: ${flatYamlScalar(network.toAsciiLower())}")
    }
    if (flow != "") {
        flatAppendLine(sb, "    flow: ${flatYamlScalar(flow)}")
    }
    if (alpn != "") {
        flatAppendLine(sb, "    alpn:")
        flatAppendLine(sb, "      - ${flatYamlScalar(alpn)}")
    }
    if (network.toAsciiLower() == "ws" && (path != "" || host != "")) {
        flatAppendLine(sb, "    ws-opts:")
        if (path != "") {
            flatAppendLine(sb, "      path: ${flatYamlScalar(path)}")
        }
        if (host != "") {
            flatAppendLine(sb, "      headers:")
            flatAppendLine(sb, "        Host: ${flatYamlScalar(host)}")
        }
    }
    if (protocol == "hysteria2") {
        if (obfs != "") {
            flatAppendLine(sb, "    obfs: ${flatYamlScalar(obfs)}")
        }
        if (obfsPassword != "") {
            flatAppendLine(sb, "    obfs-password: ${flatYamlScalar(obfsPassword)}")
        }
    }
    if (protocol == "tuic" && udpRelayMode != "") {
        flatAppendLine(sb, "    udp-relay-mode: ${flatYamlScalar(udpRelayMode)}")
    }
    return ""
}

// BuildFlatNodeYaml 返回 (yaml, code, message)；成功时 code=0、message 为空。
func BuildFlatNodeYaml(json: String): (String, Int64, String) {
    let parsed = try {
        Parse(json)
    } catch (e: Exception) {
        return flatFail(E_INVALID_CONFIG, "invalid flat JSON: ${e.message}")
    }
    let obj: HashMap<String, Any>
    match (parsed as HashMap<String, Any>) {
        case Some(m) => obj = m
        case None => return flatFail(E_INVALID_CONFIG, "flat JSON root must be an object")
    }

    let (protoOk, protoRaw, protoErr) = flatStr(obj, "protocol", true)
    if (!protoOk) {
        return flatFail(E_INVALID_CONFIG, protoErr)
    }
    let proto = protoRaw.toAsciiLower()
    var supported = false
    for (p in flatSupportedProtocols) {
        if (p == proto) {
            supported = true
            break
        }
    }
    if (!supported) {
        return flatFail(E_INVALID_CONFIG, "unsupported protocol: ${proto}")
    }

    let (srvOk, server, srvErr) = flatStr(obj, "server", true)
    if (!srvOk) {
        return flatFail(E_INVALID_CONFIG, srvErr)
    }
    if (server.contains(" ") || server.contains("\t") || server.contains("/")) {
        return flatFail(E_INVALID_CONFIG, "field 'server' is not a valid host")
    }

    let (portOk, port, portErr) = flatValidatePort(obj, "port")
    if (!portOk) {
        return flatFail(E_INVALID_CONFIG, portErr)
    }
    if (port == 0) {
        return flatFail(E_INVALID_CONFIG, "missing required field 'port'")
    }
    let (mixedOk, mixedPort, mixedErr) = flatValidatePort(obj, "mixedPort")
    if (!mixedOk) {
        return flatFail(E_INVALID_CONFIG, mixedErr)
    }
    let (socksOk, socksPort, socksErr) = flatValidatePort(obj, "socksPort")
    if (!socksOk) {
        return flatFail(E_INVALID_CONFIG, socksErr)
    }
    if (mixedPort != 0 && socksPort != 0 && mixedPort == socksPort) {
        return flatFail(E_INVALID_CONFIG, "mixedPort and socksPort must differ")
    }

    let (_, logLevelRaw, logErr) = flatStr(obj, "logLevel", false)
    if (logErr != "") {
        return flatFail(E_INVALID_CONFIG, logErr)
    }
    let logLevel = if (logLevelRaw != "") { logLevelRaw.toAsciiLower() } else { "info" }
    let validLevels = ["silent", "error", "warning", "info", "debug"]
    var levelOk = false
    for (lv in validLevels) {
        if (lv == logLevel) {
            levelOk = true
            break
        }
    }
    if (!levelOk) {
        return flatFail(E_INVALID_CONFIG, "invalid logLevel")
    }

    let (_, routingRaw, routingErr) = flatStr(obj, "routingMode", false)
    if (routingErr != "") {
        return flatFail(E_INVALID_CONFIG, routingErr)
    }
    let routing = if (routingRaw != "") { routingRaw.toAsciiLower() } else { "rule" }
    if (routing != "rule" && routing != "global" && routing != "direct") {
        return flatFail(E_INVALID_CONFIG, "invalid routingMode")
    }

    // 协议必填字段校验
    let (_, uuid, uuidErr) = flatStr(obj, "uuid", proto == "vless" || proto == "vmess" || proto == "tuic")
    if (uuidErr != "") {
        return flatFail(E_INVALID_CONFIG, uuidErr)
    }
    let (_, password, passErr) = flatStr(obj, "password",
        proto == "hysteria2" || proto == "trojan" || proto == "shadowsocks" || proto == "tuic")
    if (passErr != "") {
        return flatFail(E_INVALID_CONFIG, passErr)
    }
    let (_, cipher, cipherErr) = flatStr(obj, "cipher", proto == "shadowsocks")
    if (cipherErr != "") {
        return flatFail(E_INVALID_CONFIG, cipherErr)
    }
    if (proto == "shadowsocks") {
        let validCiphers = ["aes-128-gcm", "aes-192-gcm", "aes-256-gcm", "chacha20-ietf-poly1305",
            "xchacha20-ietf-poly1305", "2022-blake3-aes-128-gcm", "2022-blake3-aes-256-gcm",
            "2022-blake3-chacha20-poly1305", "aes-128-cfb", "aes-192-cfb", "aes-256-cfb",
            "rc4-md5", "chacha20-ietf", "xchacha20"]
        var cipherOk = false
        for (c in validCiphers) {
            if (c == cipher.toAsciiLower()) {
                cipherOk = true
                break
            }
        }
        if (!cipherOk) {
            return flatFail(E_INVALID_CONFIG, "unsupported shadowsocks cipher")
        }
    }
    var alterId: Int64 = 0
    if (proto == "vmess") {
        let alterKeys = ["alterId", "alterid"]
        for (ak in alterKeys) {
            if (obj.contains(ak)) {
                let (ok, n, msg) = flatGetInt(obj, ak)
                if (!ok) {
                    return flatFail(E_INVALID_CONFIG, msg)
                }
                if (n < 0 || n > 65535) {
                    return flatFail(E_INVALID_CONFIG, "field 'alterId' out of range 0..65535")
                }
                alterId = n
                break
            }
        }
    }

    // 可选 dns：字符串（逗号分隔）或字符串数组
    let dnsServers = ArrayList<String>()
    match (obj.get("dns")) {
        case Some(v) =>
            match (v as String) {
                case Some(s) =>
                    for (part in s.split(",")) {
                        let item = flatTrimWs(part)
                        if (item != "") {
                            let bad = flatValidateText(item, "dns")
                            if (bad != "") {
                                return flatFail(E_INVALID_CONFIG, bad)
                            }
                            dnsServers.add(item)
                        }
                    }
                case None =>
                    match (v as ArrayList<Any>) {
                        case Some(arr) =>
                            for (item in arr) {
                                match (item as String) {
                                    case Some(s) =>
                                        let t = flatTrimWs(s)
                                        if (t == "") {
                                            return flatFail(E_INVALID_CONFIG, "field 'dns' contains empty entry")
                                        }
                                        let bad = flatValidateText(t, "dns")
                                        if (bad != "") {
                                            return flatFail(E_INVALID_CONFIG, bad)
                                        }
                                        dnsServers.add(t)
                                    case None =>
                                        return flatFail(E_INVALID_CONFIG, "field 'dns' must contain strings")
                                }
                            }
                        case None =>
                            return flatFail(E_INVALID_CONFIG, "field 'dns' must be string or string array")
                    }
            }
        case None => ()
    }
    if (obj.contains("dns") && dnsServers.size == 0) {
        return flatFail(E_INVALID_CONFIG, "field 'dns' must not be empty")
    }

    let (_, nodeNameRaw, nameErr) = flatStr(obj, "name", false)
    if (nameErr != "") {
        return flatFail(E_INVALID_CONFIG, nameErr)
    }
    let nodeName = if (nodeNameRaw != "") { nodeNameRaw } else { "flat-node" }
    if (nodeName == "PROXY" || nodeName == "DIRECT") {
        return flatFail(E_INVALID_CONFIG, "field 'name' conflicts with built-in group")
    }

    let sb = StringBuilder()
    if (mixedPort != 0) {
        flatAppendLine(sb, "mixed-port: ${mixedPort}")
    }
    if (socksPort != 0) {
        flatAppendLine(sb, "socks-port: ${socksPort}")
    }
    flatAppendLine(sb, "allow-lan: false")
    flatAppendLine(sb, "mode: ${routing}")
    flatAppendLine(sb, "log-level: ${logLevel}")
    if (dnsServers.size > 0) {
        flatAppendLine(sb, "dns:")
        flatAppendLine(sb, "  enable: true")
        flatAppendLine(sb, "  nameserver:")
        for (ds in dnsServers) {
            flatAppendLine(sb, "    - ${flatYamlScalar(ds)}")
        }
    }
    flatAppendLine(sb, "proxies:")
    flatAppendLine(sb, "  - name: ${flatYamlScalar(nodeName)}")
    flatAppendLine(sb, "    type: ${proto}")
    flatAppendLine(sb, "    server: ${flatYamlScalar(server)}")
    flatAppendLine(sb, "    port: ${port}")
    if (proto == "vless" || proto == "vmess" || proto == "tuic") {
        flatAppendLine(sb, "    uuid: ${flatYamlScalar(uuid)}")
    }
    if (proto == "hysteria2" || proto == "trojan" || proto == "shadowsocks" || proto == "tuic") {
        flatAppendLine(sb, "    password: ${flatYamlScalar(password)}")
    }
    if (proto == "shadowsocks") {
        flatAppendLine(sb, "    cipher: ${flatYamlScalar(cipher.toAsciiLower())}")
    }
    if (proto == "vmess") {
        let vmessCipher = if (cipher != "") { cipher.toAsciiLower() } else { "auto" }
        flatAppendLine(sb, "    cipher: ${flatYamlScalar(vmessCipher)}")
        flatAppendLine(sb, "    alterId: ${alterId}")
    }
    let optErr = flatAppendProxyOpts(sb, obj, proto)
    if (optErr != "") {
        return flatFail(E_INVALID_CONFIG, optErr)
    }
    flatAppendLine(sb, "proxy-groups:")
    flatAppendLine(sb, "  - name: PROXY")
    flatAppendLine(sb, "    type: select")
    flatAppendLine(sb, "    proxies:")
    flatAppendLine(sb, "      - ${flatYamlScalar(nodeName)}")
    flatAppendLine(sb, "      - DIRECT")
    flatAppendLine(sb, "rules:")
    flatAppendLine(sb, "  - MATCH,PROXY")
    return (sb.toString(), E_OK, "")
}

// ParseFlatNodeJson：纯仓颉扁平 JSON 转换入口。
// 成功返回 (YAML, "")；失败返回 ("", 结构化错误 JSON)。
public func ParseFlatNodeJson(json: String): (String, String) {
    let (yaml, code, msg) = BuildFlatNodeYaml(json)
    if (code != E_OK) {
        return ("", ErrorJson(code, msg))
    }
    return (yaml, "")
}
