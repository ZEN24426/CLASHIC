package mutsumi_core.rules.common

// 对齐 mihomo rules/common/domain*.go：Domain/DomainSuffix/DomainKeyword/DomainRegex/DomainWildcard。
// DomainRegex 的 regexp2（.NET 风格）以内置线性 Thompson NFA 引擎等价替代，IgnoreCase 一致。

import mutsumi_base.common.regex.NfaRegex

import mutsumi_base.common.utils.ToLower
import mutsumi_core.component.wildcard
import mutsumi_contract.constant

public class Domain <: constant.Rule {
    private let domainV: String
    private let adapterV: String

    public init(domain: String, adapter: String) {
        this.domainV = ToLower(domain)
        this.adapterV = adapter
    }

    public func RuleType(): constant.RuleType {
        return constant.RuleType.Domain
    }

    public func Match(metadata: constant.Metadata, _: constant.RuleMatchHelper): (Bool, String) {
        return (metadata.RuleHostLower() == domainV, adapterV)
    }

    public func Adapter(): String {
        return adapterV
    }

    public func Payload(): String {
        return domainV
    }

    public func ProviderNames(): Array<String> {
        return Array<String>(0, repeat: "")
    }
}

public class DomainSuffix <: constant.Rule {
    private let suffixV: String
    private let dotSuffixV: String
    private let adapterV: String

    public init(suffix: String, adapter: String) {
        let lower = ToLower(suffix)
        this.suffixV = lower
        this.dotSuffixV = "." + lower
        this.adapterV = adapter
    }

    public func RuleType(): constant.RuleType {
        return constant.RuleType.DomainSuffix
    }

    public func Match(metadata: constant.Metadata, _: constant.RuleMatchHelper): (Bool, String) {
        let domain = metadata.RuleHostLower()
        return (hasSuffixStr(domain, dotSuffixV) || domain == suffixV, adapterV)
    }

    public func Adapter(): String {
        return adapterV
    }

    public func Payload(): String {
        return suffixV
    }

    public func ProviderNames(): Array<String> {
        return Array<String>(0, repeat: "")
    }
}

public class DomainKeyword <: constant.Rule {
    private let keywordV: String
    private let adapterV: String

    public init(keyword: String, adapter: String) {
        this.keywordV = ToLower(keyword)
        this.adapterV = adapter
    }

    public func RuleType(): constant.RuleType {
        return constant.RuleType.DomainKeyword
    }

    public func Match(metadata: constant.Metadata, _: constant.RuleMatchHelper): (Bool, String) {
        return (metadata.RuleHostLower().contains(keywordV), adapterV)
    }

    public func Adapter(): String {
        return adapterV
    }

    public func Payload(): String {
        return keywordV
    }

    public func ProviderNames(): Array<String> {
        return Array<String>(0, repeat: "")
    }
}

public class DomainRegex <: constant.Rule {
    private let patternV: String
    private let regexV: NfaRegex
    private let adapterV: String

    public init(regex: String, adapter: String) {
        // regexp2.Compile(regex, regexp2.IgnoreCase) → NfaRegex ignoreCase（构造失败抛 IllegalArgumentException）
        this.patternV = regex
        this.regexV = NfaRegex(regex, ignoreCase: true)
        this.adapterV = adapter
    }

    public func RuleType(): constant.RuleType {
        return constant.RuleType.DomainRegex
    }

    public func Match(metadata: constant.Metadata, _: constant.RuleMatchHelper): (Bool, String) {
        return (regexV.matches(metadata.RuleHostLower()), adapterV)
    }

    public func Adapter(): String {
        return adapterV
    }

    public func Payload(): String {
        return patternV
    }

    public func ProviderNames(): Array<String> {
        return Array<String>(0, repeat: "")
    }
}

public class DomainWildcard <: constant.Rule {
    private let patternV: String
    private let adapterV: String

    public init(pattern: String, adapter: String) {
        this.patternV = ToLower(pattern)
        this.adapterV = adapter
    }

    public func RuleType(): constant.RuleType {
        return constant.RuleType.DomainWildcard
    }

    public func Match(metadata: constant.Metadata, _: constant.RuleMatchHelper): (Bool, String) {
        return (wildcard.Match(patternV, metadata.RuleHostLower()), adapterV)
    }

    public func Adapter(): String {
        return adapterV
    }

    public func Payload(): String {
        return patternV
    }

    public func ProviderNames(): Array<String> {
        return Array<String>(0, repeat: "")
    }
}

// 零分配逆序字节后缀匹配：从末尾比对可在首字节不匹配时快速短路，且避免 s[..] 子串堆分配。
func hasSuffixStr(s: String, suffix: String): Bool {
    let sl = s.size
    let sufl = suffix.size
    if (sl < sufl) {
        return false
    }
    let off = sl - sufl
    var i = sufl - 1
    while (i >= 0) {
        if (s[off + i] != suffix[i]) {
            return false
        }
        i -= 1
    }
    return true
}
