package clashicohos

// CLASHIC OHOS 内核 C ABI（mutsumi 实现，@C 导出）。
// 对齐 app/entry/src/main/cpp/core_*_napi.c 使用的 Clashic* 符号：
// launch / startTun / stop / health / epoch / free。其余导出先返回失败并记录。

import std.convert.*
import std.collection.{ArrayList, HashMap, HashSet}
import std.fs
import std.net as snet
import std.sync.{AtomicBool, AtomicInt64, Mutex}
import std.time.*

import mutsumi_outbound.adapter.outboundgroup
import mutsumi_base.common.context
import mutsumi_schema.common.json
import mutsumi_base.common.net
import mutsumi_base.common.utils.{AnyMapGet, AnyMapLen, IsAnyMap, NewUInt16Ranges, TrimSpace}
import mutsumi_schema.common.yaml
import mortis_ctl.config
import mutsumi_contract.constant
import mutsumi_log.log
import mutsumi_core.tunnel
import clashic_adapter.kernel.{GatePolicy, KernelInstance, StartOptions}

@C
foreign func free(p: CString): Unit

@C
foreign func close(fd: Int32): Int32

let st = Mutex()
var epochV: UInt64 = 0
var launched: Bool = false
var tunErrorV: String = ""
var homeDirV: String = ""
var tunFdV: Int32 = -1
var kernel: Option<KernelInstance> = None
let kernelMux = Mutex()
var nodeManual: String = ""
var nodeRestore: String = ""
let nodeStateMutex = Mutex()
let nodeResults: HashMap<String, Int64> = HashMap<String, Int64>()
let disabledNames: HashSet<String> = HashSet<String>()
let nodeTestUrl: String = "https://www.gstatic.com/generate_204"

let groupTypes: Array<constant.AdapterType> = [
    constant.AdapterType.Selector, constant.AdapterType.Fallback, constant.AdapterType.URLTest,
    constant.AdapterType.LoadBalance, constant.AdapterType.Relay, constant.AdapterType.Compatible,
    constant.AdapterType.Direct, constant.AdapterType.Reject, constant.AdapterType.RejectDrop,
    constant.AdapterType.Pass, constant.AdapterType.PassRule, constant.AdapterType.Rematch,
    constant.AdapterType.Dns
]

func isGroupType(t: constant.AdapterType): Bool {
    for (x in groupTypes) {
        if (x == t) { return true }
    }
    return false
}

func leafProxies(): ArrayList<constant.Proxy> {
    let out = ArrayList<constant.Proxy>()
    for (name in tunnel.Proxies().keys()) {
        if (let Some(p) <- tunnel.Proxies().get(name)) {
            if (!isGroupType(p.Type())) {
                out.add(p)
            }
        }
    }
    return out
}

func finalMatchTarget(): Option<constant.Proxy> {
    let rules = tunnel.Rules()
    var name = ""
    for (r in rules) {
        if (r.RuleType() == constant.RuleType.MATCH) {
            name = r.Adapter()
        }
    }
    if (name == "") { return None }
    return tunnel.Proxies().get(name)
}

func effectiveName(target: Option<constant.Proxy>): String {
    var pOpt = target
    var depth = 0
    while (depth < 256) {
        match (pOpt) {
            case Some(p) =>
                let adapterV = p.Adapter()
                if (adapterV is outboundgroup.ProxyGroup) {
                    let g = (adapterV as outboundgroup.ProxyGroup).getOrThrow()
                    let now = g.Now()
                    if (now == "" || now == p.Name()) {
                        // 分组尚未选出叶子：取第一个非分组成员作为展示值，否则为空。
                        for (m in g.Proxies()) {
                            if (!isGroupType(m.Type())) { return m.Name() }
                        }
                        return ""
                    }
                    pOpt = tunnel.Proxies().get(now)
                    if (pOpt.isNone()) { return "" }
                } else {
                    return p.Name()
                }
            case None =>
                return ""
        }
        depth += 1
    }
    return ""
}

func nodeStatus(name: String, p: constant.Proxy): Int64 {
    nodeStateMutex.lock()
    let measured = nodeResults.get(name)
    let disabled = disabledNames.contains(name)
    nodeStateMutex.unlock()
    if (disabled) { return -3 }
    if (let Some(v) <- measured) {
        if (v > 0) { return v }
        return -2
    }
    // 没有本会话探测结果时，读取内核已有历史（任意测试 URL）。
    let hist = p.DelayHistory()
    if (hist.size > 0) {
        let last = hist[hist.size - 1]
        if (last.Delay > 0 && last.Delay < 65535) { return Int64(last.Delay) }
    }
    return -1
}

