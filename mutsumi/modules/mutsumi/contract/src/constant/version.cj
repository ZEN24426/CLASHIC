package mutsumi_contract.constant

public let Meta: Bool = true
public let Version: String = "1.0.0"
public var BuildTime: String = "unknown time"
public let MihomoName: String = "mihomo"

// ---- CLASHIC-v2 宿主版本与构建元数据 / 特性开关（单一真源，宿主注入）----

// HostVersion：CLASHIC-v2 宿主内核版本，默认与 core/cjpm.toml、adapter/cjpm.toml 的 [package] version 对齐。
public var HostVersion: String = "2.0.0"

// BuildCommit：构建提交号，默认 unknown，可由构建环境经 SetHostBuildInfo 注入。
public var BuildCommit: String = "unknown"

// FeatureXhttp：XHTTP 传输特性开关，真实反映已编译的传输能力（outbound vless xhttp 等），默认开启。
public var FeatureXhttp: Bool = true

// SetHostBuildInfo：宿主注入构建元数据，非空参数才覆盖（空串保留当前值），零外部依赖、零 FFI。
public func SetHostBuildInfo(hostVersion: String, buildTime!: String = "", buildCommit!: String = ""): Unit {
    if (hostVersion.size > 0) {
        HostVersion = hostVersion
    }
    if (buildTime.size > 0) {
        BuildTime = buildTime
    }
    if (buildCommit.size > 0) {
        BuildCommit = buildCommit
    }
}

// SetFeatureXhttp：运行时 / 测试显式切换 XHTTP 特性开关。
public func SetFeatureXhttp(enabled: Bool): Unit {
    FeatureXhttp = enabled
}
