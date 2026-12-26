package clashic_control

import std.collection.ArrayList

/**
 * Deterministic 5-tier payload router for QR scan, clipboard, and pasted text.
 * Priority:
 *   1) clash:// or clashmeta:// deep link (extracts and URL-decodes url= param)
 *   2) http:// or https:// direct subscription URL
 *   3) Single node share URI (hy2://, hysteria2://, ss://, trojan://, vmess://, vless://) -> minimal valid Clash YAML
 *   4) Base64 encoded payload (standard, URL-safe, missing padding) -> recursive YAML or multi-line node URIs
 *   5) Plaintext YAML (relaxed detection supporting leading comments, proxy-providers:, mixed-port:, proxies:, proxy-groups:, rules:)
 */
public enum ImportPayloadKind <: Equatable<ImportPayloadKind> & ToString {
    | RemoteSubscription
    | NodeShareYaml
    | PlainYaml

    public operator func ==(rhs: ImportPayloadKind): Bool {
        match ((this, rhs)) {
            case (RemoteSubscription, RemoteSubscription) => true
            case (NodeShareYaml, NodeShareYaml) => true
            case (PlainYaml, PlainYaml) => true
            case _ => false
        }
    }

    public operator func !=(rhs: ImportPayloadKind): Bool {
        return !(this == rhs)
    }

    public func toString(): String {
        match (this) {
            case RemoteSubscription => "RemoteSubscription"
            case NodeShareYaml => "NodeShareYaml"
            case PlainYaml => "PlainYaml"
        }
    }
}

public class ImportPayloadResult {
    public let ok: Bool
    public let kind: Option<ImportPayloadKind>
    public let sourceLabel: String
    public let subscriptionUrl: String
    public let yamlContent: String
    public let nodeCount: Int64
    public let decodedFromBase64: Bool
    public let error: Option<ControlError>

    public init(
        ok: Bool,
        kind!: Option<ImportPayloadKind> = None,
        sourceLabel!: String = "",
        subscriptionUrl!: String = "",
        yamlContent!: String = "",
        nodeCount!: Int64 = 0,
        decodedFromBase64!: Bool = false,
        error!: Option<ControlError> = None
    ) {
        this.ok = ok
        this.kind = kind
        this.sourceLabel = sourceLabel
        this.subscriptionUrl = subscriptionUrl
        this.yamlContent = yamlContent
        this.nodeCount = nodeCount
        this.decodedFromBase64 = decodedFromBase64
        this.error = error
    }
}

public class ImportPayloadParser {
    private static func previewPrefix(text: String): String {
        let bytes = text.toArray()
        let limit = if (bytes.size > 48) { 48 } else { bytes.size }
        return String.fromUtf8(bytes[0..limit])
    }

    private static func extractQueryParam(query: String, key: String): Option<String> {
        let pairs = query.split("&")
        let targetLower = toLowerAscii(key)
        for (pair in pairs) {
            if (let Some(eqIdx) <- pair.indexOf("=")) {
                let k = toLowerAscii(sliceAscii(pair, 0, eqIdx))
                if (k == targetLower) {
                    let v = sliceAscii(pair, eqIdx + 1, pair.size)
                    return Some(urlDecode(v))
                }
            }
        }
        return None
    }

    private static func isRemoteHttpUrl(text: String): Bool {
        if (startsWithIgnoreCase(text, "http://") || startsWithIgnoreCase(text, "https://")) {
            let hasWhitespace = text.contains(" ") || text.contains("\n") || text.contains("\r") || text.contains("\t")
            if (hasWhitespace) {
                return false
            }
            let schemeLen = if (startsWithIgnoreCase(text, "https://")) { 8 } else { 7 }
            return text.size > schemeLen
        }
        return false
    }

    private static func isNodeShareUri(line: String): Bool {
        return startsWithIgnoreCase(line, "hy2://") ||
            startsWithIgnoreCase(line, "hysteria2://") ||
            startsWithIgnoreCase(line, "ss://") ||
            startsWithIgnoreCase(line, "trojan://") ||
            startsWithIgnoreCase(line, "vmess://") ||
            startsWithIgnoreCase(line, "vless://")
    }

    private static func base64CharValue(b: UInt8): Int64 {
        if (b >= 65u8 && b <= 90u8) {
            return Int64(b - 65u8)
        }
        if (b >= 97u8 && b <= 122u8) {
            return Int64(b - 97u8 + 26u8)
        }
        if (b >= 48u8 && b <= 57u8) {
            return Int64(b - 48u8 + 52u8)
        }
        if (b == 43u8 || b == 45u8) { // '+' or '-' (URL-safe)
            return 62
        }
        if (b == 47u8 || b == 95u8) { // '/' or '_' (URL-safe)
            return 63
        }
        return -1
    }

