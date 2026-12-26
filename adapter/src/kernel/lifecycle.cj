package clashic_adapter.kernel

import std.collection.ArrayList
import std.sync.{AtomicBool, Mutex}

import mortis_ctl.config
import mortis_ctl.hub.entry.{EmbedController, EmbedState}
import mortis_ctl.hub.executor
import mutsumi_contract.constant
import mutsumi_core.tunnel
import mutsumi_inbound.listener
import mutsumi_log.log

// 嵌入式生命周期：对齐 mutsumi v1.0.0 的 EmbedController（hub/entry/embed.cj）。
// 口径全部钉在 docs/mutsumi-ohos-gaps.md §2：
//   - 绝不调用 entry.ArmSignals()（B-2：信号处置是进程级独占，且必须贴线程组组长）
//   - 绝不进 Main(block: true)（B-1：常驻循环不可中断）
//   - EmbedController 构造即置 route.SetEmbedMode(true) 与 executor.SetIptablesFatal(false)
//   - Start/Reload 异步提交 + WaitReady；Stop 走可核验收尾清单（TUN/Shutdown/CloseServers）
// 内核状态散在包顶层 var（B-3）=> 全进程只允许一个实例，Stop 之后按冷启对待。

public enum KernelState {
    | Idle
    | Assembling
    | Running
    | Stopping
    | Stopped
    | Failed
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

public class StopReceipt {
    public let Ok: Bool
    public let State: KernelState
    public let Error: String

    init(ok: Bool, state: KernelState, error: String) {
        Ok = ok
        State = state
        Error = error
    }
}

// StartOptions：仅作用于本次 Start 的装配期覆盖（对齐旧 hub.ApplyConfig 前的 cfg 改写）。
public class StartOptions {
    public let OverrideSecret: Bool
    public let Secret: String
    public let ForceTunDisable: Bool

    public init(overrideSecret!: Bool = false, secret!: String = "", forceTunDisable!: Bool = false) {
        OverrideSecret = overrideSecret
        Secret = secret
        ForceTunDisable = forceTunDisable
    }
}

private let START_WAIT_MS: Int64 = 15000
private let RELOAD_WAIT_MS: Int64 = 15000
private let TUN_STOP_WAIT_MS: Int64 = 2000
private let instanceBorn = AtomicBool(false)

private func stateName(s: EmbedState): String {
    return match (s) {
        case EmbedState.Idle => "idle"
        case EmbedState.Starting => "starting"
        case EmbedState.Running => "running"
        case EmbedState.Failed => "failed"
        case EmbedState.Stopping => "stopping"
        case EmbedState.Stopped => "stopped"
    }
}

public class KernelInstance {
    private let mux = Mutex()
    private let controller: EmbedController
    private var home: String = ""
    private var tunFd: Int32 = -1
    private var unverified = false

    // 单实例守卫：内核没有 owner 结构体，第二个实例只会共享同一批全局 var（B-3）。
    // hardenSandbox=true 时关闭内核所有外部命令面（OHOS 沙箱：无 iptables/iproute2/NET_ADMIN）。
    public init(homeDir: String, hardenSandbox!: Bool = false) {
        if (instanceBorn.swap(true)) {
            throw Exception("clashic.adapter: 内核全局态只允许一个实例（缺口 B-3），请复用已有 KernelInstance")
        }
        this.controller = EmbedController()
        this.home = homeDir
        rebindHome(homeDir)
        if (hardenSandbox) {
            executor.SetNetfilterAllowed(false)
            listener.SetTunAutoSetup(false)
            // 总闸之外再加一层拒绝执行器：即使某条路径误探命令，也不会真正 fork/exec。
            executor.SetNetCmdRunner({ _: Array<String> =>
                (false, "clashic sandbox: external commands disabled")
            })
            listener.SetTunCmdRunner({ _: String => 1 })
        }
    }

    // rebindHome：同一进程内冷启到另一个 home（native 每次 Launch 可能给出同一目录）。
    public func rebindHome(homeDir: String): Unit {
        mux.lock()
        home = homeDir
        constant.Path.SetHomeDir(homeDir)
        constant.Path.SetConfig("${homeDir}/config.yaml")
        mux.unlock()
    }

