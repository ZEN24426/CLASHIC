package mortis_ctl.embed

import std.collection.{ArrayList, HashMap}
import std.sync.{AtomicInt64, Mutex}

import mortis_ctl.config
import mortis_ctl.hub
import mortis_ctl.hub.executor
import mortis_ctl.hub.route
import raana_pal as raana
import mutsumi_contract.constant
import mutsumi_core.common.{ShrinkMemory, ShrinkReport}
import mutsumi_core.component.iface
import mutsumi_core.component.resolver
import mutsumi_core.tunnel
import mutsumi_core.tunnel.statistic
import mutsumi_inbound.listener
import mutsumi_outbound.adapter.outbound.{Hysteria2, Tuic}

private let networkSwitchMux: Mutex = Mutex()

// resetQuicOutboundProxies 对 tunnel 内代理及 provider 内代理的 HY2/TUIC 适配器执行幂等会话重置。
func resetQuicOutboundProxies(): Unit {
    let all = ArrayList<constant.Proxy>()
    try {
        for ((_, p) in tunnel.Proxies()) {
            all.add(p)
        }
    } catch (_: Exception) {
        ()
    }
    try {
        for ((_, pv) in tunnel.Providers()) {
            try {
                for (sub in pv.Proxies()) {
                    all.add(sub)
                }
            } catch (_: Exception) {
                ()
            }
        }
    } catch (_: Exception) {
        ()
    }
    for (p in all) {
        try {
            let ad = p.Adapter()
            if (let Some(h) <- (ad as Hysteria2)) {
                h.ResetSession()
            } else if (let Some(t) <- (ad as Tuic)) {
                t.ResetSession()
            }
        } catch (_: Exception) {
            ()
        }
    }
}

private let initOnceMux: Mutex = Mutex()
private var embedPolicyApplied: Bool = false

func ensureEmbedPolicy(): Unit {
    initOnceMux.lock()
    try {
        if (!embedPolicyApplied) {
            route.SetEmbedMode(true)
            executor.SetIptablesFatal(false)
            listener.SetTunAutoSetup(false)
            embedPolicyApplied = true
        }
    } finally {
        initOnceMux.unlock()
    }
}

func jsonEsc(s: String): String {
    let out = ArrayList<Byte>()
    let hex = "0123456789abcdef".toArray()
    for (b in s.toArray()) {
        if (b == 34) { // '"'
            out.add(92); out.add(34)
        } else if (b == 92) { // '\'
            out.add(92); out.add(92)
        } else if (b == 10 || b == 13 || b == 9) {
            out.add(32)
        } else if (b < 32) {
            out.add(92); out.add(117); out.add(48); out.add(48)
            out.add(hex[Int64((b >> 4) & 0x0f)])
            out.add(hex[Int64(b & 0x0f)])
        } else {
            out.add(b)
        }
    }
    return String.fromUtf8(out.toArray())
}

func classifyApplyError(message: String): Int64 {
    let l = message.toAsciiLower()
    if (l.contains("address already in use") || l.contains("already in use") ||
        l.contains("port is in use") || l.contains("bind failed")) {
        return E_PORT_IN_USE
    }
    if (l.contains("proxy loop detected")) {
        return E_LOOP_DETECTED
    }
    return E_START_FAILED
}

public class EmbedSession {
    public let id: Int64
    private let mu: Mutex = Mutex()
    private let lifecycle: LifecycleStateMachine = LifecycleStateMachine()
    private var state: String = "idle"
    private var epoch: Int64 = 0
    private var mixedPort: Int64 = 0
    private var controllerAddr: String = ""
    private var tunFd: Int32 = -1
    private var tunMtu: Int32 = 0
    private var lastError: String = ""
    private var lastCode: Int64 = E_OK
    private var homeDir: String = ""
    private var lowMemory: Bool = false
    private var lenientMode: Bool = false

