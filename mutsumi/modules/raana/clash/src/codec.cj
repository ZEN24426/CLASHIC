package raana_clash

import std.sync.Mutex
import mutsumi_contract.{
    isYamlCodecRegistered,
    setYamlUnmarshalHook,
    setYamlMarshalHook,
    setYamlProxySpecsHook,
    setYamlRulePayloadHook
}
import raana_clash.yaml

private let codecInitMu: Mutex = Mutex()

// Idempotently register raana_clash's YAML 1.2 codec into mutsumi_contract
// so mutsumi_core/mutsumi_outbound stay completely free of YAML parser deps.
public func registerProviderCodecs(): Unit {
    codecInitMu.lock()
    if (!isYamlCodecRegistered()) {
        setYamlUnmarshalHook({ text: String => yaml.Unmarshal(text) })
        setYamlMarshalHook({ value: Any => yaml.Marshal(value) })
        setYamlProxySpecsHook({ text: String => decodeYamlProxySpecsFromText(text) })
        setYamlRulePayloadHook({ text: String => decodeYamlRulePayloadFromText(text) })
    }
    codecInitMu.unlock()
}

private let latestReportMu: Mutex = Mutex()
private var latestReport: TranslationReport = TranslationReport()

public func SetLatestReport(rep: TranslationReport): Unit {
    latestReportMu.lock()
    latestReport = rep
    latestReportMu.unlock()
}

public func GetLatestReport(): TranslationReport {
    latestReportMu.lock()
    let r = latestReport
    latestReportMu.unlock()
    return r
}

public func GetLatestReportJson(): String {
    return GetLatestReport().toJson()
}
