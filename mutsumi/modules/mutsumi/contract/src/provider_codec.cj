package mutsumi_contract

import std.collection.ArrayList
import std.sync.Mutex

private let yamlCodecMu: Mutex = Mutex()
private var yamlUnmarshalHook: Option<(String) -> Any> = None
private var yamlMarshalHook: Option<(Any) -> String> = None
private var yamlProxySpecsHook: Option<(String) -> Option<ArrayList<ProxySpec>>> = None
private var yamlRulePayloadHook: Option<(String) -> ArrayList<String>> = None

public func setYamlUnmarshalHook(fn: (String) -> Any): Unit {
    yamlCodecMu.lock()
    yamlUnmarshalHook = Some(fn)
    yamlCodecMu.unlock()
}

public func setYamlMarshalHook(fn: (Any) -> String): Unit {
    yamlCodecMu.lock()
    yamlMarshalHook = Some(fn)
    yamlCodecMu.unlock()
}

public func setYamlProxySpecsHook(fn: (String) -> Option<ArrayList<ProxySpec>>): Unit {
    yamlCodecMu.lock()
    yamlProxySpecsHook = Some(fn)
    yamlCodecMu.unlock()
}

public func setYamlRulePayloadHook(fn: (String) -> ArrayList<String>): Unit {
    yamlCodecMu.lock()
    yamlRulePayloadHook = Some(fn)
    yamlCodecMu.unlock()
}

public func clearYamlCodecs(): Unit {
    yamlCodecMu.lock()
    yamlUnmarshalHook = None
    yamlMarshalHook = None
    yamlProxySpecsHook = None
    yamlRulePayloadHook = None
    yamlCodecMu.unlock()
}

public func isYamlCodecRegistered(): Bool {
    yamlCodecMu.lock()
    let ok = yamlUnmarshalHook.isSome() && yamlMarshalHook.isSome() &&
        yamlProxySpecsHook.isSome() && yamlRulePayloadHook.isSome()
    yamlCodecMu.unlock()
    return ok
}

public func decodeYamlPayload(text: String): Any {
    yamlCodecMu.lock()
    let fnOpt = yamlUnmarshalHook
    yamlCodecMu.unlock()
    match (fnOpt) {
        case Some(fn) => return fn(text)
        case None => throw Exception("YAML provider decoder not registered")
    }
}

public func encodeYamlPayload(value: Any): String {
    yamlCodecMu.lock()
    let fnOpt = yamlMarshalHook
    yamlCodecMu.unlock()
    match (fnOpt) {
        case Some(fn) => return fn(value)
        case None => throw Exception("YAML provider encoder not registered")
    }
}

// Decodes a YAML proxy-provider document directly into strongly-typed ProxySpec list.
// Returns None when the document is a valid mapping without a `proxies` field.
// Throws on invalid YAML or schema mismatch so callers can fall back to V2Ray conversion.
public func decodeYamlProxySpecs(text: String): Option<ArrayList<ProxySpec>> {
    yamlCodecMu.lock()
    let fnOpt = yamlProxySpecsHook
    yamlCodecMu.unlock()
    match (fnOpt) {
        case Some(fn) => return fn(text)
        case None => throw Exception("YAML proxy specs decoder not registered")
    }
}

// Decodes a YAML rule-provider document directly into a string list (`payload` takes priority over `rules`).
public func decodeYamlRulePayload(text: String): ArrayList<String> {
    yamlCodecMu.lock()
    let fnOpt = yamlRulePayloadHook
    yamlCodecMu.unlock()
    match (fnOpt) {
        case Some(fn) => return fn(text)
        case None => throw Exception("YAML rule payload decoder not registered")
    }
}
