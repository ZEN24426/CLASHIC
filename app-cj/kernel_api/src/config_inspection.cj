package kernel_api

/**
 * 配置检查与 vault 服务接口。
 *
 * 语义与原 `libclashic_config_inspection.so` 的 NAPI 面一一对应。
 * 同步阻塞、KernelException 报错的约定与 CoreInfo 相同。
 */
public interface ConfigInspection {
    /** 离线检查配置文档，返回结构化结果（原 JSON 契约的类型化形式）。 */
    func check(profile: Array<UInt8>): InspectionResult

    /**
     * 读取节点名单。与 check 结果 counts[0] 一致：最多 1000 项，
     * 每项 1..512 字节、不含 U+0000、无重复。
     */
    func getNodeNames(profile: Array<UInt8>): Array<String>

    /** 启动前置检查（离线、固定阶段码）。approved = 用户已批准受限监听。 */
    func startPreflight(profile: Array<UInt8>, approved: Bool): StartPreflightResult

    /** 独占锁定 vault 目录。返回 0 = 成功；非 0 = 失败。进程内重入语义。 */
    func tryVaultLock(root: String): Int64

    /** 释放 vault 锁。返回 0 = 成功。 */
    func releaseVaultLock(): Int64

    /** 在目录内以排他方式创建名为 `<name>.tmp.<token>` 的临时文件。
     * 返回文件描述符 fd（>= 0）或负值失败码。fd 由调用方负责关闭。 */
    func createVaultTemp(directory: String, name: String, token: String): Int64
}