    /**
     * Decodes standard Base64, URL-safe Base64 (- and _), and unpadded Base64.
     * Returns None if input contains invalid non-whitespace characters or wrong length.
     */
    public static func tryDecodeBase64(input: String): Option<String> {
        let raw = stripUtf8BomAndTrim(input)
        if (raw.size < 4) {
            return None
        }
        let cleaned = ArrayList<UInt8>()
        var padCount: Int64 = 0
        var seenPad = false
        for (b in raw.toArray()) {
            if (isAsciiSpace(b)) {
                continue
            }
            if (b == 61u8) { // '='
                seenPad = true
                padCount++
                if (padCount > 2) {
                    return None
                }
                continue
            }
            if (seenPad) {
                return None
            }
            let v = base64CharValue(b)
            if (v < 0) {
                return None
            }
            cleaned.add(b)
        }
        if (cleaned.size == 0 || cleaned.size % 4 == 1) {
            return None
        }
        let out = ArrayList<UInt8>()
        var i: Int64 = 0
        while (i < cleaned.size) {
            let v0 = base64CharValue(cleaned[i])
            let v1 = base64CharValue(cleaned[i + 1])
            out.add(UInt8(((v0 << 2) | (v1 >> 4)) & 0xFF))
            if (i + 2 < cleaned.size) {
                let v2 = base64CharValue(cleaned[i + 2])
                out.add(UInt8((((v1 & 0x0F) << 4) | (v2 >> 2)) & 0xFF))
                if (i + 3 < cleaned.size) {
                    let v3 = base64CharValue(cleaned[i + 3])
                    out.add(UInt8((((v2 & 0x03) << 6) | v3) & 0xFF))
                }
            }
            i += 4
        }
        let bytes = out.toArray()
        if (bytes.size == 0) {
            return None
        }
        try {
            let decoded = String.fromUtf8(bytes)
            return Some(decoded)
        } catch (_: Exception) {
            return None
        }
    }

    private static func escapeYamlString(value: String): String {
        let escaped = value.replace("\\", "\\\\").replace("\"", "\\\"").replace("\r", "").replace("\n", "")
        return "\"${escaped}\""
    }

    private static func splitHostPort(hostPort: String): Option<(String, Int64)> {
        let trimmed = stripUtf8BomAndTrim(hostPort)
        if (trimmed.isEmpty()) {
            return None
        }
        var host = ""
        var portStr = ""
        if (trimmed.startsWith("[")) {
            if (let Some(closeIdx) <- trimmed.indexOf("]")) {
                host = sliceAscii(trimmed, 1, closeIdx)
                let rest = sliceAscii(trimmed, closeIdx + 1, trimmed.size)
                if (rest.startsWith(":")) {
                    portStr = sliceAscii(rest, 1, rest.size)
                }
            } else {
                return None
            }
        } else {
            if (let Some(colonIdx) <- trimmed.lastIndexOf(":")) {
                host = sliceAscii(trimmed, 0, colonIdx)
                portStr = sliceAscii(trimmed, colonIdx + 1, trimmed.size)
            } else {
                return None
            }
        }
        if (host.isEmpty() || portStr.isEmpty()) {
            return None
        }
        var port: Int64 = 0
        for (b in portStr.toArray()) {
            if (b < 48u8 || b > 57u8) {
                return None
            }
            port = port * 10 + Int64(b - 48u8)
        }
        if (port <= 0 || port > 65535) {
            return None
        }
        return Some((host, port))
    }

    private static func splitFragmentAndQuery(rest: String): (String, String, String) {
        var withoutFrag = rest
        var fragment = ""
        if (let Some(hashIdx) <- rest.indexOf("#")) {
            withoutFrag = sliceAscii(rest, 0, hashIdx)
            fragment = urlDecode(sliceAscii(rest, hashIdx + 1, rest.size))
        }
        var mainPart = withoutFrag
        var query = ""
        if (let Some(qIdx) <- withoutFrag.indexOf("?")) {
            mainPart = sliceAscii(withoutFrag, 0, qIdx)
            query = sliceAscii(withoutFrag, qIdx + 1, withoutFrag.size)
        }
        return (mainPart, query, fragment)
    }

