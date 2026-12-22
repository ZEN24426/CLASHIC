package clashic_adapter.kernel

import std.sync.{AtomicBool, Mutex}

import mortis_ctl.config
import mortis_ctl.hub
import mortis_ctl.hub.executor
import mortis_ctl.hub.route
import mutsumi_contract.constant
import mutsumi_core.tunnel
import mutsumi_inbound.listener
import mutsumi_log.log

// 嵌入式生命周期：把"CLI 进程"改写成"宿主进程内的一个可控实例"。
// 口径全部钉在 docs/mutsumi-ohos-gaps.md §2：
//   - 绝不调用 entry.ArmSignals()（B-2：信号处置是进程级独占，且必须贴线程组组长）
//   - 绝不进 Main(block: true)（B-1：常驻循环不可中断）
//   - route.SetEmbedMode(true) 必须是装配前的第一件事（§2.1）
//   - stop() 只能声明"已请求"，不能声明"已停干净"（B-6）
// 内核状态散在包顶层 var（B-3）=> 全进程只允许一个实例，Stop 之后按冷启对待。

public enum KernelState {
    | Idle
    | Assembling
    | Running
    | Stopping
    | Stopped
    | Unverified
}

public class StartReceipt {
    public let Ok: Bool
    public let Gate: GateReport
    public let Error: String

    init(ok: Bool, gate: GateReport, error: String) {
        Ok = ok
        Gate = gate
        Error = error
    }
}

private let instanceBorn = AtomicBool(false)

public class KernelInstance {
    private let mux = Mutex()
    private var state: KernelState = KernelState.Idle
    private var home: String = ""
    private var configBytes: Array<Byte> = Array<Byte>(0, repeat: 0)
    private var tunFd: Int32 = -1
    private var started = false
    private var stopped = false

    // 单实例守卫：内核没有 owner 结构体，第二个实例只会共享同一批全局 var（B-3）。
    public init(homeDir: String) {
        if (instanceBorn.swap(true)) {
            throw Exception("clashic.adapter: 内核全局态只允许一个实例（缺口 B-3），请复用已有 KernelInstance")
        }
        this.home = homeDir
        constant.Path.SetHomeDir(homeDir)
        route.SetEmbedMode(true)
    }

    public func currentState(): KernelState {
        mux.lock()
        let s = state
        mux.unlock()
        return s
    }

    // start：同步装配。provider/geo 装载在 executor 内部会阻塞（B-8），
    // 所以调用方要把它当"提交并等待"用，不能当瞬时操作。
    public func start(text: String, policy: GatePolicy): StartReceipt {
        let gate = gateConfig(text, policy)
        if (gate.rejected()) {
            return StartReceipt(false, gate, "配置被硬闸拦下：${gate.summary()}")
        }
        mux.lock()
        if (started) {
            mux.unlock()
            return StartReceipt(false, gate, "实例已装配过：换配置请走 reload")
        }
        state = KernelState.Assembling
        configBytes = text.toArray()
        var ok = false
        var why = ""
        try {
            if (let Some(e) <- hub.Parse(configBytes)) {
                why = e.message
            } else {
                started = true
                ok = true
            }
        } catch (e: Exception) {
            why = e.message
        }
        state = if (ok) { KernelState.Running } else { KernelState.Idle }
        mux.unlock()
        if (!ok) {
            log.Errorln("clashic.adapter: start failed: ${why}")
        }
        return StartReceipt(ok, gate, why)
    }

    // reload：原地换配置，不重启进程；走 hub.ApplyConfig（对齐 IPC 宿主 core/src/main.cj 的既有路径）。
    public func reload(text: String, policy: GatePolicy): Option<Exception> {
        let gate = gateConfig(text, policy)
        if (gate.rejected()) {
            return Some(Exception("配置被硬闸拦下：${gate.summary()}"))
        }
        mux.lock()
        var err: Option<Exception> = None
        try {
            if (!started) {
                err = Some(Exception("尚未 start，不接受 reload"))
            } else {
                configBytes = text.toArray()
                let (cfgOpt, parseErr) = executor.ParseWithBytes(configBytes)
                if (let Some(e) <- parseErr) {
                    err = Some(e)
                } else if (let Some(cfg) <- cfgOpt) {
                    hub.ApplyConfig(cfg)
                } else {
                    err = Some(Exception("配置解析未给出结果"))
                }
            }
        } catch (e: Exception) {
            err = Some(e)
        }
        mux.unlock()
        return err
    }

    // attachTun：把 VpnExtension 给的现成 fd 交给内核；内核侧 owns=false，不会关掉它。
    public func attachTun(fd: Int32): Option<Exception> {
        if (fd < 0) {
            return Some(Exception("非法 tunFd: ${fd}"))
        }
        mux.lock()
        var err: Option<Exception> = None
        try {
            err = listener.StartTunWithFd(fd, tunnel.Tunnel)
            if (err.isNone()) {
                tunFd = fd
            }
        } catch (e: Exception) {
            err = Some(e)
        }
        mux.unlock()
        return err
    }

    // detachTun：重连换 fd 时的前一步。缺口 G-1——内核没暴露 StopTun，
    // 这里只能借 listener.Cleanup()（它只清 Tun，见 executor.Shutdown 的同名调用）。
    public func detachTun(): Option<Exception> {
        mux.lock()
        var err: Option<Exception> = None
        try {
            listener.Cleanup()
            tunFd = -1
        } catch (e: Exception) {
            err = Some(e)
        }
        mux.unlock()
        return err
    }

    public func attachedFd(): Int32 {
        mux.lock()
        let f = tunFd
        mux.unlock()
        return f
    }

    // stop：尽力收尾。executor.Shutdown() 覆盖不到 REST 控制器、DNS server、各代理监听、
    // provider、NTP、statistic ticker（B-4/B-6）=> 一律标 Unverified，不假称停干净。
    public func stop(): KernelState {
        mux.lock()
        state = KernelState.Stopping
        try {
            detachTunLocked()
            executor.Shutdown()
        } catch (e: Exception) {
            log.Warnln("clashic.adapter: shutdown raised: ${e.message}")
        }
        stopped = true
        state = KernelState.Unverified
        let s = state
        mux.unlock()
        return s
    }

    private func detachTunLocked(): Unit {
        if (tunFd >= 0) {
            listener.Cleanup()
            tunFd = -1
        }
    }

    public func wasStopped(): Bool {
        return stopped
    }

    // ---- 控制面读侧边界 ----
    // 现在：兼容层仍走内核自带的 REST/WS（mortis_ctl.hub.route），由 core/ 的 IPC 宿主转发。
    // 以后：改读不可变快照（每操作最多 load 一次，沿调用链下传，禁止在被调函数里再取）。
    // 这里只把句柄递出去，不在适配层缓存快照——缓存等于自己造第二代全局态。
    public func snapshot(): tunnel.RuntimeSnapshot {
        return tunnel.currentSnapshot()
    }
}