func snapshotJSON(): String {
    let target = finalMatchTarget()
    let eff = effectiveName(target)
    nodeStateMutex.lock()
    let manual = nodeManual
    nodeStateMutex.unlock()
    let nodes = ArrayList<Any>()
    for (p in leafProxies()) {
        let item = HashMap<String, Any>()
        item.add("name", p.Name())
        let st = nodeStatus(p.Name(), p)
        if (st == -3) {
            item.add("status", "disabled")
            item.add("delayMs", Int64(0))
            item.add("selectable", false)
        } else if (st > 0) {
            item.add("status", "measured")
            item.add("delayMs", st)
            item.add("selectable", true)
        } else if (st == -2) {
            item.add("status", "unreachable")
            item.add("delayMs", Int64(0))
            item.add("selectable", false)
        } else {
            item.add("status", "untested")
            item.add("delayMs", Int64(0))
            item.add("selectable", true)
        }
        nodes.add(item)
    }
    let root = HashMap<String, Any>()
    root.add("effective", eff)
    root.add("manual", manual)
    root.add("nodes", nodes)
    root.add("startupPending", false)
    return json.MarshalNoEscapeHTML(root)
}

func probeUrlFor(target: Option<constant.Proxy>): String {
    match (target) {
        case Some(p) =>
            try {
                let root = json.Parse(String.fromUtf8(p.Adapter().MarshalJSON()))
                if (let Some(m) <- (root as HashMap<String, Any>)) {
                    if (let Some(u) <- m.get("testUrl")) {
                        if (u is String) {
                            let text = (u as String).getOrThrow()
                            if (text != "") { return text }
                        }
                    }
                }
            } catch (_: Exception) {}
        case None => ()
    }
    return nodeTestUrl
}

func probeBounded(name: String, timeoutMs: Int64, testUrl: String): Int64 {
    let done = AtomicBool(false)
    let result = AtomicInt64(-2)
    spawn {
        try {
            let pOpt = tunnel.Proxies().get(name)
            if (let Some(p) <- pOpt) {
                let (ctx, cancel) = context.WithTimeout(context.Background(),
                    Duration.millisecond * timeoutMs)
                var delay: UInt16 = 0
                try {
                    delay = p.URLTest(ctx, testUrl, NewUInt16Ranges("200-299"))
                } catch (_: Exception) {
                    delay = 0
                } finally {
                    cancel()
                }
                if (delay > 0) { result.store(Int64(delay)) } else { result.store(-2) }
            }
        } catch (_: Exception) {}
        done.store(true)
    }
    let deadline = nowMsO() + timeoutMs + 500
    while (!done.load() && nowMsO() < deadline) {
        sleep(Duration.millisecond * 10)
    }
    let v = if (done.load()) { result.load() } else { -2 }
    nodeStateMutex.lock()
    try { nodeResults.add(name, v) } finally { nodeStateMutex.unlock() }
    return v
}

func probeOne(name: String, timeoutMs: Int64, testUrl: String): Unit {
    let pOpt = tunnel.Proxies().get(name)
    if (pOpt.isNone()) { return }
    let (ctx, cancel) = context.WithTimeout(context.Background(),
        Duration.millisecond * timeoutMs)
    var delay: UInt16 = 0
    try {
        delay = pOpt.getOrThrow().URLTest(ctx, testUrl, NewUInt16Ranges("200-299"))
    } catch (_: Exception) {
        delay = 0
    } finally {
        cancel()
    }
    nodeStateMutex.lock()
    try {
        if (delay > 0) {
            nodeResults.add(name, Int64(delay))
        } else {
            nodeResults.add(name, -2)
        }
    } finally {
        nodeStateMutex.unlock()
    }
}

func nowMsO(): Int64 {
    return DateTime.now().toUnixTimeStamp().toMilliseconds()
}

func errCString(msg: String): CString {
    return unsafe { LibC.mallocCString(msg) }
}

func okCString(): CString {
    return unsafe { LibC.mallocCString("") }
}

func configPathOf(home: String): String {
    return "${home}/config.yaml"
}

func kernelFor(home: String): KernelInstance {
    kernelMux.lock()
    var out: Option<KernelInstance> = None
    match (kernel) {
        case Some(x) =>
            x.rebindHome(home)
            out = Some(x)
        case None =>
            let n = KernelInstance(home, hardenSandbox: true)
            kernel = Some(n)
            out = Some(n)
    }
    kernelMux.unlock()
    return out.getOrThrow()
}

func launchCore(home: String, secret: String): String {
    let path = configPathOf(home)
    constant.Path.SetHomeDir(home)
    constant.Path.SetConfig(path)
    if (let Some(e) <- config.Init(home)) {
        return "config directory error: ${e.message}"
    }
    var buf: Array<Byte> = Array<Byte>(0, repeat: 0)
    try {
        buf = fs.File.readFrom(path)
    } catch (e: Exception) {
        return "parse config error: ${e.message}"
    }
    let (cfgOpt, perr) = config.Parse(buf)
    if (perr.isSome()) {
        return "parse config error: ${perr.getOrThrow().message}"
    }
    if (cfgOpt.isNone()) {
        return "config not found: ${path}"
    }
    let cfg = cfgOpt.getOrThrow()
    let k = kernelFor(home)
    // OHOS 沙箱：tun.enable 由启动 options 强制置 false（fd 只走 attachTun），
    // 同时保持 netfilter/TUN auto-setup 总闸关闭（KernelInstance hardenSandbox=true）。
    let policy = GatePolicy(onDevice: true, forceTunDisable: true)
    let options = StartOptions(overrideSecret: true, secret: secret, forceTunDisable: true)
    let receipt = k.start(String.fromUtf8(buf), policy, options: options)
    if (!receipt.Ok) {
        return "start core error: ${receipt.Error}"
    }
    homeDirV = home
    // 等待外部控制器可连通（Clashic ArkTS UI 依赖本地 REST）
    let addr = cfg.Controller.ExternalController
    if (addr != "") {
        let hp = try {
            net.SplitHostPort(addr)
        } catch (_: Exception) {
            return ""
        }
        let start = nowMsO()
        while (nowMsO() - start < 3000) {
            try {
                let s = snet.TcpSocket(snet.IPSocketAddress(snet.IPAddress.parse(hp.Host), UInt16(Int64.parse(hp.Port))))
                s.connect()
                s.close()
                return ""
            } catch (_: Exception) {
                sleep(Duration.millisecond * 100)
            }
        }
        let stopReceipt = k.stop(timeoutMs: 3000)
        if (!stopReceipt.Ok) {
            log.Warnln("clashic: stop after unreachable controller unverified: ${stopReceipt.Error}")
        }
        homeDirV = ""
        return "external controller is unreachable: ${addr}"
    }
    return ""
}