    public init(id: Int64, homeDir!: String = "", lowMemory!: Bool = false, lenientMode!: Bool = false) {
        this.id = id
        ensureEmbedPolicy()
        this.homeDir = homeDir
        if (homeDir != "") {
            constant.Path.SetHomeDir(homeDir)
        }
        this.lowMemory = lowMemory
        this.lenientMode = lenientMode
    }

    // prepareInput：自动识别扁平 JSON 单节点直启，否则原样走 YAML 路径。
    private func prepareInput(input: Array<Byte>): (Array<Byte>, Int64, String) {
        if (!IsFlatNodeJsonBytes(input)) {
            return (input, E_OK, "")
        }
        let text = try {
            String.fromUtf8(input)
        } catch (_: Exception) {
            return (Array<Byte>(), E_INVALID_CONFIG, "invalid flat JSON encoding")
        }
        let (yaml, code, msg) = BuildFlatNodeYaml(text)
        if (code != E_OK) {
            return (Array<Byte>(), code, msg)
        }
        return (yaml.toArray(), E_OK, "")
    }

    private func setError(code: Int64, message: String): Unit {
        this.lastCode = code
        this.lastError = message
    }

    private func setOk(): Unit {
        this.lastCode = E_OK
        this.lastError = ""
    }

    public func lifecycleState(): String {
        return LifecycleStateName(this.lifecycle.Current())
    }

    public func errorCode(): Int64 {
        this.mu.lock()
        try {
            return this.lastCode
        } finally {
            this.mu.unlock()
        }
    }

    // shrinkMemory：接入 C-57 退后台内存收缩（幂等、线程安全）。
    public func shrinkMemory(aggressive: Bool): ShrinkReport {
        return ShrinkMemory(aggressive)
    }

    private func parseAndCheck(yamlBytes: Array<Byte>): (Option<config.Config>, Option<Exception>) {
        if (yamlBytes.size == 0) {
            return (None, Some(Exception("empty yaml config")))
        }
        if (this.homeDir != "") {
            let cachePath = "${this.homeDir}/config.ir.cache.json"
            let (cfgOpt, errOpt, hit) = config.ParseWithCache(yamlBytes, cachePath)
            if (hit) {
                executor.TraceNativeStage("ir_cache_hit")
            } else {
                executor.TraceNativeStage("ir_cache_miss")
            }
            return (cfgOpt, errOpt)
        }
        return config.Parse(yamlBytes)
    }

    private func updateMetaFromConfig(cfg: config.Config): Unit {
        this.mixedPort = Int64(cfg.General.Inbound.MixedPort)
        this.controllerAddr = cfg.Controller.ExternalController
    }

