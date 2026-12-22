package clashic_adapter.kernel

// 冻结面账：CLASHIC 的适配代码是照着 v1.0.0-rc1 的实测形态写的。
// 换内核指向后本文件的断言必须先复验，否则旧结论会静默失效（docs/mutsumi-ohos-gaps.md §6）。

public class KernelFrozenFace {
    // 冻结提交：tag v1.0.0-rc1
    public static let Commit: String = "1f9237b4a82a034be7b869a9c01703b68b8a6893"
    public static let CommitShort: String = "1f9237b"
    public static let Tag: String = "v1.0.0-rc1"
    // 9 模块均为 cjc-version 1.0.6 / output-type static / -O2，无 [target.*] 段。
    public static let CjcVersion: String = "1.0.6"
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
    ]
    // QuicTLS 桥的 C 符号面：mutsumi_core/component/quic/tls_bridge.cj 声明 15 条，
    // third_party/quictls/{,ohos/}libquictlsbridge.so 实测导出集与此逐符号相等。
    // 桥重编后必须复跑 diff（scripts/verify-bridge.sh）。
    public static let QhTlsSymbols: Array<String> = [
        "qh_tls_new_client",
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
    // 内核收尾日志里仍带旧引擎名（mutsumi-rc1 mortis_ctl/hub/executor/executor.cj:615），
    // 那是冻结面不得改 => 客户端一律按 IPC 结构化字段判定，禁止按日志文案匹配。
    public static let LogTextIsFrozen: Bool = true
}