@C
public func ClashicLaunch(homeDir: CString, secret: CString): CString {
    return unsafe { ClashicLaunchAtEpoch(homeDir, secret, unsafe { ClashicLifecycleEpoch() }) }
}

@C
public func ClashicLifecycleEpoch(): UInt64 {
    st.lock()
    let e = epochV
    st.unlock()
    return e
}

@C
public func ClashicCancelLifecycle(): UInt64 {
    st.lock()
    epochV += 1
    let e = epochV
    st.unlock()
    return e
}

@C
public func ClashicLaunchAtEpoch(homeDir: CString, secret: CString, epoch: UInt64): CString {
    st.lock()
    let expect = epochV
    if (launched) {
        st.unlock()
        return errCString("native core is already initialized")
    }
    if (epoch != expect) {
        st.unlock()
        return errCString("lifecycle epoch mismatch")
    }
    st.unlock()
    let err = launchCore(homeDir.toString(), secret.toString())
    if (err != "") {
        return errCString(err)
    }
    st.lock()
    launched = true
    tunErrorV = ""
    st.unlock()
    return okCString()
}

@C
public func ClashicStartTun(fd: Int32): Int32 {
    return unsafe { ClashicStartTunAtEpoch(fd, unsafe { ClashicLifecycleEpoch() }) }
}

@C
public func ClashicStartTunAtEpoch(fd: Int32, epoch: UInt64): Int32 {
    st.lock()
    let ok = launched && epoch == epochV
    st.unlock()
    if (!ok) {
        let _ = unsafe { close(fd) }
        st.lock()
        tunErrorV = "native core is not initialized or epoch mismatch"
        st.unlock()
        return 0
    }
    var kOpt: Option<KernelInstance> = None
    if (let Some(x) <- kernel) {
        kOpt = Some(x)
    }
    if (kOpt.isNone()) {
        let _ = unsafe { close(fd) }
        st.lock()
        tunErrorV = "native core is not initialized"
        st.unlock()
        return 0
    }
    let k = kOpt.getOrThrow()
    let err = k.attachTun(fd)
    if (let Some(e) <- err) {
        // 旧 TUN 若已被适配层停掉（attachedFd 不再等于旧记账），旧 fd 也可安全关闭。
        let cur = k.attachedFd()
        var oldToClose: Int32 = -1
        st.lock()
        if (tunFdV >= 0 && tunFdV != cur) {
            oldToClose = tunFdV
            tunFdV = -1
        }
        st.unlock()
        if (oldToClose >= 0) {
            let _ = unsafe { close(oldToClose) }
        }
        let _ = unsafe { close(fd) }
        st.lock()
        tunErrorV = e.message
        st.unlock()
        return 0
    }
    // attachTun 成功：旧引擎已 StopTunAndWait 证毕，旧副本 fd 现在可以安全关闭。
    var oldToClose: Int32 = -1
    st.lock()
    let old = tunFdV
    if (old >= 0 && old != fd) {
        oldToClose = old
    }
    tunFdV = fd
    tunErrorV = ""
    st.unlock()
    if (oldToClose >= 0) {
        let _ = unsafe { close(oldToClose) }
    }
    return 1
}

@C
public func ClashicGetTunError(): CString {
    st.lock()
    let msg = tunErrorV
    st.unlock()
    return errCString(msg)
}

@C
public func ClashicStop(): Unit {
    unsafe { ClashicStopAtEpoch(unsafe { ClashicCancelLifecycle() }) }
}

@C
public func ClashicStopAtEpoch(epoch: UInt64): Unit {
    let _ = unsafe { ClashicStopChecked(epoch, UInt32(5000)) }
}

