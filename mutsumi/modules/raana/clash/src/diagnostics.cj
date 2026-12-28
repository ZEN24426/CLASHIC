package raana_clash

import std.collection.ArrayList

func isHexByte(b: Byte): Bool {
    return (b >= 48 && b <= 57) || (b >= 65 && b <= 70) || (b >= 97 && b <= 102)
}

func isAlphaNumByte(b: Byte): Bool {
    return (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122)
}

func isDigitByte(b: Byte): Bool {
    return b >= 48 && b <= 57
}

func isKeyChar(b: Byte): Bool {
    return isAlphaNumByte(b) || b == 45 || b == 95 // '-' or '_'
}

func isUuidAt(bytes: Array<Byte>, idx: Int64): Bool {
    if (idx + 36 > bytes.size) {
        return false
    }
    if (idx > 0 && isAlphaNumByte(bytes[idx - 1])) {
        return false
    }
    if (idx + 36 < bytes.size && isAlphaNumByte(bytes[idx + 36])) {
        return false
    }
    var i: Int64 = 0
    while (i < 36) {
        let b = bytes[idx + i]
        if (i == 8 || i == 13 || i == 18 || i == 23) {
            if (b != 45) { return false }
        } else {
            if (!isHexByte(b)) { return false }
        }
        i += 1
    }
    return true
}

func parseIpv4At(bytes: Array<Byte>, idx: Int64): (Int64, Bool, Bool) {
    // Returns (endIdx, matched, isPublic)
    if (idx > 0 && (isAlphaNumByte(bytes[idx - 1]) || bytes[idx - 1] == 46)) {
        return (idx, false, false)
    }
    var pos = idx
    var octets = Array<Int64>(4, repeat: 0)
    var oi: Int64 = 0
    while (oi < 4) {
        var digits: Int64 = 0
        var val: Int64 = 0
        while (pos < bytes.size && isDigitByte(bytes[pos])) {
            val = val * 10 + Int64(bytes[pos] - 48)
            digits += 1
            pos += 1
            if (digits > 3) { return (idx, false, false) }
        }
        if (digits == 0 || val > 255) { return (idx, false, false) }
        octets[oi] = val
        if (oi < 3) {
            if (pos >= bytes.size || bytes[pos] != 46) { return (idx, false, false) }
            pos += 1
        }
        oi += 1
    }
    if (pos < bytes.size && (isAlphaNumByte(bytes[pos]) || bytes[pos] == 46)) {
        return (idx, false, false)
    }
    let a = octets[0]
    let b = octets[1]
    let isPrivate = (a == 10) || (a == 127) || (a == 0) ||
        (a == 192 && b == 168) ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 169 && b == 254)
    return (pos, true, !isPrivate)
}

func matchIpv6At(bytes: Array<Byte>, idx: Int64): (Int64, Bool, Bool) {
    // Matches IPv6 literals containing "::" or >= 2 colons of hex groups.
    // Returns (endIdx, matched, isPublic)
    if (idx > 0 && isHexByte(bytes[idx - 1])) {
        return (idx, false, false)
    }
    var pos = idx
    var colons: Int64 = 0
    var hexChars: Int64 = 0
    var hasDoubleColon = false
    while (pos < bytes.size) {
        let c = bytes[pos]
        if (isHexByte(c)) {
            hexChars += 1
            pos += 1
        } else if (c == 58) { // ':'
            if (pos + 1 < bytes.size && bytes[pos + 1] == 58) {
                hasDoubleColon = true
                colons += 2
                pos += 2
            } else {
                colons += 1
                pos += 1
            }
        } else {
            break
        }
    }
    // Strip trailing single colon (e.g. "2001:db8::1:443" edge or yaml key separator)
    while (pos > idx && bytes[pos - 1] == 58 && !(pos - 2 >= idx && bytes[pos - 2] == 58)) {
        pos -= 1
        colons -= 1
    }
    if (!hasDoubleColon && colons < 3) {
        return (idx, false, false)
    }
    if (colons < 2 || hexChars == 0) {
        return (idx, false, false)
    }
    let slice = String.fromUtf8(bytes[idx..pos])
    // Keep loopback "::1" and unspecified "::" unmasked
    if (slice == "::1" || slice == "::") {
        return (pos, true, false)
    }
    let lower = lowerAscii(slice)
    if (lower.startsWith("fe80:") || lower.startsWith("fc") || lower.startsWith("fd")) {
        return (pos, true, false)
    }
    return (pos, true, true)
}