    private static func extractJsonStringField(json: String, field: String): String {
        let needle = "\"${field}\""
        if (let Some(kIdx) <- json.indexOf(needle)) {
            let afterKey = sliceAscii(json, kIdx + needle.size, json.size)
            if (let Some(colonIdx) <- afterKey.indexOf(":")) {
                let afterColon = stripUtf8BomAndTrim(sliceAscii(afterKey, colonIdx + 1, afterKey.size))
                if (afterColon.startsWith("\"")) {
                    let bytes = afterColon.toArray()
                    let buf = ArrayList<UInt8>()
                    var i: Int64 = 1
                    while (i < bytes.size) {
                        if (bytes[i] == 92u8 && i + 1 < bytes.size) {
                            buf.add(bytes[i + 1])
                            i += 2
                            continue
                        }
                        if (bytes[i] == 34u8) {
                            break
                        }
                        buf.add(bytes[i])
                        i++
                    }
                    return String.fromUtf8(buf.toArray())
                }
                // Bare number or boolean
                let buf = ArrayList<UInt8>()
                for (b in afterColon.toArray()) {
                    if (b == 44u8 || b == 125u8 || isAsciiSpace(b)) {
                        break
                    }
                    buf.add(b)
                }
                return String.fromUtf8(buf.toArray())
            }
        }
        return ""
    }

    private static func parsePositiveInt(s: String, fallback: Int64): Int64 {
        let t = stripUtf8BomAndTrim(s)
        if (t.isEmpty()) {
            return fallback
        }
        var val: Int64 = 0
        for (b in t.toArray()) {
            if (b < 48u8 || b > 57u8) {
                return fallback
            }
            val = val * 10 + Int64(b - 48u8)
        }
        return if (val > 0 && val <= 65535) { val } else { fallback }
    }

    private static func parseNodeToYamlBlock(uri: String, index: Int64): Option<(String, String)> {
        let trimmed = stripUtf8BomAndTrim(uri)
        if (let Some(body) <- trimPrefixIgnoreCase(trimmed, "hy2://")) {
            return parseHysteria2(body, index)
        }
        if (let Some(body) <- trimPrefixIgnoreCase(trimmed, "hysteria2://")) {
            return parseHysteria2(body, index)
        }
        if (let Some(body) <- trimPrefixIgnoreCase(trimmed, "trojan://")) {
            return parseTrojan(body, index)
        }
        if (let Some(body) <- trimPrefixIgnoreCase(trimmed, "vless://")) {
            return parseVless(body, index)
        }
        if (let Some(body) <- trimPrefixIgnoreCase(trimmed, "ss://")) {
            return parseShadowsocks(body, index)
        }
        if (let Some(body) <- trimPrefixIgnoreCase(trimmed, "vmess://")) {
            return parseVmess(body, index)
        }
        return None
    }

    private static func parseHysteria2(body: String, index: Int64): Option<(String, String)> {
        let (mainPart, query, frag) = splitFragmentAndQuery(body)
        if (let Some(atIdx) <- mainPart.lastIndexOf("@")) {
            let password = urlDecode(sliceAscii(mainPart, 0, atIdx))
            var hostPart = sliceAscii(mainPart, atIdx + 1, mainPart.size)
            if (let Some(slashIdx) <- hostPart.indexOf("/")) {
                hostPart = sliceAscii(hostPart, 0, slashIdx)
            }
            if (let Some((host, port)) <- splitHostPort(hostPart)) {
                let name = if (frag.isEmpty()) { "hy2-${host}-${index}" } else { frag }
                let sni = extractQueryParam(query, "sni") ?? host
                let insecure = extractQueryParam(query, "insecure") ?? "0"
                let skipCert = if (insecure == "1" || toLowerAscii(insecure) == "true") { "true" } else { "false" }
                let block = "  - name: ${escapeYamlString(name)}\n" +
                    "    type: hysteria2\n" +
                    "    server: ${escapeYamlString(host)}\n" +
                    "    port: ${port}\n" +
                    "    password: ${escapeYamlString(password)}\n" +
                    "    sni: ${escapeYamlString(sni)}\n" +
                    "    skip-cert-verify: ${skipCert}"
                return Some((name, block))
            }
        }
        return None
    }