@C
public func ClashicStopChecked(epoch: UInt64, timeoutMs: UInt32): Int32 {
    if (timeoutMs == 0 || timeoutMs > 60000) {
        return 2
    }
    st.lock()
    let ok = launched && epoch == epochV
    st.unlock()
    if (!ok) {
        return 2
    }
    var kOpt: Option<KernelInstance> = None
    if (let Some(x) <- kernel) {
        kOpt = Some(x)
    }
    if (kOpt.isNone()) {
        return 2
    }
    let receipt = kOpt.getOrThrow().stop(timeoutMs: Int64(timeoutMs))
    if (!receipt.Ok) {
        st.lock()
        tunErrorV = receipt.Error
        st.unlock()
        return 1
    }
    var oldFd: Int32 = -1
    st.lock()
    oldFd = tunFdV
    tunFdV = -1
    launched = false
    tunErrorV = ""
    homeDirV = ""
    st.unlock()
    // TUN 读纤程已被 StopTunAndWait 证明退出 => 关闭本次会话消费的副本 fd。
    if (oldFd >= 0) {
        let _ = unsafe { close(oldFd) }
    }
    return 0
}

@C
public func ClashicCheckHealthAtEpoch(epoch: UInt64, groupIndex: UInt32, timeoutMs: UInt32): Int32 {
    let _ = groupIndex
    let _ = timeoutMs
    st.lock()
    let ok = launched && epoch == epochV
    st.unlock()
    if (!ok) { return 0 }
    let target = finalMatchTarget()
    let eff = effectiveName(target)
    if (eff == "") { return 0 }
    nodeStateMutex.lock()
    let dis = disabledNames.contains(eff)
    nodeStateMutex.unlock()
    if (dis) { return 0 }
    // 结构就绪：有效节点存在且未被禁用。实际连通性由内核组健康检查与用户流量验证。
    return 1
}

@C
public func ClashicCancelHealthAtEpoch(epoch: UInt64): Int32 {
    let _ = epoch
    return 1
}

@C
public func ClashicCoreRuntimeVersion(): CString {
    return errCString("cangjie 1.0.6 / mutsumi ${constant.Version}")
}

@C
public func ClashicFree(value: CString): Unit {
    unsafe { free(value) }
}

// Invoke：OHOS 首版未接通用 JSON-RPC，返回明确错误。
@C
public func ClashicInvoke(input: CString): CString {
    let _ = input
    return errCString("{\"error\":{\"code\":\"not_implemented\",\"message\":\"invoke not implemented\"}}")
}

// NodeRuntime：首版不支持（返回 0，written=0）。
@C
public func ClashicNodeRuntimeAtEpoch(operation: UInt32, node: CPointer<UInt8>, nodeLen: UIntNative,
    timeoutMs: UInt32, epoch: UInt64, output: CPointer<UInt8>, capacity: UIntNative,
    written: CPointer<UIntNative>): Int32 {
    if (written.isNull()) { return 0 }
    unsafe { written.write(UIntNative(0)) }
    st.lock()
    let ok = launched && epoch == epochV
    st.unlock()
    if (!ok || output.isNull() || capacity == 0) {
        return 0
    }
    let op = Int64(operation)
    // 仅 select(3)/probe(2) 携带节点名；其余必须为空。
    var name = ""
    if (op == 2 || op == 3) {
        let n = Int64(nodeLen)
        if (node.isNull() || n <= 0 || n > 512) { return 0 }
        let b = Array<Byte>(n, repeat: 0)
        for (i in 0..n) { b[i] = unsafe { node.read(i) } }
        name = try { String.fromUtf8(b) } catch (_: Exception) { return 0 }
    } else if (nodeLen != 0) {
        return 0
    }
    let tmo = Int64(timeoutMs)
    if (op == 2) {
        if (tmo <= 0 || tmo > 30000) { return 0 }
        nodeStateMutex.lock()
        let dis = disabledNames.contains(name)
        nodeStateMutex.unlock()
        if (dis) { return 0 }
        let _ = probeBounded(name, tmo, probeUrlFor(finalMatchTarget()))
    } else if (op == 5) {
        if (tmo <= 0 || tmo > 30000) { return 0 }
        let leaves = leafProxies()
        let remaining = AtomicInt64(Int64(leaves.size))
        for (p in leaves) {
            let nm = p.Name()
            nodeStateMutex.lock()
            let dis = disabledNames.contains(nm)
            nodeStateMutex.unlock()
            if (dis) {
                let _ = remaining.fetchSub(1)
                continue
            }
            spawn {
                let _ = probeBounded(nm, tmo, probeUrlFor(finalMatchTarget()))
                let _ = remaining.fetchSub(1)
            }
        }
        let deadline = nowMsO() + 30000
        while (remaining.load() > 0 && nowMsO() < deadline) {
            sleep(Duration.millisecond * 20)
        }
    } else if (op == 3) {
        if (tmo != 0) { return 0 }
        nodeStateMutex.lock()
        let dis = disabledNames.contains(name)
        nodeStateMutex.unlock()
        if (dis) { return 0 }
        match (finalMatchTarget()) {
            case Some(target) =>
                let targetAdapter = target.Adapter()
                if (targetAdapter is outboundgroup.SelectAble) {
                    let g = (targetAdapter as outboundgroup.SelectAble).getOrThrow()
                    if (nodeManual == "" && targetAdapter is outboundgroup.ProxyGroup) {
                        nodeRestore = (targetAdapter as outboundgroup.ProxyGroup).getOrThrow().Now()
                    }
                    if (g.Set(name).isSome()) { return 0 }
                    nodeStateMutex.lock()
                    nodeManual = name
                    nodeStateMutex.unlock()
                } else {
                    return 0
                }
            case None => return 0
        }
    } else if (op == 4) {
        if (tmo != 0) { return 0 }
        match (finalMatchTarget()) {
            case Some(target) =>
                let targetAdapter = target.Adapter()
                if (targetAdapter is outboundgroup.SelectAble) {
                    let g = (targetAdapter as outboundgroup.SelectAble).getOrThrow()
                    nodeStateMutex.lock()
                    let restore = nodeRestore
                    nodeManual = ""
                    nodeRestore = ""
                    nodeStateMutex.unlock()
                    if (restore != "") { g.ForceSet(restore) }
                }
            case None => ()
        }
    } else if (op != 1) {
        return 0
    }
    let body = snapshotJSON().toArray()
    if (Int64(body.size) > Int64(capacity)) { return 0 }
    for (i in 0..body.size) {
        unsafe { output.write(Int64(i), body[i]) }
    }
    unsafe { written.write(UIntNative(body.size)) }
    return 1
}

