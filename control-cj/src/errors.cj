package clashic_control

/**
 * Structured error carried across all control-plane operations.
 * Raw error codes and human-readable details are preserved intact;
 * errors are never swallowed into generic placeholders.
 */
public class ControlError {
    public let code: String
    public let message: String
    public let detail: String

    public init(code: String, message: String, detail!: String = "") {
        this.code = code
        this.message = message
        this.detail = detail
    }

    public func toDisplayString(): String {
        if (this.detail.isEmpty()) {
            return "[${this.code}] ${this.message}"
        }
        return "[${this.code}] ${this.message}: ${this.detail}"
    }
}

public func isAsciiSpace(b: UInt8): Bool {
    return b == 32u8 || b == 9u8 || b == 10u8 || b == 13u8 || b == 11u8 || b == 12u8
}

public func stripUtf8BomAndTrim(input: String): String {
    var start: Int64 = 0
    let bytes = input.toArray()
    let len = bytes.size
    // Strip UTF-8 BOM (EF BB BF) if present (possibly preceded by whitespace? usually at index 0)
    if (len >= 3 && bytes[0] == 0xEFu8 && bytes[1] == 0xBBu8 && bytes[2] == 0xBFu8) {
        start = 3
    }
    while (start < len && isAsciiSpace(bytes[start])) {
        start++
    }
    var end: Int64 = len
    while (end > start && isAsciiSpace(bytes[end - 1])) {
        end--
    }
    if (start == 0 && end == len) {
        return input
    }
    if (start >= end) {
        return ""
    }
    return String.fromUtf8(bytes[start..end])
}

public func startsWithIgnoreCase(haystack: String, prefix: String): Bool {
    let h = haystack.toArray()
    let p = prefix.toArray()
    if (h.size < p.size) {
        return false
    }
    for (i in 0..p.size) {
        var a = h[i]
        var b = p[i]
        if (a >= 65u8 && a <= 90u8) {
            a = a + 32u8
        }
        if (b >= 65u8 && b <= 90u8) {
            b = b + 32u8
        }
        if (a != b) {
            return false
        }
    }
    return true
}

public func toLowerAscii(input: String): String {
    let bytes = input.toArray()
    let out = Array<UInt8>(bytes.size, repeat: 0u8)
    for (i in 0..bytes.size) {
        let b = bytes[i]
        if (b >= 65u8 && b <= 90u8) {
            out[i] = b + 32u8
        } else {
            out[i] = b
        }
    }
    return String.fromUtf8(out)
}

public func trimPrefixIgnoreCase(haystack: String, prefix: String): Option<String> {
    if (!startsWithIgnoreCase(haystack, prefix)) {
        return None
    }
    let h = haystack.toArray()
    let p = prefix.toArray()
    return Some(String.fromUtf8(h[p.size..h.size]))
}

public func hexVal(b: UInt8): Int64 {
    if (b >= 48u8 && b <= 57u8) {
        return Int64(b - 48u8)
    }
    if (b >= 65u8 && b <= 70u8) {
        return Int64(b - 55u8)
    }
    if (b >= 97u8 && b <= 102u8) {
        return Int64(b - 87u8)
    }
    return -1
}

public func urlDecode(input: String): String {
    let bytes = input.toArray()
    var out = Array<UInt8>(bytes.size, repeat: 0u8)
    var outLen: Int64 = 0
    var i: Int64 = 0
    while (i < bytes.size) {
        let b = bytes[i]
        if (b == 37u8 && i + 2 < bytes.size) {
            let hi = hexVal(bytes[i + 1])
            let lo = hexVal(bytes[i + 2])
            if (hi >= 0 && lo >= 0) {
                out[outLen] = UInt8((hi << 4) | lo)
                outLen++
                i += 3
                continue
            }
        }
        if (b == 43u8) {
            out[outLen] = 32u8
        } else {
            out[outLen] = b
        }
        outLen++
        i++
    }
    return String.fromUtf8(out[0..outLen])
}

public func hexCharUpper(n: UInt8): UInt8 {
    if (n < 10u8) {
        return 48u8 + n
    }
    return 55u8 + n
}

public func urlEncode(input: String): String {
    let bytes = input.toArray()
    var out = Array<UInt8>(bytes.size * 3, repeat: 0u8)
    var outLen: Int64 = 0
    for (b in bytes) {
        let isUnreserved = (b >= 65u8 && b <= 90u8) ||
            (b >= 97u8 && b <= 122u8) ||
            (b >= 48u8 && b <= 57u8) ||
            b == 45u8 || b == 95u8 || b == 46u8 || b == 126u8
        if (isUnreserved) {
            out[outLen] = b
            outLen++
        } else {
            out[outLen] = 37u8
            out[outLen + 1] = hexCharUpper((b >> 4) & 0x0Fu8)
            out[outLen + 2] = hexCharUpper(b & 0x0Fu8)
            outLen += 3
        }
    }
    return String.fromUtf8(out[0..outLen])
}

public func sliceAscii(input: String, start: Int64, end: Int64): String {
    let bytes = input.toArray()
    let s = if (start < 0) { 0 } else { start }
    let e = if (end > bytes.size) { bytes.size } else { end }
    if (s >= e) {
        return ""
    }
    return String.fromUtf8(bytes[s..e])
}