    private static func parseTrojan(body: String, index: Int64): Option<(String, String)> {
        let (mainPart, query, frag) = splitFragmentAndQuery(body)
        if (let Some(atIdx) <- mainPart.lastIndexOf("@")) {
            let password = urlDecode(sliceAscii(mainPart, 0, atIdx))
            var hostPart = sliceAscii(mainPart, atIdx + 1, mainPart.size)
            if (let Some(slashIdx) <- hostPart.indexOf("/")) {
                hostPart = sliceAscii(hostPart, 0, slashIdx)
            }
            if (let Some((host, port)) <- splitHostPort(hostPart)) {
                let name = if (frag.isEmpty()) { "trojan-${host}-${index}" } else { frag }
                let sni = extractQueryParam(query, "sni") ?? host
                let allowInsecure = extractQueryParam(query, "allowInsecure") ?? "0"
                let skipCert = if (allowInsecure == "1" || toLowerAscii(allowInsecure) == "true") { "true" } else { "false" }
                let block = "  - name: ${escapeYamlString(name)}\n" +
                    "    type: trojan\n" +
                    "    server: ${escapeYamlString(host)}\n" +
                    "    port: ${port}\n" +
                    "    password: ${escapeYamlString(password)}\n" +
                    "    sni: ${escapeYamlString(sni)}\n" +
                    "    skip-cert-verify: ${skipCert}"
                return Some((name, block))
            }
        }
        return None
    }

    private static func parseVless(body: String, index: Int64): Option<(String, String)> {
        let (mainPart, query, frag) = splitFragmentAndQuery(body)
        if (let Some(atIdx) <- mainPart.lastIndexOf("@")) {
            let uuid = urlDecode(sliceAscii(mainPart, 0, atIdx))
            var hostPart = sliceAscii(mainPart, atIdx + 1, mainPart.size)
            if (let Some(slashIdx) <- hostPart.indexOf("/")) {
                hostPart = sliceAscii(hostPart, 0, slashIdx)
            }
            if (let Some((host, port)) <- splitHostPort(hostPart)) {
                let name = if (frag.isEmpty()) { "vless-${host}-${index}" } else { frag }
                let security = toLowerAscii(extractQueryParam(query, "security") ?? "")
                let tls = if (security == "tls" || security == "reality") { "true" } else { "false" }
                let sni = extractQueryParam(query, "sni") ?? host
                let network = toLowerAscii(extractQueryParam(query, "type") ?? "tcp")
                let flow = extractQueryParam(query, "flow") ?? ""
                var block = "  - name: ${escapeYamlString(name)}\n" +
                    "    type: vless\n" +
                    "    server: ${escapeYamlString(host)}\n" +
                    "    port: ${port}\n" +
                    "    uuid: ${escapeYamlString(uuid)}\n" +
                    "    tls: ${tls}\n" +
                    "    servername: ${escapeYamlString(sni)}\n" +
                    "    network: ${escapeYamlString(network)}"
                if (!flow.isEmpty()) {
                    block = block + "\n    flow: ${escapeYamlString(flow)}"
                }
                return Some((name, block))
            }
        }
        return None
    }

    private static func parseShadowsocks(body: String, index: Int64): Option<(String, String)> {
        let (mainPart, _, frag) = splitFragmentAndQuery(body)
        var userInfo = ""
        var hostPart = ""
        if (let Some(atIdx) <- mainPart.lastIndexOf("@")) {
            let rawAuth = sliceAscii(mainPart, 0, atIdx)
            hostPart = sliceAscii(mainPart, atIdx + 1, mainPart.size)
            if (let Some(decodedAuth) <- tryDecodeBase64(rawAuth)) {
                userInfo = decodedAuth
            } else {
                userInfo = urlDecode(rawAuth)
            }
        } else if (let Some(decoded) <- tryDecodeBase64(mainPart)) {
            if (let Some(atIdx) <- decoded.lastIndexOf("@")) {
                userInfo = sliceAscii(decoded, 0, atIdx)
                hostPart = sliceAscii(decoded, atIdx + 1, decoded.size)
            } else {
                return None
            }
        } else {
            return None
        }
        if (let Some(slashIdx) <- hostPart.indexOf("/")) {
            hostPart = sliceAscii(hostPart, 0, slashIdx)
        }
        if (let Some(colonIdx) <- userInfo.indexOf(":")) {
            let cipher = stripUtf8BomAndTrim(sliceAscii(userInfo, 0, colonIdx))
            let password = sliceAscii(userInfo, colonIdx + 1, userInfo.size)
            if (let Some((host, port)) <- splitHostPort(hostPart)) {
                let name = if (frag.isEmpty()) { "ss-${host}-${index}" } else { frag }
                let block = "  - name: ${escapeYamlString(name)}\n" +
                    "    type: ss\n" +
                    "    server: ${escapeYamlString(host)}\n" +
                    "    port: ${port}\n" +
                    "    cipher: ${escapeYamlString(cipher)}\n" +
                    "    password: ${escapeYamlString(password)}\n" +
                    "    udp: true"
                return Some((name, block))
            }
        }
        return None
    }

