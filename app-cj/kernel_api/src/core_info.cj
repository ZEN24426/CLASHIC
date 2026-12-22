package kernel_api

/**
 * mutsumi 内核生命周期与运行时控制接口。
 *
 * 本接口是 Cangjie 应用与（另一个任务中重构的）mutsumi 内核之间的唯一边界，
 * 语义与原 `libclashic_core_info.so` 的 NAPI 面一一对应，差异仅有两处：
 *
 * 1. 同步阻塞取代 async——原 `*Async` 后缀的 Promise 语义由调用方线程承载；
 *    实现方保证可在任意工作线程调用，UI 线程不得直呼长耗时方法。
 * 2. 可预期失败以 `KernelException`（含固定 `stageCode`）取代 NAPI reject
 *    的消息文本；应用侧按 stageCode 分派，不解析消息。
 *
 * 命名保留原方法名（去掉 Async 后缀），便于与旧桥接层逐条对照。
 * epoch 参数均为 0..2^64-1 的十进制字符串（无前导零、无符号）。
 */
public interface CoreInfo {
    /** Go 运行时版本号。仅构建元数据，不证明内核能代理流量。 */
    func goRuntimeVersion(): String

    /** 当前生命周期纪元。 */
    func lifecycleEpoch(): String

    /**
     * 取消未完成的生命周期操作；返回被取消操作所属的纪元。
     * 与原 cancelLifecycleAsync 一致：返回字符串纪元。
     */
    func cancelLifecycle(): String

    /**
     * 在指定纪元上执行受检停止。
     * 返回 0 = 协调停止的熄灭证明（所有域与 TUN 干净汇合）——
     * 这是唯一被 CoreStop 接受的成功码，其余一律视为停止未证实。
     * epoch 失配立即失败（抛 KernelException）。
     */
    func stopChecked(epoch: String, timeoutMs: Int64): Int64

    /** 健康检查。返回 1 = 通过；0 = 不通过；异常 = 不可用。
     * groupIndex 0..255；timeoutMs 1..60000。 */
    func checkHealthAtEpoch(epoch: String, groupIndex: Int64, timeoutMs: Int64): Int64

    /** 取消指定纪元的健康检查。返回 1 = 已取消。 */
    func cancelHealthAtEpoch(epoch: String): Int64

    /**
     * 节点运行时操作。`operation` 取 NodeRuntimeOp 常量
     * （SNAPSHOT=1 PROBE=2 SELECT=3 AUTOMATIC=4 PROBE_ALL=5）。
     * 返回响应字节；None = 请求被拒绝或不可用。
     * 探测类操作要求 timeoutMs > 0（PROBE_ALL 上限 30000，其余 30000），
     * 快照/选择类要求 timeoutMs == 0；需要名字的操作要求名字 1..512 字节
     * 且不含 U+0000。响应上限 1 MiB。
     */
    func nodeRuntimeAtEpoch(epoch: String, operation: Int64, node: Array<UInt8>, timeoutMs: Int64): Option<Array<UInt8>>

    /** 替换禁用节点名单；返回 1 = 成功。最多 1000 个名字，每个 1..512 字节。 */
    func setDisabledNodesAtEpoch(names: Array<Array<UInt8>>, epoch: String): Int64

    /** 以受限包启动内核。返回 1 = 成功；11..16 = 固定发布阶段
     * （11=前置 12=捕获 13=纪元复核 14=监听收据 15=策略发布 16=panic）；
     * 121..125 保留策略展开诊断 341..345；131..136 保留 DNS 上游端点诊断 351..356。 */
    func launchBundleAtEpoch(doc: Array<UInt8>, resources: Array<BundleResource>,
        geo: Option<Array<UInt8>>, digest: Option<Array<UInt8>>, epoch: String, listenerConsent: Bool): Int64

    /** 离线内核资源计划。返回二进制计划（应用侧解码，见 ResourcePlanBinary 对应物）。
     * 策略拒绝 / 符号缺失 / 资源忙分别经 KernelException.stageCode = 199 / 200 / 182 族报告。 */
    func planRuleResources(doc: Array<UInt8>, epoch: String, listenerConsent: Bool): Array<UInt8>

    /** 拉取受保护规则。behavior: 1 = domain, 2 = ipcidr。返回规则体字节。
     * 上游失败经 stageCode 181..222 报告；可重试码为 182/216/217/218/222。 */
    func fetchProtectedRule(location: Array<UInt8>, behavior: Int64, epoch: String): Array<UInt8>

    /** 取消受保护规则拉取。返回 1 = 已取消。 */
    func cancelProtectedRuleFetch(epoch: String): Int64

    /** 在指定纪元上启动内核（全量模式，经 packet engine）。返回 1 = 成功。 */
    func launchAtEpoch(home: String, controllerSecret: String, epoch: String): Int64

    /** 在指定纪元上启动 TUN（全量模式）。返回 1 = 成功。 */
    func startTunAtEpoch(fd: Int64, epoch: String): Int64

    /** 在指定纪元上启动 TUN（受限模式）。返回 1 = 成功。 */
    func startRestrictedTunAtEpoch(fd: Int64, epoch: String): Int64
}

/** 节点运行时操作码（原 NodeRuntimeProtocol 常量）。 */
public class NodeRuntimeOp {
    public static let SNAPSHOT: Int64 = 1
    public static let PROBE: Int64 = 2
    public static let SELECT: Int64 = 3
    public static let AUTOMATIC: Int64 = 4
    public static let PROBE_ALL: Int64 = 5
}