@C
public func ClashicNodeNames(p: CPointer<UInt8>, n: Int32, output: CPointer<CPointer<UInt8>>,
    size: CPointer<UIntNative>): Int32 {
    if (p.isNull() || output.isNull() || size.isNull() || n <= 0 || n > 262144) {
        return 0
    }
    let len = Int64(n)
    let bytes = Array<Byte>(len, repeat: 0)
    for (i in 0..len) {
        bytes[i] = unsafe { p.read(i) }
    }
    let text = try {
        String.fromUtf8(bytes)
    } catch (_: Exception) {
        return 0
    }
    try {
        let root: Any = yaml.UnmarshalMap(text)
        let names = ArrayList<String>()
        if (let Some(pv) <- AnyMapGet(root, "proxies")) {
            if (!(pv is ArrayList<Any>)) {
                return 0
            }
            let list = (pv as ArrayList<Any>).getOrThrow()
            if (list.size == 0 || list.size > 1000) {
                return 0
            }
            for (item in list) {
                if (!IsAnyMap(item)) {
                    return 0
                }
                let nameOpt = yamlStringField(item, "name")
                if (nameOpt.isNone()) {
                    return 0
                }
                let name = nameOpt.getOrThrow()
                let nb = name.toArray()
                if (nb.size == 0 || nb.size > 512) {
                    return 0
                }
                names.add(name)
            }
        }
        if (names.size == 0) {
            return 0
        }
        var total: Int64 = 2
        for (name in names) {
            total += 2 + name.toArray().size
        }
        if (total > 132098) {
            return 0
        }
        let buf = Array<Byte>(total, repeat: 0)
        buf[0] = UInt8(names.size & 0xff)
        buf[1] = UInt8((names.size >> 8) & 0xff)
        var at: Int64 = 2
        for (name in names) {
            let nb = name.toArray()
            buf[at] = UInt8(nb.size & 0xff)
            buf[at + 1] = UInt8((nb.size >> 8) & 0xff)
            at += 2
            for (b in nb) {
                buf[at] = b
                at += 1
            }
        }
        let mem = unsafe { LibC.malloc<UInt8>(count: total) }
        if (mem.isNull()) {
            return 0
        }
        for (i in 0..total) {
            unsafe { mem.write(i, buf[i]) }
        }
        unsafe {
            output.write(mem)
            size.write(UIntNative(total))
        }
        return 1
    } catch (_: Exception) {
        return 0
    }
}

@C
public func ClashicFreeNodeNames(p: CPointer<UInt8>, size: UIntNative): Unit {
    let _ = size
    if (!p.isNull()) {
        unsafe { LibC.free<UInt8>(p) }
    }
}

func yamlStringField(m: Any, key: String): Option<String> {
    if (let Some(v) <- AnyMapGet(m, key)) {
        if (v is String) {
            return Some((v as String).getOrThrow())
        }
    }
    return None
}

func setInspectCount(counts: CPointer<Int32>, idx: Int64, v: Int64): Unit {
    unsafe { counts.write(idx, Int32(v)) }
}

