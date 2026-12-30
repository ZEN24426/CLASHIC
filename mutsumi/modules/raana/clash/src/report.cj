package raana_clash

import std.collection.ArrayList

public class SkippedProxyReport {
    public let index: Int64
    public let name: String
    public let proxyType: String
    public let reason: String
    public let line: Int64

    public init(index: Int64, name: String, proxyType: String, reason: String, line!: Int64 = 0) {
        this.index = index
        this.name = name
        this.proxyType = proxyType
        this.reason = reason
        this.line = line
    }
}

public class PrunedGroupReport {
    public let groupName: String
    public let removedProxies: Int64
    public let fallbackDirect: Bool

    public init(groupName: String, removedProxies: Int64, fallbackDirect: Bool) {
        this.groupName = groupName
        this.removedProxies = removedProxies
        this.fallbackDirect = fallbackDirect
    }
}

func jsonEscape(s: String): String {
    let out = ArrayList<Byte>()
    let hex = "0123456789abcdef".toArray()
    for (b in s.toArray()) {
        if (b == 34) { // '"'
            out.add(92); out.add(34)
        } else if (b == 92) { // '\'
            out.add(92); out.add(92)
        } else if (b == 10) { // '\n'
            out.add(92); out.add(110)
        } else if (b == 13) { // '\r'
            out.add(92); out.add(114)
        } else if (b == 9) { // '\t'
            out.add(92); out.add(116)
        } else if (b < 32) {
            out.add(92); out.add(117); out.add(48); out.add(48)
            out.add(hex[Int64((b >> 4) & 0x0f)])
            out.add(hex[Int64(b & 0x0f)])
        } else {
            out.add(b)
        }
    }
    return String.fromUtf8(out.toArray())
}

public class TranslationReport {
    public var totalProxies: Int64 = 0
    public var acceptedProxies: Int64 = 0
    public var skippedProxies: ArrayList<SkippedProxyReport> = ArrayList<SkippedProxyReport>()
    public var prunedGroups: ArrayList<PrunedGroupReport> = ArrayList<PrunedGroupReport>()
    public var warnings: ArrayList<String> = ArrayList<String>()
    public var parseDurationUs: Int64 = 0
    public var errorStage: String = ""
    public var errorLocation: String = ""
    public var errorReason: String = ""
    public var errorSnippet: String = ""

    public init() {}

    public func toDiagnosticBundleJson(): String {
        return buildDiagnosticBundleJson(this)
    }

    public func toJson(): String {
        let sb = StringBuilder()
        sb.append("{\"total_proxies\":${totalProxies}")
        sb.append(",\"accepted_proxies\":${acceptedProxies}")
        sb.append(",\"skipped_proxies\":[")
        var i: Int64 = 0
        for (sp in skippedProxies) {
            if (i > 0) { sb.append(",") }
            sb.append("{\"index\":${sp.index},\"line\":${sp.line},\"name\":\"${jsonEscape(sp.name)}\",\"type\":\"${jsonEscape(sp.proxyType)}\",\"reason\":\"${jsonEscape(sp.reason)}\"}")
            i += 1
        }
        sb.append("],\"pruned_groups\":[")
        i = 0
        for (pg in prunedGroups) {
            if (i > 0) { sb.append(",") }
            sb.append("{\"group_name\":\"${jsonEscape(pg.groupName)}\",\"removed_proxies\":${pg.removedProxies},\"fallback_direct\":${pg.fallbackDirect}}")
            i += 1
        }
        sb.append("],\"warnings\":[")
        i = 0
        for (w in warnings) {
            if (i > 0) { sb.append(",") }
            sb.append("\"${jsonEscape(w)}\"")
            i += 1
        }
        sb.append("],\"parse_duration_us\":${parseDurationUs}")
        sb.append(",\"diagnostic\":${buildDiagnosticBundleJson(this)}}")
        return sb.toString()
    }
}
