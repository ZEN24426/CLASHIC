package kernel_api

import std.collection.ArrayList

/** 十进制纪元校验：0 或无前导零的 1..2^64-1。 */
public func isValidEpoch(value: String): Bool {
    if (value == "0") {
        return true
    }
    let digits = "0123456789".toArray()
    let chars = value.toArray()
    if (chars.size == 0 || chars.size > 20 || !digits.contains(chars[0]) || chars[0] == digits[0]) {
        return false
    }
    for (c in chars) {
        if (!digits.contains(c)) {
            return false
        }
    }
    // 上界 18446744073709551615
    if (chars.size == 20) {
        let max = "18446744073709551615".toArray()
        var i = 0
        while (i < 20) {
            if (max[i] < chars[i]) {
                return false
            }
            if (max[i] > chars[i]) {
                break
            }
            i += 1
        }
    }
    return true
}

/**
 * 开发/测试用 CoreInfo 桩实现。
 *
 * 不连接任何真实内核；维护最小生命周期状态使上层状态机可移植测试：
 * - launch 系列把状态推进到 launched 并把纪元切换到调用纪元；
 * - stopChecked 在 launched 且纪元匹配时返回 0（熄灭证明）；
 * - 健康检查仅在 launched 时返回配置的探测结果；
 * - 全部调用记录到 `calls` 供测试断言。
 */
public class StubCoreInfo <: CoreInfo {
    private let healthResult: Int64
    private let nodeRuntimeReply: Option<Array<UInt8>>
    private var launched: Bool = false
    private var epoch: String = "0"
    public let calls: ArrayList<String> = ArrayList<String>()

    public init(healthResult!: Int64 = 1, nodeRuntimeReply!: Option<Array<UInt8>> = None) {
        this.healthResult = healthResult
        this.nodeRuntimeReply = nodeRuntimeReply
    }

    private func requireEpoch(value: String): Unit {
        if (!isValidEpoch(value)) {
            throw KernelArgumentException("invalid epoch")
        }
    }

    public func goRuntimeVersion(): String {
        calls.add("goRuntimeVersion")
        return "stub-1.0"
    }

    public func lifecycleEpoch(): String {
        calls.add("lifecycleEpoch")
        return epoch
    }

    public func cancelLifecycle(): String {
        calls.add("cancelLifecycle")
        return epoch
    }

    public func stopChecked(epoch: String, timeoutMs: Int64): Int64 {
        calls.add("stopChecked")
        requireEpoch(epoch)
        if (!launched || epoch != this.epoch) {
            throw KernelUnavailableException("core not running")
        }
        launched = false
        return 0
    }

    public func checkHealthAtEpoch(epoch: String, groupIndex: Int64, timeoutMs: Int64): Int64 {
        calls.add("checkHealthAtEpoch")
        requireEpoch(epoch)
        if (!launched || groupIndex < 0 || groupIndex > 255 || timeoutMs < 1 || timeoutMs > 60000) {
            throw KernelUnavailableException("health unavailable")
        }
        return healthResult
    }

    public func cancelHealthAtEpoch(epoch: String): Int64 {
        calls.add("cancelHealthAtEpoch")
        requireEpoch(epoch)
        return 1
    }

    public func nodeRuntimeAtEpoch(epoch: String, operation: Int64, node: Array<UInt8>, timeoutMs: Int64): Option<Array<UInt8>> {
        calls.add("nodeRuntimeAtEpoch")
        requireEpoch(epoch)
        if (operation < 1 || operation > 5) {
            return None
        }
        return nodeRuntimeReply
    }

    public func setDisabledNodesAtEpoch(names: Array<Array<UInt8>>, epoch: String): Int64 {
        calls.add("setDisabledNodesAtEpoch")
        requireEpoch(epoch)
        if (names.size > 1000) {
            return 0
        }
        return 1
    }

    public func launchBundleAtEpoch(doc: Array<UInt8>, resources: Array<BundleResource>,
        geo: Option<Array<UInt8>>, digest: Option<Array<UInt8>>, epoch: String, listenerConsent: Bool): Int64 {
        calls.add("launchBundleAtEpoch")
        requireEpoch(epoch)
        launched = true
        this.epoch = epoch
        return 1
    }

    public func planRuleResources(doc: Array<UInt8>, epoch: String, listenerConsent: Bool): Array<UInt8> {
        calls.add("planRuleResources")
        requireEpoch(epoch)
        return Array<UInt8>(2, repeat: 0)
    }

    public func fetchProtectedRule(location: Array<UInt8>, behavior: Int64, epoch: String): Array<UInt8> {
        calls.add("fetchProtectedRule")
        requireEpoch(epoch)
        if (behavior != 1 && behavior != 2) {
            throw KernelArgumentException("invalid behavior")
        }
        return Array<UInt8>(1, repeat: 0)
    }

    public func cancelProtectedRuleFetch(epoch: String): Int64 {
        calls.add("cancelProtectedRuleFetch")
        requireEpoch(epoch)
        return 1
    }

    public func launchAtEpoch(home: String, controllerSecret: String, epoch: String): Int64 {
        calls.add("launchAtEpoch")
        requireEpoch(epoch)
        launched = true
        this.epoch = epoch
        return 1
    }

    public func startTunAtEpoch(fd: Int64, epoch: String): Int64 {
        calls.add("startTunAtEpoch")
        requireEpoch(epoch)
        return 1
    }

    public func startRestrictedTunAtEpoch(fd: Int64, epoch: String): Int64 {
        calls.add("startRestrictedTunAtEpoch")
        requireEpoch(epoch)
        return 1
    }

    /** 测试辅助：当前是否处于 launched 状态。 */
    public func isLaunched(): Bool {
        return launched
    }
}

/**
 * 开发/测试用 ConfigInspection 桩实现。
 * 结果可配置；vault 锁维护单实例互斥状态；全部调用记录到 `calls`。
 */
public class StubConfigInspection <: ConfigInspection {
    private let inspection: InspectionResult
    private let nodeNames: Array<String>
    private let preflight: StartPreflightResult
    private var locked: Bool = false
    private var nextFd: Int64 = 7
    public let calls: ArrayList<String> = ArrayList<String>()

    public init(inspection!: InspectionResult = InspectionResult(0, Array<Int64>(70, repeat: 0), health: None, names: None, profileKey: None),
        nodeNames!: Array<String> = Array<String>(),
        preflight!: StartPreflightResult = StartPreflightResult()) {
        this.inspection = inspection
        this.nodeNames = nodeNames
        this.preflight = preflight
    }

    public func check(profile: Array<UInt8>): InspectionResult {
        calls.add("check")
        return inspection
    }

    public func getNodeNames(profile: Array<UInt8>): Array<String> {
        calls.add("getNodeNames")
        return nodeNames
    }

    public func startPreflight(profile: Array<UInt8>, approved: Bool): StartPreflightResult {
        calls.add("startPreflight")
        return preflight
    }

    public func tryVaultLock(root: String): Int64 {
        calls.add("tryVaultLock")
        if (locked) {
            return 1
        }
        locked = true
        return 0
    }

    public func releaseVaultLock(): Int64 {
        calls.add("releaseVaultLock")
        locked = false
        return 0
    }

    public func createVaultTemp(directory: String, name: String, token: String): Int64 {
        calls.add("createVaultTemp")
        nextFd += 1
        return nextFd - 1
    }

    /** 测试辅助。 */
    public func isLocked(): Bool {
        return locked
    }
}