    private static func parseVmess(body: String, index: Int64): Option<(String, String)> {
        if (let Some(json) <- tryDecodeBase64(body)) {
            let host = extractJsonStringField(json, "add")
            let port = parsePositiveInt(extractJsonStringField(json, "port"), 0)
            let uuid = extractJsonStringField(json, "id")
            if (host.isEmpty() || port == 0 || uuid.isEmpty()) {
                return None
            }
            let ps = extractJsonStringField(json, "ps")
            let name = if (ps.isEmpty()) { "vmess-${host}-${index}" } else { ps }
            let alterId = parsePositiveInt(extractJsonStringField(json, "aid"), 0)
            let net = extractJsonStringField(json, "net")
            let network = if (net.isEmpty()) { "tcp" } else { net }
            let tlsFlag = toLowerAscii(extractJsonStringField(json, "tls"))
            let tls = if (tlsFlag == "tls" || tlsFlag == "true" || tlsFlag == "1") { "true" } else { "false" }
            let sni = extractJsonStringField(json, "sni")
            var block = "  - name: ${escapeYamlString(name)}\n" +
                "    type: vmess\n" +
                "    server: ${escapeYamlString(host)}\n" +
                "    port: ${port}\n" +
                "    uuid: ${escapeYamlString(uuid)}\n" +
                "    alterId: ${alterId}\n" +
                "    cipher: auto\n" +
                "    tls: ${tls}\n" +
                "    network: ${escapeYamlString(network)}"
            if (!sni.isEmpty()) {
                block = block + "\n    servername: ${escapeYamlString(sni)}"
            }
            return Some((name, block))
        }
        return None
    }

    private static func buildMinimalClashYaml(names: ArrayList<String>, blocks: ArrayList<String>): String {
        var sb = "mixed-port: 7890\nmode: rule\nproxies:\n"
        for (i in 0..blocks.size) {
            sb = sb + blocks[i] + "\n"
        }
        sb = sb + "proxy-groups:\n"
        sb = sb + "  - name: \"PROXY\"\n"
        sb = sb + "    type: select\n"
        sb = sb + "    proxies:\n"
        for (n in names) {
            sb = sb + "      - ${escapeYamlString(n)}\n"
        }
        sb = sb + "      - \"DIRECT\"\n"
        sb = sb + "rules:\n"
        sb = sb + "  - MATCH,PROXY\n"
        return sb
    }

    /**
     * Relaxed Clash YAML detection: handles leading comments, blank lines,
     * mixed-port:, proxy-providers:, proxies:, proxy-groups:, rules:.
     */
    public static func looksLikeClashYaml(text: String): Bool {
        var hasTopLevelKey = false
        let lines = text.split("\n")
        for (rawLine in lines) {
            let line = stripUtf8BomAndTrim(rawLine)
            if (line.isEmpty() || line.startsWith("#")) {
                continue
            }
            // Only inspect non-indented top-level keys
            let rawBytes = rawLine.toArray()
            if (rawBytes.size > 0 && (rawBytes[0] == 32u8 || rawBytes[0] == 9u8)) {
                continue
            }
            if (line.startsWith("proxies:") ||
                line.startsWith("proxy-groups:") ||
                line.startsWith("proxy-providers:") ||
                line.startsWith("mixed-port:") ||
                line.startsWith("rules:") ||
                line.startsWith("rule-providers:")) {
                hasTopLevelKey = true
                break
            }
        }
        return hasTopLevelKey
    }

    public static func parse(rawInput: String): ImportPayloadResult {
        return parseInternal(rawInput, 0, false)
    }