func isSecretKey(lk: String): Bool {
    return lk == "password" || lk == "uuid" || lk == "public-key" || lk == "short-id" ||
        lk == "token" || lk == "private-key" || lk == "psk" || lk == "auth" ||
        lk == "secret" || lk == "obfs-password" || lk == "protocol-param" || lk == "obfs-param" ||
        lk == "private-key-passphrase" || lk == "authorization" || lk == "proxy-authorization" ||
        lk == "cookie" || lk == "set-cookie" || lk == "x-api-key" || lk == "x-auth-token" ||
        lk == "x-token" || lk == "x-access-token" || lk == "api-key" || lk == "x-secret"
}

func isBenignHeaderKey(lk: String): Bool {
    return lk == "user-agent" || lk == "accept" || lk == "accept-language" ||
        lk == "accept-encoding" || lk == "content-type" || lk == "cache-control" || lk == "pragma"
}

func isHostKey(lk: String): Bool {
    return lk == "server" || lk == "servername" || lk == "host" || lk == "sni"
}

func redactPathValue(raw: String): String {
    let trimmed = raw.trimAscii()
    if (trimmed.size == 0 || trimmed == "/") {
        return trimmed
    }
    // Strip optional query string and mask it
    let qParts = trimmed.split("?", 2)
    let base = qParts[0]
    let hasQuery = qParts.size > 1
    let segs = base.split("/")
    let sb = StringBuilder()
    var first = true
    var keptPrefix = false
    for (seg in segs) {
        if (first) {
            first = false
            if (seg == "") {
                continue
            }
        }
        sb.append("/")
        if (!keptPrefix && seg.size > 0 && seg.size <= 8 && lowerAscii(seg) != "" &&
            (lowerAscii(seg) == "ws" || lowerAscii(seg) == "grpc" || lowerAscii(seg) == "xhttp" ||
             lowerAscii(seg) == "api" || lowerAscii(seg) == "v2" || lowerAscii(seg) == "vless" ||
             lowerAscii(seg) == "vmess" || lowerAscii(seg) == "trojan" || lowerAscii(seg) == "sub")) {
            sb.append(seg)
            keptPrefix = true
        } else if (seg.size > 0) {
            sb.append("<redacted-path>")
        }
    }
    if (hasQuery) {
        sb.append("?<redacted>")
    }
    return sb.toString()
}

func appendStrBytes(out: ArrayList<Byte>, s: String): Unit {
    for (b in s.toArray()) {
        out.add(b)
    }
}

func appendSliceBytes(out: ArrayList<Byte>, bytes: Array<Byte>, start: Int64, end: Int64): Unit {
    var j = start
    while (j < end) {
        out.add(bytes[j])
        j += 1
    }
}