    public func currentState(): KernelState {
        mux.lock()
        let u = unverified
        mux.unlock()
        return match (controller.State()) {
            case EmbedState.Idle => KernelState.Idle
            case EmbedState.Starting => KernelState.Assembling
            case EmbedState.Running => KernelState.Running
            case EmbedState.Stopping => KernelState.Stopping
            case EmbedState.Failed => KernelState.Failed
            case EmbedState.Stopped => if (u) { KernelState.Unverified } else { KernelState.Stopped }
        }
    }

    // start：硬闸 -> EmbedController.Start（异步）-> WaitReady。
    public func start(text: String, policy: GatePolicy, options!: StartOptions = StartOptions()): StartReceipt {
        let gate = gateConfig(text, policy)
        if (gate.rejected()) {
            return StartReceipt(false, gate, "配置被硬闸拦下：${gate.summary()}")
        }
        mux.lock()
        match (controller.State()) {
            case EmbedState.Running | EmbedState.Starting =>
                mux.unlock()
                return StartReceipt(false, gate, "实例已装配过：换配置请走 reload")
            case EmbedState.Stopping =>
                mux.unlock()
                return StartReceipt(false, gate, "实例正在停止，拒绝并发 start")
            case EmbedState.Failed =>
                // 上次装配失败：先按 EmbedController 的可证收尾清掉 Failed，再冷启。
                let _ = controller.Stop()
            case _ => ()
        }
        let bytes = text.toArray()
        let opts = ArrayList<(config.Config) -> Unit>()
        if (options.OverrideSecret) {
            let sec = options.Secret
            opts.add({ cfg: config.Config =>
                cfg.Controller.Secret = sec
            })
        }
        if (options.ForceTunDisable) {
            opts.add({ cfg: config.Config =>
                cfg.General.Inbound.Tun.Enable = false
            })
        }
        var why = ""
        var ok = false
        let submitErr = controller.Start(configBytes: bytes, options: opts.toArray())
        if (let Some(e) <- submitErr) {
            why = e.message
        } else if (!controller.WaitReady(START_WAIT_MS)) {
            why = "start 在 ${START_WAIT_MS}ms 内未完成（状态 ${stateName(controller.State())}）"
        } else {
            match (controller.State()) {
                case EmbedState.Running =>
                    ok = true
                case _ =>
                    why = match (controller.LastError()) {
                        case Some(m) => m
                        case None => "start 失败，内核未给出原因（状态 ${stateName(controller.State())}）"
                    }
            }
        }
        unverified = false
        mux.unlock()
        if (!ok) {
            log.Errorln("clashic.adapter: start failed: ${why}")
        }
        return StartReceipt(ok, gate, why)
    }

    // reload：硬闸 -> EmbedController.Reload（异步 hub.Parse 全链）-> WaitReady。
    public func reload(text: String, policy: GatePolicy): Option<Exception> {
        let gate = gateConfig(text, policy)
        if (gate.rejected()) {
            return Some(Exception("配置被硬闸拦下：${gate.summary()}"))
        }
        mux.lock()
        match (controller.State()) {
            case EmbedState.Running => ()
            case _ =>
                let stName = stateName(controller.State())
                mux.unlock()
                return Some(Exception("内核不在 Running（当前 ${stName}），不接受 reload"))
        }
        let bytes = text.toArray()
        // 先本地解析一次：把解析错误即时返回给调用方，同时避免旧 LastError 干扰成功判定。
        let (_, perr) = config.Parse(bytes)
        if (let Some(e) <- perr) {
            mux.unlock()
            return Some(e)
        }
        let beforeErr = match (controller.LastError()) {
            case Some(m) => m
            case None => ""
        }
        let submitErr = controller.Reload(bytes)
        if (let Some(e) <- submitErr) {
            mux.unlock()
            return Some(e)
        }
        if (!controller.WaitReady(RELOAD_WAIT_MS)) {
            mux.unlock()
            return Some(Exception("reload 在 ${RELOAD_WAIT_MS}ms 内未完成"))
        }
        let afterErr = match (controller.LastError()) {
            case Some(m) => m
            case None => ""
        }
        mux.unlock()
        if (afterErr != beforeErr && afterErr.startsWith("reload: ")) {
            return Some(Exception(afterErr))
        }
        return None
    }