// ClashicConfigInspect：与 Go 版 71 槽位 ABI 对齐的有限结构检查。
// 只做 YAML 结构计数与受限类型判定，不构造代理/策略组/规则对象。
func inspectYamlStructure(text: String, counts: CPointer<Int32>): Int32 {
    try {
        let root: Any = yaml.UnmarshalMap(text)
        var proxies: Int64 = 0
        if (let Some(pv) <- AnyMapGet(root, "proxies")) {
            if (!(pv is ArrayList<Any>)) {
                return 0
            }
            let list = (pv as ArrayList<Any>).getOrThrow()
            for (item in list) {
                if (!IsAnyMap(item)) {
                    return 2
                }
                if (yamlStringField(item, "name").isNone() || yamlStringField(item, "type").isNone()) {
                    return 2
                }
                proxies += 1
            }
        }
        var groups: Int64 = 0
        var selectGroups: Int64 = 0
        var urlTestGroups: Int64 = 0
        var fallbackGroups: Int64 = 0
        if (let Some(gv) <- AnyMapGet(root, "proxy-groups")) {
            if (!(gv is ArrayList<Any>)) {
                return 0
            }
            let list = (gv as ArrayList<Any>).getOrThrow()
            for (item in list) {
                if (!IsAnyMap(item)) {
                    return 3
                }
                let kindOpt = yamlStringField(item, "type")
                if (kindOpt.isNone()) {
                    return 3
                }
                let kind = kindOpt.getOrThrow()
                if (kind == "select") {
                    selectGroups += 1
                } else if (kind == "url-test") {
                    urlTestGroups += 1
                } else if (kind == "fallback") {
                    fallbackGroups += 1
                } else {
                    return 3
                }
                groups += 1
            }
        }
        var proxyProviders: Int64 = 0
        if (let Some(v) <- AnyMapGet(root, "proxy-providers")) {
            if (!IsAnyMap(v)) {
                return 0
            }
            proxyProviders = AnyMapLen(v)
        }
        var ruleProviders: Int64 = 0
        if (let Some(v) <- AnyMapGet(root, "rule-providers")) {
            if (!IsAnyMap(v)) {
                return 0
            }
            ruleProviders = AnyMapLen(v)
        }
        var subRules: Int64 = 0
        if (let Some(v) <- AnyMapGet(root, "sub-rules")) {
            if (!IsAnyMap(v)) {
                return 0
            }
            subRules = AnyMapLen(v)
        }
        if (proxyProviders != 0 || subRules != 0 || ruleProviders > 32) {
            return 5
        }
        var rules: Int64 = 0
        var rDomain: Int64 = 0
        var rDomainSuffix: Int64 = 0
        var rDomainKeyword: Int64 = 0
        var rIpCidr: Int64 = 0
        var rIpCidr6: Int64 = 0
        var rGeoip: Int64 = 0
        var rRuleSet: Int64 = 0
        var rMatch: Int64 = 0
        if (let Some(rv) <- AnyMapGet(root, "rules")) {
            if (!(rv is ArrayList<Any>)) {
                return 0
            }
            let list = (rv as ArrayList<Any>).getOrThrow()
            for (item in list) {
                if (!(item is String)) {
                    return 4
                }
                let line = TrimSpace((item as String).getOrThrow())
                let parts = line.split(",")
                if (parts.size < 2) {
                    return 4
                }
                let tp = TrimSpace(parts[0]).toAsciiUpper()
                if (tp == "DOMAIN") {
                    rDomain += 1
                } else if (tp == "DOMAIN-SUFFIX") {
                    rDomainSuffix += 1
                } else if (tp == "DOMAIN-KEYWORD") {
                    rDomainKeyword += 1
                } else if (tp == "IP-CIDR") {
                    rIpCidr += 1
                } else if (tp == "IP-CIDR6") {
                    rIpCidr6 += 1
                } else if (tp == "GEOIP") {
                    rGeoip += 1
                } else if (tp == "RULE-SET") {
                    rRuleSet += 1
                } else if (tp == "MATCH") {
                    rMatch += 1
                } else {
                    return 4
                }
                rules += 1
            }
        }
        for (i in 0..71) {
            setInspectCount(counts, i, 0)
        }
        setInspectCount(counts, 0, proxies)
        setInspectCount(counts, 1, groups)
        setInspectCount(counts, 2, rules)
        setInspectCount(counts, 5, ruleProviders)
        setInspectCount(counts, 27, selectGroups)
        setInspectCount(counts, 28, urlTestGroups)
        setInspectCount(counts, 29, fallbackGroups)
        setInspectCount(counts, 32, rDomain)
        setInspectCount(counts, 33, rDomainSuffix)
        setInspectCount(counts, 34, rDomainKeyword)
        setInspectCount(counts, 35, rIpCidr)
        setInspectCount(counts, 36, rIpCidr6)
        setInspectCount(counts, 37, rGeoip)
        setInspectCount(counts, 39, rRuleSet)
        setInspectCount(counts, 40, rMatch)
        if (urlTestGroups + fallbackGroups > 0) {
            setInspectCount(counts, 70, 0)
        } else {
            setInspectCount(counts, 70, -1)
        }
        log.Infoln("HCI OK proxies=${proxies} groups=${groups} rules=${rules} ruleProviders=${ruleProviders}")
        return 7
    } catch (e: Exception) {
        log.Infoln("HCI parse error: ${e.message}")
        return 0
    }
}

@C
public func ClashicConfigInspect(p: CPointer<UInt8>, n: Int32, counts: CPointer<Int32>): Int32 {
    log.Infoln("HCI enter n=${n}")
    if (p.isNull() || counts.isNull() || n <= 0 || n > 262144) {
        return 0
    }
    let len = Int64(n)
    let bytes = Array<Byte>(len, repeat: 0)
    for (i in 0..len) {
        bytes[i] = unsafe { p.read(i) }
    }
    let text = try {
        String.fromUtf8(bytes)
    } catch (_: Exception) {
        return 0
    }
    return inspectYamlStructure(text, counts)
}

@C
public func ClashicInspectProfile(content: CString): CString {
    let _ = content
    return errCString("{\"groups\":[],\"entries\":[],\"providers\":false,\"error\":\"not implemented\"}")
}