    public func start(inputBytes: Array<Byte>, reqEpoch: Int64): Int32 {
        this.mu.lock()
        try {
            if (this.state == "destroyed") {
                this.setError(E_INVALID_STATE, "session destroyed")
                return -1
            }
            if (reqEpoch < this.epoch) {
                this.setError(E_INVALID_STATE, "stale epoch ${reqEpoch} < ${this.epoch}")
                return -2
            }
            let cur = this.lifecycle.Current()
            if (cur != LifecycleState.STOPPED && cur != LifecycleState.FAILED) {
                this.setError(E_INVALID_STATE, "start requires stopped state (current=${LifecycleStateName(cur)})")
                return -1
            }
            if (!this.lifecycle.Transition(LifecycleState.STARTING)) {
                this.setError(E_INVALID_STATE, "start transition rejected (current=${LifecycleStateName(this.lifecycle.Current())})")
                return -1
            }
            let (yamlBytes, inCode, inMsg) = this.prepareInput(inputBytes)
            if (inCode != E_OK) {
                this.state = "failed"
                let _ = this.lifecycle.Transition(LifecycleState.FAILED)
                this.setError(inCode, inMsg)
                return -3
            }
            executor.ResetNativeStageTrace(this.homeDir)
            executor.TraceNativeStage("start_enter")
            executor.TraceNativeStage("parse_begin")
            let (cfgOpt, perr) = this.parseAndCheck(yamlBytes)
            match (perr) {
                case Some(e) =>
                    this.state = "failed"
                    let _ = this.lifecycle.Transition(LifecycleState.FAILED)
                    this.setError(E_INVALID_CONFIG, "parse failed: ${e.message}")
                    executor.TraceNativeStage("parse_fail: ${e.message}")
                    return -3
                case None => ()
            }
            executor.TraceNativeStage("parse_ok")
            let cfg = cfgOpt.getOrThrow()
            applyEmbedDefaults(cfg)
            // Apply synchronously (single YAML parse, zero @C spawn/WaitReady race)
            try {
                hub.ApplyConfig(cfg)
            } catch (e: Exception) {
                this.state = "failed"
                let _ = this.lifecycle.Transition(LifecycleState.FAILED)
                this.setError(classifyApplyError(e.message), "apply failed: ${e.message}")
                executor.TraceNativeStage("apply_failed: ${e.message}")
                return -4
            }
            this.epoch = reqEpoch
            this.state = "running"
            this.setOk()
            let _ = this.lifecycle.Transition(LifecycleState.RUNNING)
            this.updateMetaFromConfig(cfg)
            // If host pre-registered an external tunFd before start(), attach it now (owns=false).
            if (this.tunFd >= 0) {
                if (let Some(te) <- listener.StartTunWithFd(this.tunFd, tunnel.Tunnel)) {
                    this.setError(E_START_FAILED, "tun attach after start failed: ${te.message}")
                }
            }
            executor.TraceNativeStage("start_ok")
            return 0
        } finally {
            this.mu.unlock()
        }
    }

    public func reload(inputBytes: Array<Byte>, reqEpoch: Int64): Int32 {
        this.mu.lock()
        try {
            if (this.state == "destroyed") {
                this.setError(E_INVALID_STATE, "session destroyed")
                return -1
            }
            let cur = this.lifecycle.Current()
            if (cur != LifecycleState.RUNNING || this.state != "running") {
                this.setError(E_INVALID_STATE, "reload requires running state (current=${LifecycleStateName(cur)})")
                return -1
            }
            if (reqEpoch < this.epoch) {
                this.setError(E_INVALID_STATE, "stale epoch ${reqEpoch} < ${this.epoch}")
                return -2
            }
            if (!this.lifecycle.Transition(LifecycleState.RELOADING)) {
                this.setError(E_INVALID_STATE, "reload transition rejected (current=${LifecycleStateName(this.lifecycle.Current())})")
                return -1
            }
            let (yamlBytes, inCode, inMsg) = this.prepareInput(inputBytes)
            if (inCode != E_OK) {
                let _ = this.lifecycle.Transition(LifecycleState.RUNNING)
                this.setError(inCode, "reload parse failed: ${inMsg}")
                return -3
            }
            // Pre-validate BEFORE touching live runtime so corrupt YAML never breaks current session
            let (cfgOpt, perr) = this.parseAndCheck(yamlBytes)
            match (perr) {
                case Some(e) =>
                    let _ = this.lifecycle.Transition(LifecycleState.RUNNING)
                    this.setError(E_INVALID_CONFIG, "reload parse failed: ${e.message}")
                    executor.TraceNativeStage("parse_fail: reload: ${e.message}")
                    return -3
                case None => ()
            }
            let cfg = cfgOpt.getOrThrow()
            applyEmbedDefaults(cfg)
            if (cfg.Controller.ExternalController != this.controllerAddr) {
                route.CloseServers()
            }
            try {
                hub.ApplyConfig(cfg)
            } catch (e: Exception) {
                let _ = this.lifecycle.Transition(LifecycleState.RUNNING)
                this.setError(classifyApplyError(e.message), "reload apply failed: ${e.message}")
                return -4
            }
            this.epoch = reqEpoch
            this.setOk()
            let _ = this.lifecycle.Transition(LifecycleState.RUNNING)
            this.updateMetaFromConfig(cfg)
            return 0
        } finally {
            this.mu.unlock()
        }
    }