    private static func parseInternal(rawInput: String, depth: Int64, fromBase64: Bool): ImportPayloadResult {
        let cleaned = stripUtf8BomAndTrim(rawInput)
        if (cleaned.isEmpty()) {
            return ImportPayloadResult(
                false,
                error: Some(ControlError("IMPORT_EMPTY", "Import payload is empty"))
            )
        }

        // Priority 1: clash:// or clashmeta:// deep link
        if (startsWithIgnoreCase(cleaned, "clash://") || startsWithIgnoreCase(cleaned, "clashmeta://")) {
            let (_, query, _) = splitFragmentAndQuery(cleaned)
            if (let Some(targetUrl) <- extractQueryParam(query, "url")) {
                let decodedUrl = stripUtf8BomAndTrim(targetUrl)
                if (isRemoteHttpUrl(decodedUrl)) {
                    return ImportPayloadResult(
                        true,
                        kind: Some(ImportPayloadKind.RemoteSubscription),
                        sourceLabel: "deep-link",
                        subscriptionUrl: decodedUrl,
                        decodedFromBase64: fromBase64
                    )
                }
                return ImportPayloadResult(
                    false,
                    error: Some(ControlError(
                        "IMPORT_BAD_DEEPLINK_URL",
                        "Deep link url= parameter is not a valid HTTP(S) URL",
                        detail: "prefix=${previewPrefix(decodedUrl)}"
                    ))
                )
            }
            return ImportPayloadResult(
                false,
                error: Some(ControlError(
                    "IMPORT_MISSING_DEEPLINK_URL",
                    "Deep link does not contain a url= query parameter",
                    detail: "prefix=${previewPrefix(cleaned)}"
                ))
            )
        }

        // Priority 2: Direct http:// or https:// subscription URL
        if (isRemoteHttpUrl(cleaned)) {
            return ImportPayloadResult(
                true,
                kind: Some(ImportPayloadKind.RemoteSubscription),
                sourceLabel: "direct-url",
                subscriptionUrl: cleaned,
                decodedFromBase64: fromBase64
            )
        }

        // Priority 3: Single or multi-line node share URI(s)
        let lines = cleaned.split("\n")
        let nodeNames = ArrayList<String>()
        let nodeBlocks = ArrayList<String>()
        var nodeLineCount: Int64 = 0
        var invalidNodeLine = ""
        for (rawLine in lines) {
            let line = stripUtf8BomAndTrim(rawLine)
            if (line.isEmpty()) {
                continue
            }
            if (isNodeShareUri(line)) {
                nodeLineCount++
                if (let Some((name, block)) <- parseNodeToYamlBlock(line, nodeLineCount)) {
                    nodeNames.add(name)
                    nodeBlocks.add(block)
                } else if (invalidNodeLine.isEmpty()) {
                    invalidNodeLine = previewPrefix(line)
                }
            }
        }
        if (nodeLineCount > 0) {
            if (nodeBlocks.size > 0) {
                let yaml = buildMinimalClashYaml(nodeNames, nodeBlocks)
                return ImportPayloadResult(
                    true,
                    kind: Some(ImportPayloadKind.NodeShareYaml),
                    sourceLabel: if (fromBase64) { "base64-node-uri" } else { "node-uri" },
                    yamlContent: yaml,
                    nodeCount: nodeBlocks.size,
                    decodedFromBase64: fromBase64
                )
            }
            return ImportPayloadResult(
                false,
                error: Some(ControlError(
                    "IMPORT_INVALID_NODE_URI",
                    "Detected node share URI scheme but failed to parse host/port/auth fields",
                    detail: "prefix=${invalidNodeLine}"
                ))
            )
        }

        // Priority 5 check BEFORE Base64 so YAML isn't accidentally rejected,
        // wait: YAML contains colons/spaces so it won't decode as Base64 anyway.
        // Priority 4: Base64 payload (decode once and recurse)
        if (depth < 1) {
            if (let Some(decoded) <- tryDecodeBase64(cleaned)) {
                let decodedTrimmed = stripUtf8BomAndTrim(decoded)
                if (!decodedTrimmed.isEmpty() && decodedTrimmed != cleaned) {
                    let inner = parseInternal(decodedTrimmed, depth + 1, true)
                    if (inner.ok) {
                        return inner
                    }
                }
            }
        }

        // Priority 5: Plaintext Clash YAML (relaxed detection)
        if (looksLikeClashYaml(cleaned)) {
            return ImportPayloadResult(
                true,
                kind: Some(ImportPayloadKind.PlainYaml),
                sourceLabel: if (fromBase64) { "base64-yaml" } else { "plain-yaml" },
                yamlContent: cleaned,
                decodedFromBase64: fromBase64
            )
        }

        return ImportPayloadResult(
            false,
            error: Some(ControlError(
                "IMPORT_UNRECOGNIZED",
                "Unrecognized import payload format",
                detail: "len=${cleaned.size}, prefix=${previewPrefix(cleaned)}"
            ))
        )
    }
}