@C
public func ClashicTestProfileDelay(content: CString, name: CString): CString {
    let _ = content
    let _ = name
    return errCString("{\"delay\":0,\"error\":\"not implemented\"}")
}

@C
public func ClashicBeginDelayJob(content: CString, names: CString): CString {
    let _ = content
    let _ = names
    return errCString("")
}

@C
public func ClashicPollDelayJob(id: CString): CString {
    let _ = id
    return errCString("{}")
}

@C
public func ClashicCancelDelayJob(id: CString): Unit {
    let _ = id
}

func switchAwayFromDisabled(): Unit {
    match (finalMatchTarget()) {
        case Some(target) =>
            let adapterV = target.Adapter()
            if (adapterV is outboundgroup.ProxyGroup && adapterV is outboundgroup.SelectAble) {
                let g = (adapterV as outboundgroup.ProxyGroup).getOrThrow()
                let sel = (adapterV as outboundgroup.SelectAble).getOrThrow()
                let now = g.Now()
                nodeStateMutex.lock()
                let nowDisabled = disabledNames.contains(now)
                nodeStateMutex.unlock()
                if (nowDisabled || now == "") {
                    for (m in g.Proxies()) {
                        if (isGroupType(m.Type())) { continue }
                        nodeStateMutex.lock()
                        let d = disabledNames.contains(m.Name())
                        nodeStateMutex.unlock()
                        if (!d) {
                            sel.ForceSet(m.Name())
                            nodeStateMutex.lock()
                            nodeManual = m.Name()
                            nodeStateMutex.unlock()
                            return
                        }
                    }
                    // 全部禁用：清除手动选择，交由健康检查失败阻断。
                    nodeStateMutex.lock()
                    nodeManual = ""
                    nodeStateMutex.unlock()
                }
            }
        case None => ()
    }
}

@C
public struct DisabledNodeSpan {
    var name: CPointer<UInt8>
    var nameLen: UIntNative

    init() {
        name = CPointer<UInt8>()
        nameLen = 0
    }
}

@C
public func ClashicSetDisabledNodesAtEpoch(items: CPointer<DisabledNodeSpan>, count: UIntNative,
    epoch: UInt64): Int32 {
    st.lock()
    let ok = launched && epoch == epochV
    st.unlock()
    if (!ok || Int64(count) > 1000 || (count > 0 && items.isNull())) { return 0 }
    let next = HashSet<String>()
    var i: Int64 = 0
    while (i < Int64(count)) {
        let span = unsafe { items.read(i) }
        let n = Int64(span.nameLen)
        if (span.name.isNull() || n <= 0 || n > 512) { return 0 }
        let b = Array<Byte>(n, repeat: 0)
        for (j in 0..n) { b[j] = unsafe { span.name.read(j) } }
        let nm = try { String.fromUtf8(b) } catch (_: Exception) { return 0 }
        next.add(nm)
        i += 1
    }
    nodeStateMutex.lock()
    try {
        disabledNames.clear()
        for (nm in next) { disabledNames.add(nm) }
    } finally {
        nodeStateMutex.unlock()
    }
    switchAwayFromDisabled()
    return 1
}

@C
public func ClashicStartRestrictedTunAtEpoch(fd: Int32, epoch: UInt64): Int32 {
    return unsafe { ClashicStartTunAtEpoch(fd, epoch) }
}
// ===== 兼容导出（首版桩，返回失败/空；保证 NAPI 链接与安装可运行）=====

@C
public func ClashicLaunchMemoryAtEpoch(data: CPointer<UInt8>, size: UIntNative, epoch: UInt64): CString {
    let _ = data
    let _ = size
    let _ = epoch
    return errCString("launch memory bundle not supported")
}

@C
public func ClashicLaunchBundleAtEpoch(doc: CPointer<UInt8>, docLen: UIntNative,
    entries: CPointer<Unit>, count: UIntNative, geo: CPointer<UInt8>, geoLen: UIntNative,
    digest: CPointer<UInt8>, digestLen: UIntNative, epoch: UInt64): Int32 {
    let _ = doc
    let _ = docLen
    let _ = entries
    let _ = count
    let _ = geo
    let _ = geoLen
    let _ = digest
    let _ = digestLen
    let _ = epoch
    return 0
}

@C
public func ClashicLaunchBundleWithChoiceAtEpoch(doc: CPointer<UInt8>, docLen: UIntNative,
    entries: CPointer<Unit>, count: UIntNative, geo: CPointer<UInt8>, geoLen: UIntNative,
    digest: CPointer<UInt8>, digestLen: UIntNative, epoch: UInt64, approved: Int32): Int32 {
    let _ = entries
    let _ = count
    let _ = geo
    let _ = geoLen
    let _ = digest
    let _ = digestLen
    let len = Int64(docLen)
    if (doc.isNull() || len <= 0 || len > 262144 || (approved != 0 && approved != 1)) {
        return 11
    }
    st.lock()
    let expected = epochV
    let already = launched
    st.unlock()
    if (already || epoch != expected) {
        return 13
    }
    let bytes = Array<Byte>(len, repeat: 0)
    for (i in 0..len) {
        bytes[i] = unsafe { doc.read(i) }
    }
    let home = "/data/storage/el2/base/haps/entry/files/clashic-core"
    try {
        fs.Directory.create(home, recursive: true)
    } catch (_: Exception) {
    }
    try {
        fs.File.writeTo("${home}/config.yaml", bytes)
    } catch (_: Exception) {
        return 12
    }
    let err = launchCore(home, "")
    if (err != "") {
        if (err.startsWith("config directory")) {
            return 20
        }
        if (err.startsWith("parse config")) {
            return 21
        }
        if (err.startsWith("config not found")) {
            return 22
        }
        if (err.startsWith("external controller")) {
            return 23
        }
        return 24
    }
    st.lock()
    launched = true
    tunErrorV = ""
    st.unlock()
    return 1
}

