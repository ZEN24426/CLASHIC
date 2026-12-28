package raana_clash

import std.collection.HashMap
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

public func proxyIRToMapping(p: ProxyIR): HashMap<String, Any> {
    let m = HashMap<String, Any>()
    if (p.name != "") { m.add("name", p.name) }
    if (p.proxyType != "") { m.add("type", p.proxyType) }
    if (p.server != "") { m.add("server", p.server) }
    if (p.port > 0) { m.add("port", p.port) }
    if (p.network != "") { m.add("network", p.network) }
    if (p.tls) { m.add("tls", true) }
    if (p.udp) { m.add("udp", true) }
    if (p.sni != "") { m.add("sni", p.sni) }
    if (p.skipCertVerify) { m.add("skip-cert-verify", true) }
    if (p.uuid != "") { m.add("uuid", p.uuid) }
    if (p.password != "") { m.add("password", p.password) }
    if (p.cipher != "") { m.add("cipher", p.cipher) }
    for ((k, v) in p.extras) {
        m.add(k, v)
    }
    return m
}
