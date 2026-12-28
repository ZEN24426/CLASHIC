package mutsumi_contract

import std.sync.Mutex

private let yamlCodecMu: Mutex = Mutex()
private var yamlUnmarshalHook: Option<(String) -> Any> = None
private var yamlMarshalHook: Option<(Any) -> String> = None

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

public func clearYamlCodecs(): Unit {
    yamlCodecMu.lock()
    yamlUnmarshalHook = None
    yamlMarshalHook = None
    yamlCodecMu.unlock()
}

public func isYamlCodecRegistered(): Bool {
    yamlCodecMu.lock()
    let ok = yamlUnmarshalHook.isSome() && yamlMarshalHook.isSome()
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
