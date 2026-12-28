package raana_pal

import std.collection.ArrayList
import std.sync.{AtomicUInt64, Mutex}

// ---------------------------------------------------------------------------
// 宿主 protect_fd 钩子（VPN / VpnService / OHOS protect_fd_cb 通用入口）
// ---------------------------------------------------------------------------

private let protectMu: Mutex = Mutex()
private var protectHook: Option<(Int32) -> Bool> = None

public func setProtectFdHook(hook: (Int32) -> Bool): Unit {
    protectMu.lock()
    protectHook = Some(hook)
    protectMu.unlock()
}

public func clearProtectFdHook(): Unit {
    protectMu.lock()
    protectHook = None
    protectMu.unlock()
}

public func protectFd(fd: Int32): Bool {
    protectMu.lock()
    let h = protectHook
    protectMu.unlock()
    match (h) {
        case Some(fn) => return fn(fd)
        case None => return true
    }
}

// ---------------------------------------------------------------------------
// 网络变更与 Epoch 栅栏
// ---------------------------------------------------------------------------

private let epochCounter: AtomicUInt64 = AtomicUInt64(0)
private let netListenerMu: Mutex = Mutex()
private var netListeners: ArrayList<(UInt64) -> Unit> = ArrayList<(UInt64) -> Unit>()

public func currentEpoch(): UInt64 {
    return epochCounter.load()
}

public func advanceEpoch(): UInt64 {
    return epochCounter.fetchAdd(1) + 1
}

public func registerNetworkChangeListener(listener: (UInt64) -> Unit): Unit {
    netListenerMu.lock()
    netListeners.add(listener)
    netListenerMu.unlock()
}

public func clearNetworkChangeListeners(): Unit {
    netListenerMu.lock()
    netListeners = ArrayList<(UInt64) -> Unit>()
    netListenerMu.unlock()
}

public func notifyNetworkChanged(): UInt64 {
    let ep = advanceEpoch()
    netListenerMu.lock()
    let snapshot = netListeners.toArray()
    netListenerMu.unlock()
    for (fn in snapshot) {
        fn(ep)
    }
    return ep
}

// ---------------------------------------------------------------------------
// 宿主日志桥接
// ---------------------------------------------------------------------------

private let logMu: Mutex = Mutex()
private var logHook: Option<(Int32, String) -> Unit> = None

public func setLogHook(hook: (Int32, String) -> Unit): Unit {
    logMu.lock()
    logHook = Some(hook)
    logMu.unlock()
}

public func clearLogHook(): Unit {
    logMu.lock()
    logHook = None
    logMu.unlock()
}

public func emitLog(level: Int32, msg: String): Unit {
    logMu.lock()
    let h = logHook
    logMu.unlock()
    match (h) {
        case Some(fn) => fn(level, msg)
        case None => ()
    }
}

// ---------------------------------------------------------------------------
// 宿主系统 DNS 注入（Android ConnectivityManager / LinkProperties 专用入口）
// ---------------------------------------------------------------------------

private let dnsMu: Mutex = Mutex()
private var hostDnsServers: Array<String> = Array<String>()

public func setSystemDnsServers(servers: Array<String>): Unit {
    let cleaned = ArrayList<String>()
    for (s in servers) {
        let t = s.trimAscii()
        if (t.size > 0) {
            cleaned.add(t)
        }
    }
    dnsMu.lock()
    hostDnsServers = cleaned.toArray()
    dnsMu.unlock()
}

public func clearSystemDnsServers(): Unit {
    dnsMu.lock()
    hostDnsServers = Array<String>()
    dnsMu.unlock()
}

public func getSystemDnsServers(): Array<String> {
    dnsMu.lock()
    let snapshot = hostDnsServers.clone()
    dnsMu.unlock()
    return snapshot
}

// ---------------------------------------------------------------------------
// 原生阶段追踪钩子（供底层 socket/bind/listen/epoll 输出 fsync 检查点）
// ---------------------------------------------------------------------------

private let stageMu: Mutex = Mutex()
private var stageHook: Option<(String) -> Unit> = None

public func setStageTraceHook(hook: (String) -> Unit): Unit {
    stageMu.lock()
    stageHook = Some(hook)
    stageMu.unlock()
}

public func clearStageTraceHook(): Unit {
    stageMu.lock()
    stageHook = None
    stageMu.unlock()
}

public func traceStage(stage: String): Unit {
    stageMu.lock()
    let h = stageHook
    stageMu.unlock()
    match (h) {
        case Some(fn) => fn(stage)
        case None => ()
    }
}
