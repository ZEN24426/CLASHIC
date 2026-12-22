package clashic_adapter.kernel

import std.env.getVariable
import std.collection.HashMap

// 环境变量映射：CLASHIC_* -> 内核实际读的 CLASH_*。
// 内核侧的变量名是冻结面（mutsumi-rc1 mortis_ctl/hub/entry/entry.cj:87-103 的 fromEnv），
// 客户端不得要求内核改名，故在此单点做翻译。
public class EnvOverride {
    public let ClientKey: String
    public let KernelKey: String

    public init(client: String, kernel: String) {
        ClientKey = client
        KernelKey = kernel
    }
}

public func envOverrideTable(): Array<EnvOverride> {
    return [
        EnvOverride("CLASHIC_HOME_DIR", "CLASH_HOME_DIR"),
        EnvOverride("CLASHIC_CONFIG_FILE", "CLASH_CONFIG_FILE"),
        EnvOverride("CLASHIC_CONFIG_STRING", "CLASH_CONFIG_STRING"),
        EnvOverride("CLASHIC_AGE_SECRET_KEY", "CLASH_AGE_SECRET_KEY"),
        EnvOverride("CLASHIC_UI_DIR", "CLASH_OVERRIDE_EXTERNAL_UI_DIR"),
        EnvOverride("CLASHIC_CONTROLLER", "CLASH_OVERRIDE_EXTERNAL_CONTROLLER"),
        EnvOverride("CLASHIC_CONTROLLER_TLS", "CLASH_OVERRIDE_EXTERNAL_CONTROLLER_TLS"),
        EnvOverride("CLASHIC_CONTROLLER_UNIX", "CLASH_OVERRIDE_EXTERNAL_CONTROLLER_UNIX"),
        EnvOverride("CLASHIC_CONTROLLER_PIPE", "CLASH_OVERRIDE_EXTERNAL_CONTROLLER_PIPE"),
        EnvOverride("CLASHIC_CONTROLLER_ROUTING_MARK", "CLASH_OVERRIDE_EXTERNAL_CONTROLLER_ROUTING_MARK"),
        EnvOverride("CLASHIC_SECRET", "CLASH_OVERRIDE_SECRET"),
        // post-up / post-down 会让内核起外部进程（OHOS 沙箱不可用），
        // 因此不提供映射：见 docs/mutsumi-ohos-gaps.md §3.1 P-1。
    ]
}

// 读取客户端侧变量，产出内核可用的覆盖值（只含已设置的项）。
public func collectEnvOverrides(): HashMap<String, String> {
    let out = HashMap<String, String>()
    for (o in envOverrideTable()) {
        if (let Some(v) <- getVariable(o.ClientKey)) {
            out[o.KernelKey] = v
        }
    }
    return out
}
