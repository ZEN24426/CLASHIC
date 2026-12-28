package raana_clash

import std.sync.Mutex
import mutsumi_contract.{setYamlUnmarshalHook, setYamlMarshalHook}
import raana_clash.yaml

private let codecInitMu: Mutex = Mutex()
private var codecRegistered: Bool = false

// Idempotently register raana_clash's YAML 1.2 codec into mutsumi_contract
// so mutsumi_core/mutsumi_outbound stay completely free of YAML parser deps.
public func registerProviderCodecs(): Unit {
    codecInitMu.lock()
    if (!codecRegistered) {
        setYamlUnmarshalHook({ text: String => yaml.Unmarshal(text) })
        setYamlMarshalHook({ value: Any => yaml.Marshal(value) })
        codecRegistered = true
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