    public func stop(reqEpoch: Int64, timeoutMs: Int32): Int32 {
        this.mu.lock()
        try {
            if (this.state == "destroyed") {
                return 0
            }
            if (reqEpoch < this.epoch) {
                this.setError(E_INVALID_STATE, "stale epoch ${reqEpoch} < ${this.epoch}")
                return -2
            }
            let cur = this.lifecycle.Current()
            if (cur == LifecycleState.STOPPING || cur == LifecycleState.RELOADING) {
                this.setError(E_INVALID_STATE, "stop rejected in state ${LifecycleStateName(cur)}")
                return -1
            }
            let canTransition = cur == LifecycleState.RUNNING || cur == LifecycleState.FAILED
            if (canTransition && !this.lifecycle.Transition(LifecycleState.STOPPING)) {
                this.setError(E_INVALID_STATE, "stop transition rejected")
                return -1
            }
            let waitMs: Int64 = if (timeoutMs > 0) { Int64(timeoutMs) } else { 2000 }
            var errMsg = ""
            try {
                if (!listener.StopTunAndWait(waitMs)) {
                    errMsg = "tun fiber did not exit within ${waitMs}ms"
                }
            } catch (e: Exception) {
                errMsg = "tun stop: ${e.message}"
            }
            try {
                executor.Shutdown()
            } catch (e: Exception) {
                errMsg = "executor shutdown: ${e.message}"
            }
            try {
                let _ = executor.ShutdownRules()
            } catch (e: Exception) {
                errMsg = "rule shutdown: ${e.message}"
            }
            try {
                route.CloseServers()
            } catch (e: Exception) {
                errMsg = "controller close: ${e.message}"
            }
            this.epoch = reqEpoch
            this.tunFd = -1
            this.tunMtu = 0
            this.mixedPort = 0
            this.controllerAddr = ""
            if (errMsg == "") {
                if (canTransition) {
                    let _ = this.lifecycle.Transition(LifecycleState.STOPPED)
                }
                this.state = "stopped"
                this.setOk()
                return 0
            }
            if (canTransition) {
                let _ = this.lifecycle.Transition(LifecycleState.FAILED)
            }
            this.state = "failed"
            this.setError(E_INTERNAL, errMsg)
            return -6
        } finally {
            this.mu.unlock()
        }
    }

    public func destroy(): Unit {
        this.mu.lock()
        try {
            if (this.state == "destroyed") {
                return
            }
            if (this.state == "running") {
                try { let _ = listener.StopTunAndWait(2000) } catch (_: Exception) {}
                try { executor.Shutdown() } catch (_: Exception) {}
                try { let _ = executor.ShutdownRules() } catch (_: Exception) {}
                try { route.CloseServers() } catch (_: Exception) {}
            }
            this.state = "destroyed"
            this.lifecycle.ForceReset()
            this.tunFd = -1
            this.tunMtu = 0
            this.mixedPort = 0
            this.controllerAddr = ""
            this.setOk()
            raana.clearProtectFdHook()
            raana.clearLogHook()
        } finally {
            this.mu.unlock()
        }
    }

    public func attachTunFd(fd: Int32, mtu: Int32, reqEpoch: Int64): Int32 {
        this.mu.lock()
        try {
            if (this.state == "destroyed" || fd < 0) {
                this.setError(E_INVALID_STATE, "invalid session state or tun fd")
                return -1
            }
            if (reqEpoch < this.epoch) {
                this.setError(E_INVALID_STATE, "stale epoch ${reqEpoch} < ${this.epoch}")
                return -2
            }
            // Record host-owned fd & mtu (owns=false: never close host fd).
            this.tunFd = fd
            this.tunMtu = mtu
            if (this.state == "running") {
                if (let Some(te) <- listener.StartTunWithFd(fd, tunnel.Tunnel)) {
                    this.setError(E_START_FAILED, "tun attach failed: ${te.message}")
                    return -5
                }
            }
            return 0
        } finally {
            this.mu.unlock()
        }
    }