func redactLineKv(line: String, inHeadersBlock!: Bool = false): String {
    // Handle YAML/JSON/INI key: value or key=value pairs line-by-line while preserving quotes/UTF-8/structure.
    let bytes = line.toArray()
    let out = ArrayList<Byte>()
    var i: Int64 = 0
    while (i < bytes.size) {
        // Check for sensitive key name optionally preceded by whitespace/quote/comma/brace
        if (isKeyChar(bytes[i]) && (i == 0 || (!isKeyChar(bytes[i - 1]) && bytes[i - 1] != 46))) {
            var kEnd = i
            while (kEnd < bytes.size && isKeyChar(bytes[kEnd])) {
                kEnd += 1
            }
            let key = String.fromUtf8(bytes[i..kEnd])
            let lk = lowerAscii(key)
            let redactAsSecret = isSecretKey(lk) || (inHeadersBlock && !isHostKey(lk) && !isBenignHeaderKey(lk))
            if (redactAsSecret || isHostKey(lk) || lk == "path") {
                // Advance past optional closing quote, spaces, then ':' or '='
                var sep = kEnd
                if (sep < bytes.size && (bytes[sep] == 34 || bytes[sep] == 39)) {
                    sep += 1
                }
                while (sep < bytes.size && (bytes[sep] == 32 || bytes[sep] == 9)) {
                    sep += 1
                }
                if (sep < bytes.size && (bytes[sep] == 58 || bytes[sep] == 61)) {
                    let delim = sep
                    var vStart = delim + 1
                    while (vStart < bytes.size && (bytes[vStart] == 32 || bytes[vStart] == 9)) {
                        vStart += 1
                    }
                    // Preserve key through whitespace after delimiter
                    appendSliceBytes(out, bytes, i, vStart)
                    if (vStart >= bytes.size) {
                        i = vStart
                        continue
                    }
                    // Find value end respecting quotes / flow delimiters / comments
                    var vEnd = vStart
                    let q = bytes[vStart]
                    if (q == 34 || q == 39) {
                        vEnd = vStart + 1
                        while (vEnd < bytes.size) {
                            if (bytes[vEnd] == 92 && vEnd + 1 < bytes.size) {
                                vEnd += 2
                                continue
                            }
                            if (bytes[vEnd] == q) {
                                vEnd += 1
                                break
                            }
                            vEnd += 1
                        }
                        let inner = if (vEnd - vStart >= 2) {
                            String.fromUtf8(bytes[(vStart + 1)..(vEnd - 1)])
                        } else {
                            ""
                        }
                        if (redactAsSecret) {
                            out.add(q); appendStrBytes(out, "<redacted>"); out.add(q)
                        } else if (isHostKey(lk)) {
                            let lowerInner = lowerAscii(inner.trimAscii())
                            if (lowerInner == "localhost" || lowerInner == "127.0.0.1" || lowerInner == "::1" || lowerInner == "") {
                                out.add(q); appendStrBytes(out, inner); out.add(q)
                            } else {
                                out.add(q); appendStrBytes(out, "<redacted-host>"); out.add(q)
                            }
                        } else {
                            out.add(q); appendStrBytes(out, redactPathValue(inner)); out.add(q)
                        }
                    } else {
                        while (vEnd < bytes.size && bytes[vEnd] != 44 && bytes[vEnd] != 125 && bytes[vEnd] != 93 && bytes[vEnd] != 35) {
                            vEnd += 1
                        }
                        let rawVal = String.fromUtf8(bytes[vStart..vEnd]).trimAscii()
                        let trailing = if (vEnd > vStart && bytes[vEnd - 1] == 32) { " " } else { "" }
                        if (rawVal == "" || rawVal == "null" || rawVal == "~") {
                            appendSliceBytes(out, bytes, vStart, vEnd)
                        } else if (redactAsSecret) {
                            appendStrBytes(out, "<redacted>"); appendStrBytes(out, trailing)
                        } else if (isHostKey(lk)) {
                            let lv = lowerAscii(rawVal)
                            if (lv == "localhost" || lv == "127.0.0.1" || lv == "::1") {
                                appendStrBytes(out, rawVal); appendStrBytes(out, trailing)
                            } else {
                                appendStrBytes(out, "<redacted-host>"); appendStrBytes(out, trailing)
                            }
                        } else {
                            appendStrBytes(out, redactPathValue(rawVal)); appendStrBytes(out, trailing)
                        }
                    }
                    i = vEnd
                    continue
                }
            }
        }
        out.add(bytes[i])
        i += 1
    }
    return String.fromUtf8(out.toArray())
}

func redactGlobals(text: String): String {
    let bytes = text.toArray()
    let out = ArrayList<Byte>()
    var i: Int64 = 0
    while (i < bytes.size) {
        if (isUuidAt(bytes, i)) {
            for (b in "<redacted-uuid>".toArray()) { out.add(b) }
            i += 36
            continue
        }
        let (v4End, v4Ok, v4Pub) = parseIpv4At(bytes, i)
        if (v4Ok) {
            if (v4Pub) {
                for (b in "<redacted-ip>".toArray()) { out.add(b) }
            } else {
                var j = i
                while (j < v4End) { out.add(bytes[j]); j += 1 }
            }
            i = v4End
            continue
        }
        let (v6End, v6Ok, v6Pub) = matchIpv6At(bytes, i)
        if (v6Ok) {
            if (v6Pub) {
                for (b in "<redacted-ipv6>".toArray()) { out.add(b) }
            } else {
                var j = i
                while (j < v6End) { out.add(bytes[j]); j += 1 }
            }
            i = v6End
            continue
        }
        out.add(bytes[i])
        i += 1
    }
    return String.fromUtf8(out.toArray())
}

