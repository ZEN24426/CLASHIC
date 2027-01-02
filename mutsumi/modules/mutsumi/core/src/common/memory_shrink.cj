package mutsumi_core.common

// 移动端退后台内存收缩钩子（纯仓颉，不新增任何 C 导出符号）。
//
// —— 仓颉 1.2.1 运行时环境变量（由 libcangjie-runtime.so 字符串表实证，2027-01-02 现取）——
//   堆与区域：cjHeapSize / cjRegionSize / cjPinnedRegionSize / cjLargeThresholdSize /
//             cjExemptionThreshold / cjHeapGrowth / cjHeapUtilization
//   GC 触发： cjGCThreshold / cjGCInterval / cjGarbageThreshold / cjBackupGCInterval /
//             cjAllocationRate / cjAllocationWaitTime / cjEnableGC / cjEnableAsyncAllocation
//   线程与栈：cjProcessorNum / cjStackSize / cjStackGrow
//   调试专用（移动端不要开）：cjEnableGwpAsan / cjGwpAsanSampleRate / cjHeapDumpLog /
//             cjHeapDumpOnOOM
//   移动端推荐口径：cjProcessorNum 收敛到 2（避免退后台仍占满核）、cjGCInterval 拉长到
//   秒级以减少空载唤醒、cjStackSize 取 128K~256K 控制线程栈占用；其余变量保持默认，
//   未在此列出的变量一律不存在，不要凭印象配置。
//
// —— 实证可用的 std.runtime 接口（同批编译运行验证，零告警）——
//   gc(heavy!: Bool)（旧名 GC 已 deprecated，本文件用 gc）
//   getGCCount() / isGCRunning() / getGCFreedSize() / getGCTime() /
//   getUsedHeapSize() / getMaxHeapSize() / getAllocatedHeapSize() /
//   getThreadCount() / getProcessorCount()

import std.collection.{ArrayList, HashMap}
import std.runtime.gc
import std.runtime.getGCCount
import std.runtime.getUsedHeapSize
import std.sync.Mutex

import mutsumi_base.common.pool
import mutsumi_core.component.tls

// ShrinkReport：一次收缩的实测结果（构造后零写入，值类型即可）。
public struct ShrinkReport {
    public let slabBytesFreed: Int64
    public let hookItemsDropped: Int64
    public let tlsSessionsPurged: Int64
    public let gcCountBefore: Int64
    public let gcCountAfter: Int64
    public let usedHeapBefore: Int64
    public let usedHeapAfter: Int64

    public init(slabBytesFreed: Int64, hookItemsDropped: Int64, tlsSessionsPurged: Int64,
        gcCountBefore: Int64, gcCountAfter: Int64, usedHeapBefore: Int64, usedHeapAfter: Int64) {
        this.slabBytesFreed = slabBytesFreed
        this.hookItemsDropped = hookItemsDropped
        this.tlsSessionsPurged = tlsSessionsPurged
        this.gcCountBefore = gcCountBefore
        this.gcCountAfter = gcCountAfter
        this.usedHeapBefore = usedHeapBefore
        this.usedHeapAfter = usedHeapAfter
    }
}

// 非激进收缩时每档保留的热水位块数（保证退后台回来第一波不重新分配）。
let WarmRetainPerBucket: Int64 = 2

class ShrinkHookTable {
    private let mu: Mutex = Mutex()
    private let hooks: HashMap<String, (Bool) -> Int64> = HashMap<String, (Bool) -> Int64>()

    func put(name: String, hook: (Bool) -> Int64): Unit {
        mu.lock()
        hooks.add(name, hook)
        mu.unlock()
    }

    func remove(name: String): Bool {
        mu.lock()
        let hit = hooks.contains(name)
        if (hit) {
            hooks.remove(name)
        }
        mu.unlock()
        return hit
    }

    func size(): Int64 {
        mu.lock()
        let n = hooks.size
        mu.unlock()
        return n
    }

    // snapshot：锁内只拍列表，钩子一律在锁外跑（钩子可能自行取锁，锁内回调易死锁）。
    func snapshot(): ArrayList<(Bool) -> Int64> {
        let out = ArrayList<(Bool) -> Int64>()
        mu.lock()
        for ((_, h) in hooks) {
            out.add(h)
        }
        mu.unlock()
        return out
    }
}

let shrinkHooks: ShrinkHookTable = ShrinkHookTable()

// RegisterShrinkHook：按名注册（同名覆盖 ⇒ 热重载重建不会堆钩子）。
public func RegisterShrinkHook(name: String, hook: (Bool) -> Int64): Unit {
    shrinkHooks.put(name, hook)
}

// UnregisterShrinkHook：按名注销（池关闭时调用，避免句柄随闭包泄漏）。
public func UnregisterShrinkHook(name: String): Bool {
    return shrinkHooks.remove(name)
}

public func ShrinkHookCount(): Int64 {
    return shrinkHooks.size()
}

// ShrinkMemory：幂等、线程安全的退后台收缩。
//   aggressive=false：SlabPool 保留极小热水位、跑全部钩子（均不清 TLS 会话）；
//   aggressive=true ：SlabPool 清空至 0、跑全部钩子、清过期 TLS 会话、触发完整 GC。
public func ShrinkMemory(aggressive: Bool): ShrinkReport {
    let usedBefore = getUsedHeapSize()
    let gcBefore = getGCCount()

    let retain = if (aggressive) { 0 } else { WarmRetainPerBucket }
    let slabFreed = pool.DefaultSlabPool.Trim(retain)

    var dropped: Int64 = 0
    for (h in shrinkHooks.snapshot()) {
        dropped += h(aggressive)
    }

    let purged = if (aggressive) { tls.PurgeExpiredTlsSessions() } else { 0 }

    gc(heavy: aggressive)

    return ShrinkReport(slabFreed, dropped, purged, gcBefore, getGCCount(), usedBefore, getUsedHeapSize())
}