    // attachTun：把 VpnExtension 给的现成 fd 交给内核；内核侧 owns=false，不会关掉它。
    // 换 fd 前先用 StopTunAndWait 证明旧读纤程已退出，避免旧纤程仍持有/轮询旧 fd。
    public func attachTun(fd: Int32): Option<Exception> {
        if (fd < 0) {
            return Some(Exception("非法 tunFd: ${fd}"))
        }
        mux.lock()
        match (controller.State()) {
            case EmbedState.Running => ()
            case _ =>
                let stName = stateName(controller.State())
                mux.unlock()
                return Some(Exception("内核未运行（当前 ${stName}），不能挂载 TUN fd"))
        }
        var err: Option<Exception> = None
        if (tunFd >= 0 || listener.TunActive()) {
            let stopped = try {
                listener.StopTunAndWait(TUN_STOP_WAIT_MS)
            } catch (e: Exception) {
                err = Some(Exception("停止旧 TUN 失败：${e.message}"))
                false
            }
            if (stopped) {
                tunFd = -1
            } else if (err.isNone()) {
                err = Some(Exception("旧 TUN 读纤程在 ${TUN_STOP_WAIT_MS}ms 内未退出，拒绝换 fd"))
            }
        }
        if (err.isNone()) {
            try {
                let e = listener.StartTunWithFd(fd, tunnel.Tunnel)
                if (let Some(x) <- e) {
                    err = Some(x)
                } else {
                    tunFd = fd
                }
            } catch (e: Exception) {
                err = Some(e)
            }
        }
        mux.unlock()
        return err
    }

    // detachTun：用 v1.0.0 的 StopTunAndWait 证明读纤程退出，不再借 listener.Cleanup。
    public func detachTun(timeoutMs!: Int64 = TUN_STOP_WAIT_MS): Option<Exception> {
        mux.lock()
        var err: Option<Exception> = None
        if (tunFd >= 0 || listener.TunActive()) {
            let stopped = try {
                listener.StopTunAndWait(timeoutMs)
            } catch (e: Exception) {
                err = Some(Exception("停止 TUN 失败：${e.message}"))
                false
            }
            if (stopped) {
                tunFd = -1
            } else if (err.isNone()) {
                err = Some(Exception("TUN 读纤程在 ${timeoutMs}ms 内未退出"))
            }
        } else {
            tunFd = -1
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

    // stop：先用宿主给的超时证明 TUN 退出，再走 EmbedController.Stop 的可证收尾清单
    // （TUN / executor.Shutdown / route.CloseServers）。全部成功才返回 Ok=true。
    public func stop(timeoutMs!: Int64 = TUN_STOP_WAIT_MS): StopReceipt {
        mux.lock()
        let problems = ArrayList<String>()
        let tunStopped = try {
            let ok = listener.StopTunAndWait(timeoutMs)
            if (!ok) {
                problems.add("tun read fiber did not exit within ${timeoutMs}ms")
            }
            ok
        } catch (e: Exception) {
            problems.add("tun stop: ${e.message}")
            false
        }
        if (tunStopped) {
            tunFd = -1
        }
        match (controller.State()) {
            case EmbedState.Starting =>
                // 装配在途：等它落到 Running/Failed 再 Stop（EmbedController 拒绝并发 Stop）。
                let _ = controller.WaitReady(START_WAIT_MS)
            case _ => ()
        }
        try {
            match (controller.Stop()) {
                case Some(e) => problems.add(e.message)
                case None => ()
            }
        } catch (e: Exception) {
            problems.add("embed stop: ${e.message}")
        }
        var ok = problems.size == 0
        var why = ""
        if (!ok) {
            for (p in problems) {
                if (why != "") {
                    why = why + "; "
                }
                why = why + p
            }
            log.Warnln("clashic.adapter: stop unverified: ${why}")
        }
        unverified = !ok
        let st = if (ok) { KernelState.Stopped } else { KernelState.Unverified }
        mux.unlock()
        return StopReceipt(ok, st, why)
    }

    public func wasStopped(): Bool {
        let s = currentState()
        return match (s) {
            case KernelState.Stopped | KernelState.Unverified => true
            case _ => false
        }
    }

    // ---- 控制面读侧边界 ----
    // 现在：兼容层仍走内核自带的 REST/WS（mortis_ctl.hub.route），由 core/ 的 IPC 宿主转发。
    // 以后：改读不可变快照（每操作最多 load 一次，沿调用链下传，禁止在被调函数里再取）。
    // 这里只把句柄递出去，不在适配层缓存快照——缓存等于自己造第二代全局态。
    public func snapshot(): tunnel.RuntimeSnapshot {
        return tunnel.currentSnapshot()
    }
}
