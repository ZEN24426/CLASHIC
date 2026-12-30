package clashic_adapter.kernel

// 冻结面账：CLASHIC 的适配代码是照着 mutsumi v1.0.0 正式版的实测形态写的。
// 换内核指向后本文件的断言必须先复验，否则旧结论会静默失效（docs/mutsumi-ohos-gaps.md §6）。

public class KernelFrozenFace {
    // 冻结提交：tag v1.0.0
    public static let Commit: String = "55db8fa100db4b253849e8fce553c7778b98d6c9"
    public static let CommitShort: String = "55db8fa"
    public static let Tag: String = "v1.0.0"
    // 11 模块均为 cjc-version 1.2.1 / output-type static / -O2，含 [target.*] 段。
    public static let CjcVersion: String = "1.2.1"
    public static let Modules: Array<String> = [
        "mortis_ctl",
        "mutsumi_base",
        "mutsumi_contract",
        "mutsumi_core",
        "mutsumi_inbound",
        "mutsumi_log",
        "mutsumi_outbound",
        "mutsumi_proto",
        "mutsumi_schema",
        "raana_clash",
        "raana_pal",
    ]
    // QuicTLS 桥的 C 符号面：mutsumi_core/component/quic/tls_bridge.cj 声明 16 条，
    // libquictlsbridge.so 导出集须与此逐符号相等。
    // 桥重编后必须复跑 diff（scripts/verify-bridge.sh）。
    public static let QhTlsSymbols: Array<String> = [
        "qh_tls_new_client",
        "qh_tls_new_client_with_ca",
        "qh_tls_new_server",
        "qh_tls_new_server_pem",
        "qh_tls_set_transport_params",
        "qh_tls_export_keying_material",
        "qh_tls_handshake",
        "qh_tls_feed",
        "qh_tls_take_crypto",
        "qh_tls_take_secret",
        "qh_tls_take_peer_params",
        "qh_tls_is_done",
        "qh_tls_alert_code",
        "qh_tls_free_crypto",
        "qh_tls_free",
        "qh_tls_last_error",
    ]
    // 适配层照做的缺口编号，全文见 docs/mutsumi-ohos-gaps.md。
    public static let GapIds: Array<String> = [
        "G-1", "G-2", "G-3", "G-5",
        "B-1", "B-2", "B-3", "B-4", "B-5", "B-6", "B-7", "B-8",
        "P-1", "P-2",
        "N-1", "N-3", "N-4", "N-6", "N-7",
    ]
    // 内核收尾日志仍可能带旧引擎名，那是冻结面不得改 => 客户端一律按 IPC 结构化字段判定，
    // 禁止按日志文案匹配。
    public static let LogTextIsFrozen: Bool = true
}