// Pure redaction helper for user-shareable troubleshooting logs and reports.
// Masks UUIDs, secret key/value fields, WS/xhttp path random segments, host/SNI values,
// and public IPv4/IPv6 addresses while keeping protocols, ports, line numbers, and UTF-8 intact.
func lineLeadingSpaces(line: String): Int64 {
    let b = line.toArray()
    var n: Int64 = 0
    while (n < b.size && (b[n] == 32 || b[n] == 9)) {
        n += 1
    }
    return n
}

public func redactSensitiveText(input: String): String {
    if (input.size == 0) {
        return ""
    }
    let lines = input.split("\n")
    let sb = StringBuilder()
    var first = true
    var headersIndent: Int64 = -1
    for (ln in lines) {
        if (!first) { sb.append("\n") }
        first = false
        let trimmed = ln.trimAscii()
        let indent = lineLeadingSpaces(ln)
        if (headersIndent >= 0 && trimmed.size > 0 && !trimmed.startsWith("#") && indent <= headersIndent) {
            headersIndent = -1
        }
        let inHdr = headersIndent >= 0 && trimmed.size > 0 && !trimmed.startsWith("#") && indent > headersIndent
        sb.append(redactGlobals(redactLineKv(ln, inHeadersBlock: inHdr)))
        let lt = lowerAscii(trimmed)
        if (lt == "headers:" || lt.startsWith("headers: #")) {
            headersIndent = indent
        }
    }
    return sb.toString()
}

public func buildDiagnosticBundleJson(
    report: TranslationReport,
    stage!: String = "",
    location!: String = "",
    reason!: String = "",
    snippet!: String = ""
): String {
    let effStage = if (stage != "") { stage } else { report.errorStage }
    let effLocation = if (location != "") { location } else { report.errorLocation }
    let effReason = if (reason != "") { reason } else { report.errorReason }
    let effSnippet = if (snippet != "") { snippet } else { report.errorSnippet }

    let sb = StringBuilder()
    sb.append("{\"format_version\":\"1.0\"")
    sb.append(",\"stage\":\"${jsonEscape(redactSensitiveText(effStage))}\"")
    sb.append(",\"location\":\"${jsonEscape(redactSensitiveText(effLocation))}\"")
    sb.append(",\"reason\":\"${jsonEscape(redactSensitiveText(effReason))}\"")
    sb.append(",\"redacted_snippet\":\"${jsonEscape(redactSensitiveText(effSnippet))}\"")
    sb.append(",\"total_proxies\":${report.totalProxies}")
    sb.append(",\"accepted_proxies\":${report.acceptedProxies}")
    sb.append(",\"skipped_proxies\":[")
    var i: Int64 = 0
    for (sp in report.skippedProxies) {
        if (i > 0) { sb.append(",") }
        sb.append("{\"index\":${sp.index},\"line\":${sp.line},\"name\":\"${jsonEscape(redactSensitiveText(sp.name))}\",\"type\":\"${jsonEscape(sp.proxyType)}\",\"reason\":\"${jsonEscape(redactSensitiveText(sp.reason))}\"}")
        i += 1
    }
    sb.append("],\"pruned_groups\":[")
    i = 0
    for (pg in report.prunedGroups) {
        if (i > 0) { sb.append(",") }
        sb.append("{\"group_name\":\"${jsonEscape(redactSensitiveText(pg.groupName))}\",\"removed_proxies\":${pg.removedProxies},\"fallback_direct\":${pg.fallbackDirect}}")
        i += 1
    }
    sb.append("],\"warnings\":[")
    i = 0
    for (w in report.warnings) {
        if (i > 0) { sb.append(",") }
        sb.append("\"${jsonEscape(redactSensitiveText(w))}\"")
        i += 1
    }
    sb.append("],\"parse_duration_us\":${report.parseDurationUs}}")
    return sb.toString()
}