@C
public func ClashicPlanRuleResources(data: CPointer<UInt8>, size: UIntNative,
    output: CPointer<CPointer<UInt8>>, outputLen: CPointer<UIntNative>): Int32 {
    let _ = data
    let _ = size
    let _ = output
    let _ = outputLen
    return 0
}

@C
public func ClashicPlanRuleResourcesWithChoiceAtEpoch(data: CPointer<UInt8>, size: UIntNative,
    output: CPointer<CPointer<UInt8>>, outputLen: CPointer<UIntNative>, epoch: UInt64,
    approved: Int32): Int32 {
    let _ = data
    let _ = size
    let _ = epoch
    let _ = approved
    if (output.isNull() || outputLen.isNull()) {
        return 0
    }
    let mem = unsafe { LibC.malloc<UInt8>(count: 6) }
    if (mem.isNull()) {
        return 0
    }
    let plan = [UInt8(72), UInt8(82), UInt8(80), UInt8(1), UInt8(0), UInt8(0)]
    for (i in 0..6) {
        unsafe { mem.write(Int64(i), plan[i]) }
    }
    unsafe {
        output.write(mem)
        outputLen.write(UIntNative(6))
    }
    return 1
}

@C
public func ClashicFreeRuleResourcePlan(data: CPointer<UInt8>, size: UIntNative): Unit {
    let _ = size
    if (!data.isNull()) {
        unsafe { LibC.free<UInt8>(data) }
    }
}

@C
public func ClashicFetchRuleAtEpoch(url: CPointer<UInt8>, urlLen: UIntNative, behavior: UInt32,
    epoch: UInt64, outBody: CPointer<CPointer<UInt8>>, outLen: CPointer<UIntNative>): Int32 {
    let _ = url
    let _ = urlLen
    let _ = behavior
    let _ = epoch
    let _ = outBody
    let _ = outLen
    return 0
}

@C
public func ClashicCancelRuleFetchAtEpoch(epoch: UInt64): Int32 {
    let _ = epoch
    return 0
}

@C
public func ClashicFreeRuleBody(body: CPointer<UInt8>, bodyLen: UIntNative): Unit {
    let _ = body
    let _ = bodyLen
}

@C
public func ClashicConfigFeatureInventory(data: CPointer<Unit>, size: Int32, counts: CPointer<Int32>): Int32 {
    let _ = data
    let _ = size
    if (!counts.isNull()) {
        unsafe { counts.write(0) }
    }
    return 0
}

@C
public func ClashicSocketProbe(addr: CString, port: Int32, timeoutMs: Int32): Int32 {
    let _ = addr
    let _ = port
    let _ = timeoutMs
    return 3
}

@C
public func ClashicStartPreflight(doc: CPointer<UInt8>, n: UIntNative, approved: Int32,
    stage: CPointer<Int32>, forms: CPointer<UInt32>, filterCause: CPointer<UInt32>,
    policyCause: CPointer<UInt32>, topCause: CPointer<UInt32>): Int32 {
    if (stage.isNull() || forms.isNull() || filterCause.isNull() || policyCause.isNull() ||
        topCause.isNull()) {
        return 0
    }
    unsafe {
        stage.write(Int32(1))
        forms.write(UInt32(0))
        filterCause.write(UInt32(0))
        policyCause.write(UInt32(0))
        topCause.write(UInt32(0))
    }
    let len = Int64(n)
    if (doc.isNull() || len <= 0 || len > 262144 || (approved != 0 && approved != 1)) {
        return 0
    }
    let bytes = Array<Byte>(len, repeat: 0)
    for (i in 0..len) {
        bytes[i] = unsafe { doc.read(i) }
    }
    let parsed = try {
        let text = String.fromUtf8(bytes)
        let root: Any = yaml.UnmarshalMap(text)
        var ok = AnyMapGet(root, "proxies").isSome() && AnyMapGet(root, "rules").isSome()
        if (let Some(pv) <- AnyMapGet(root, "proxies")) {
            if (!(pv is ArrayList<Any>) || (pv as ArrayList<Any>).getOrThrow().size == 0) {
                ok = false
            }
        }
        if (let Some(rv) <- AnyMapGet(root, "rules")) {
            if (!(rv is ArrayList<Any>) || (rv as ArrayList<Any>).getOrThrow().size == 0) {
                ok = false
            }
        }
        ok
    } catch (_: Exception) {
        false
    }
    unsafe {
        stage.write(if (parsed) { Int32(0) } else { Int32(5) })
    }
    return 1
}