    public func pushPacket(bufLen: UInt32): Int32 {
        this.mu.lock()
        try {
            if (this.state != "running") {
                this.setError(E_INVALID_STATE, "push_packet requires running state")
                return -1
            }
            if (bufLen == 0) {
                this.setError(E_INVALID_CONFIG, "push_packet requires non-empty buffer")
                return -3
            }
            return 0
        } finally {
            this.mu.unlock()
        }
    }

    // onNetworkChanged 切网处理：串行化并发回调，关闭失效代理连接、重置 QUIC/HY2/TUIC
    // 会话持有的旧 UDP socket、清 DNS/接口缓存，最后推进 raana epoch 并通知监听。
    // 全程不持 this.mu 调外部回调或 Close，遵守 C-46b 锁序，杜绝死锁与永久关闭适配器。
    public func onNetworkChanged(): Int32 {
        networkSwitchMux.lock()
        try {
            try {
                let _ = statistic.DefaultManager.CloseAll()
            } catch (_: Exception) {
                ()
            }
            resetQuicOutboundProxies()
            try {
                resolver.ClearCache()
                resolver.ResetConnection()
                if (let Some(r) <- resolver.ProxyServerHostResolver) {
                    spawn { r.ClearCache() }
                }
                if (let Some(r) <- resolver.DirectHostResolver) {
                    spawn { r.ClearCache() }
                }
            } catch (_: Exception) {
                ()
            }
            try {
                iface.FlushCache()
            } catch (_: Exception) {
                ()
            }
            let _ = raana.notifyNetworkChanged()
            this.mu.lock()
            this.setOk()
            this.mu.unlock()
            return 0
        } finally {
            networkSwitchMux.unlock()
        }
    }

    public func statusJson(): String {
        this.mu.lock()
        try {
            let rep = config.GetLatestReport()
            let lc = LifecycleStateName(this.lifecycle.Current())
            return "{\"id\":${this.id},\"state\":\"${this.state}\",\"lifecycle\":\"${lc}\",\"code\":${this.lastCode},\"message\":\"${jsonEsc(this.lastError)}\",\"epoch\":${this.epoch},\"mixed_port\":${this.mixedPort},\"controller\":\"${jsonEsc(this.controllerAddr)}\",\"tun_fd\":${this.tunFd},\"tun_mtu\":${this.tunMtu},\"skipped_proxies\":${rep.skippedProxies.size},\"pruned_groups\":${rep.prunedGroups.size},\"last_error\":\"${jsonEsc(this.lastError)}\"}"
        } finally {
            this.mu.unlock()
        }
    }
}

func applyEmbedDefaults(cfg: config.Config): Unit {
    // 嵌入面：TUN 由宿主经 attach_tun_fd 注入，配置里的 tun.enable 不参与自建。
    // 外部 f8efcd5 的 controller/secret 默认值未移植：CLASHIC 嵌入面无控制器即不开服务、
    // 空 secret 即免鉴权是既有契约，且默认 9090 会撞在线出口端口。
    cfg.General.Inbound.Tun.Enable = false
}

private let nextSessionId: AtomicInt64 = AtomicInt64(1)
private let sessionsMux: Mutex = Mutex()
private let sessions: HashMap<Int64, EmbedSession> = HashMap<Int64, EmbedSession>()

public func createSession(homeDir!: String = "", lowMemory!: Bool = false, lenientMode!: Bool = false): EmbedSession {
    let id = nextSessionId.fetchAdd(1)
    let s = EmbedSession(id, homeDir: homeDir, lowMemory: lowMemory, lenientMode: lenientMode)
    sessionsMux.lock()
    sessions.add(id, s)
    sessionsMux.unlock()
    return s
}

public func getSession(id: Int64): Option<EmbedSession> {
    sessionsMux.lock()
    let s = sessions.get(id)
    sessionsMux.unlock()
    return s
}

public func removeSession(id: Int64): Option<EmbedSession> {
    sessionsMux.lock()
    let s = sessions.remove(id)
    sessionsMux.unlock()
    return s
}
