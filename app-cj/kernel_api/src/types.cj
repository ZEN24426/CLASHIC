package kernel_api

/**
 * 离线配置检查结果 —— 原 libclashic_config_inspection.so `check()` JSON 契约的类型化形式。
 *
 * - `code`: 0..7。0 = 检查通过（无节点可上报）；7 = 完整结构化结果。
 * - `counts`: 恰 70 项类别计数，每项 0..10000。
 * - `health`: 内核的健康检查分组索引；-1 表示文档没有受控分组，否则按
 *   UTF-8 字节序落在 0..255。仅当前内核产生的结果才携带。
 *   它绝不来自节点的地区、分组名或分组在文档中的位置。
 * - `names`: 节点名单；仅当 `code != 0` 且调用方显式请求时存在。
 * - `profileKey`: 配置档案指纹；可选。
 */
public struct InspectionResult {
    public let code: Int64
    public let counts: Array<Int64>
    public let health: Option<Int64>
    public let names: Option<Array<String>>
    public let profileKey: Option<String>

    public init(code: Int64, counts: Array<Int64>, health!: Option<Int64> = None,
        names!: Option<Array<String>> = None, profileKey!: Option<String> = None) {
        this.code = code
        this.counts = counts
        this.health = health
        this.names = names
        this.profileKey = profileKey
    }
}

/**
 * 启动前置检查结果 —— 原 `startPreflight()` 返回的固定阶段码结构。
 * 全部字段是固定诊断码，绝不携带名称、URL、路径或载荷。
 *
 * - `stage`: 0=通过, 1=输入, 2=档案, 3=DNS, 4=文档, 5=结构, 6=规则。
 *   DNS 拒绝报 10 + 受限 DNS 问题编号（11..19；问题 2 被计划接受，不出现）。
 * - `dnsForms`: DNS 服务器形态位（bit: IPv4=1 IPv6=2 HOSTNAME=4 DOT=8 DOH=16 OTHER=32）。
 * - `filterCause`: fake-ip-filter 拒绝原因位（MODE=1 NOT_LIST=2 TOO_MANY=4 ENTRY_FORM=8
 *   DUPLICATE=16 GEOSITE=32 RULE_SET=64 GEOSITE_PRIVATE=128 ADDRESS=256）。
 * - `policyCause`: nameserver-policy 拒绝原因位（SHAPE=1 GEOSITE=2 RULE_SET=4
 *   WILDCARD=8 KEY_FORM=16 SERVER_FORM=32 DUPLICATE=64）。
 * - `topCause`: 四级顶层键分类码（PROFILE_ABSENT=256 PROFILE_BAD=512 SNIFFER_BAD=1024
 *   IPV6=2048 UNKNOWN_KEY=4096 TUN_DISABLED=8192 TUN_OTHER=16384
 *   EXPERIMENTAL_DISABLED=32768 EXPERIMENTAL_OTHER=65536 NTP_DISABLED=131072
 *   NTP_OTHER=262144 GEO=524288 LOG_PERFORMANCE=1048576
 *   INTERFACE_ROUTING=2097152 HOSTS=4194304）。
 */
public struct StartPreflightResult {
    public let stage: Int64
    public let dnsForms: Int64
    public let filterCause: Int64
    public let policyCause: Int64
    public let topCause: Int64

    public init(stage!: Int64 = 0, dnsForms!: Int64 = 0, filterCause!: Int64 = 0,
        policyCause!: Int64 = 0, topCause!: Int64 = 0) {
        this.stage = stage
        this.dnsForms = dnsForms
        this.filterCause = filterCause
        this.policyCause = policyCause
        this.topCause = topCause
    }
}

/** 受限启动的资源束条目：名字与内容均为原始字节。 */
public struct BundleResource {
    public let name: Array<UInt8>
    public let data: Array<UInt8>

    public init(name: Array<UInt8>, data: Array<UInt8>) {
        this.name = name
        this.data = data
    }
}
