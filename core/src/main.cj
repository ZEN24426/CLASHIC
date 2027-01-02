package clashiccore

// CLASHIC Linux 内核替身（mutsumi 内核）：Unix socket JSON 帧 IPC。
// 宿主（clashic-host.py / clashic CLI）监听 socket，本进程反向连接；
// 帧 = 4 字节小端长度 + JSON，方法/响应/事件语义见
// CLASHIC/docs/nova/socket-doc.md 与 app/research/ohclash/native/core/method.go。

import std.collection.{ArrayList, HashMap}
import std.env
import std.fs
import std.sync.{AtomicBool, Mutex}

import mutsumi_base.common.context
import mutsumi_base.common.io
import mutsumi_schema.common.json
import mutsumi_base.common.net as mnet
import mutsumi_base.common.observable
import mutsumi_base.common.utils
import mutsumi_base.common.signal
import mortis_ctl.config
import mutsumi_contract.constant
import mortis_ctl.hub.route
import mutsumi_log.log
import mutsumi_core.tunnel
import mutsumi_core.tunnel.statistic
import mutsumi_outbound.adapter.outboundgroup
import clashic_adapter.kernel.{GatePolicy, KernelInstance, StartOptions}

let maxFrame: Int64 = 64 * 1024 * 1024
// CLASHIC_CORE_VERSION：宿主内核版本单一真源，须与 core/cjpm.toml、adapter/cjpm.toml 的 [package] version 对齐。
let CLASHIC_CORE_VERSION: String = "2.2.0"
let hostPolicy = GatePolicy(onDevice: false)
var homeDir = ""
var cfgOpt: Option<config.Config> = None
var cfgText: String = ""
var kernel: Option<KernelInstance> = None
var initialized = false
var running = false
var testURL = "https://www.gstatic.com/generate_204"
let writeMux = Mutex()
var logSub: Option<observable.Subscription<log.Event>> = None

// KernelBox lets the standalone startup task publish its KernelInstance to the
// signal-wait task (spawn cannot capture a mutable local var, so it is boxed here).
class KernelBox {
    let mux = Mutex()
    var k: Option<KernelInstance> = None
    var stopRequested: Bool = false
    var startupDone: Bool = false
}

enum CliAction {
    | Help
    | Version
    | Usage
    | RunMcp
    | RunStandalone(String)
    | ConnectIpc(String)
}

let usageLine =
    "usage: clashic-core <unix-socket-path | tcp-port> | --standalone <config.yaml> | mcp [--controller <url>] [--secret <token>] [--allow-reload]"

// classifyCliArgs 是入口形态的唯一真源：纯函数，不读环境变量、不碰 IO，因此可整面单测。
// 未识别的第一个参数一律交给 ConnectIpc，与加旗标之前的行为逐字一致。
func classifyCliArgs(args: Array<String>): CliAction {
    if (args.size < 1) {
        return Usage
    }
    let head = args[0]
    if (head == "--help" || head == "-h") {
        return Help
    }
    if (head == "--version" || head == "-v") {
        return Version
    }
    if (head == "mcp") {
        return RunMcp
    }
    if (head == "--standalone" && args.size >= 2) {
        return RunStandalone(args[1])
    }
    return ConnectIpc(head)
}

func printUsage(): Unit {
    println(usageLine)
}

func printHelp(): Unit {
    println(usageLine)
    println("")
    println("CLASHIC core ${CLASHIC_CORE_VERSION} - mutsumi kernel host process")
    println("")
    println("Modes:")
    println("  <unix-socket-path | tcp-port>")
    println("        Connect back to the host and speak 4-byte-length-prefixed JSON frames")
    println("        over the IPC channel. On Unix the argument is a Unix socket path; on")
    println("        Windows it is a TCP port on 127.0.0.1.")
    println("  --standalone <config.yaml>")
    println("        Run the kernel without a host: load the config and serve the REST")
    println("        control plane described by mixed-port / external-controller. Shuts down")
    println("        gracefully on SIGINT or SIGTERM.")
    println("  mcp [--controller <url>] [--secret <token>] [--allow-reload]")
    println("        Serve the Model Context Protocol over stdin/stdout, proxying a running")
    println("        controller. --controller must be a loopback URL (default")
    println("        http://127.0.0.1:9090); --allow-reload stays off unless requested.")
    println("")
    println("Options:")
    println("  -v, --version   Print 'clashic-core ${CLASHIC_CORE_VERSION}' and exit")
    println("  -h, --help      Print this help and exit")
}

// applyBuildInfoFromEnv 在任何 startup 前把宿主版本与可选构建元数据注入 constant 单一真源，
// 让 REST /version 与后续所有读取点同源。构建元数据可由环境变量覆盖，
// 特性开关仅在显式设为 0/false 时关闭，否则保持默认开启。
func applyBuildInfoFromEnv(): Unit {
    var commit = ""
    var btime = ""
    if (let Some(v) <- env.getVariable("CLASHIC_BUILD_COMMIT")) {
        commit = v
    }
    if (let Some(v) <- env.getVariable("CLASHIC_BUILD_TIME")) {
        btime = v
    }
    constant.SetHostBuildInfo(CLASHIC_CORE_VERSION, buildTime: btime, buildCommit: commit)
    if (let Some(v) <- env.getVariable("CLASHIC_FEATURE_XHTTP")) {
        if (v == "0" || v == "false") {
            constant.SetFeatureXhttp(false)
        }
    }
}

main(args: Array<String>): Unit {
    match (classifyCliArgs(args)) {
        case Help =>
            printHelp()
        case Version =>
            println("clashic-core ${CLASHIC_CORE_VERSION}")
        case Usage =>
            printUsage()
        case RunMcp =>
            applyBuildInfoFromEnv()
            runMcp(args)
        case RunStandalone(configPath) =>
            runStandalone(configPath)
        case ConnectIpc(target) =>
            applyBuildInfoFromEnv()
            if (let Some(conn) <- connectIpc(target)) {
                loop(conn)
                conn.Close()
            }
    }
}

@When[os == "Linux" && arch == "x86_64"]
@C
foreign func mmap(addr: CPointer<UInt8>, len: UIntNative, prot: Int32, flags: Int32, fd: Int32, off: Int64): CPointer<UInt8>

@When[os == "Linux" && arch == "x86_64"]
@C
foreign func munmap(addr: CPointer<UInt8>, len: UIntNative): Int32

@When[os == "Linux" && arch == "x86_64"]
@C
foreign func mprotect(addr: CPointer<UInt8>, len: UIntNative, prot: Int32): Int32

@When[os == "Linux" && arch == "x86_64"]
@C
foreign func malloc(size: UIntNative): CPointer<UInt8>

@When[os == "Linux" && arch == "x86_64"]
@C
foreign func free(p: CPointer<UInt8>): Unit

@When[os == "Linux" && arch == "x86_64"]
@C
foreign func sigaction(sig: Int32, act: CPointer<UInt8>, oldAct: CPointer<UInt8>): Int32

@When[os == "Linux"]
@C
foreign func pipe2(fds: CPointer<Int32>, flags: Int32): Int32

@When[os == "Linux"]
@C
foreign func poll(fds: CPointer<UInt8>, nfds: UIntNative, timeout: Int32): Int32

@When[os == "Linux"]
@C
foreign func read(fd: Int32, buf: CPointer<UInt8>, count: UIntNative): IntNative

@When[os == "Linux"]
@C
foreign func write(fd: Int32, buf: CPointer<UInt8>, count: UIntNative): IntNative

// Linux x86_64 signal handlers are two tiny machine-code stubs (SIGINT at +0, SIGTERM at +64) doing
// "movabs rax, flagAddr; mov [rax], edi; ret". Code lives in an RX-only page (written RW, then
// mprotect PROT_READ|PROT_EXEC); Int32 flags live in a separate RW non-executable mapping (strict W^X).
// The stubs touch no Cangjie frame or runtime lock, so the kernel can invoke them on any thread even
// at 0ms after startup; unlike SignalSet's Ignore()+sigtimedwait, a real handler never drops the signal.
class StopSignalSource {
    var page: CPointer<UInt8> = CPointer<UInt8>()
    var flagPage: CPointer<UInt8> = CPointer<UInt8>()
    var sigSet: Option<signal.SignalSet> = None
    // Linux self-pipe: raw signal stubs write one byte so the main task can block in poll(-1)
    // instead of sleeping 5ms per iteration. -1 means the SignalSet fallback is in use.
    var pipeR: Int32 = -1
    var pipeW: Int32 = -1
}

@When[os == "Linux" && arch == "x86_64"]
func writeRawStopStub(page: CPointer<UInt8>, stubOffset: Int64, flagAddr: UInt64, writeFd: Int32): Bool {
    // movabs rax, flagAddr ; mov [rax], edi ; mov rsi, rax ; mov edi, writeFd
    // mov edx, 1 ; mov eax, 1 ; syscall ; ret  — records the signal and wakes poll via self-pipe.
    unsafe {
        (page + stubOffset).write(UInt8(0x48))
        (page + stubOffset + 1).write(UInt8(0xB8))
        var v = flagAddr
        for (i in 0..8) {
            (page + stubOffset + 2 + i).write(UInt8(v & UInt64(0xff)))
            v = v >> 8
        }
        (page + stubOffset + 10).write(UInt8(0x89))
        (page + stubOffset + 11).write(UInt8(0x38))
        (page + stubOffset + 12).write(UInt8(0x48))
        (page + stubOffset + 13).write(UInt8(0x89))
        (page + stubOffset + 14).write(UInt8(0xC6))
        (page + stubOffset + 15).write(UInt8(0xBF))
        var fdv = UInt32(writeFd)
        for (i in 0..4) {
            (page + stubOffset + 16 + i).write(UInt8(fdv & UInt32(0xff)))
            fdv = fdv >> 8
        }
        (page + stubOffset + 20).write(UInt8(0xBA))
        (page + stubOffset + 21).write(UInt8(1))
        for (i in 22..25) {
            (page + stubOffset + i).write(UInt8(0))
        }
        (page + stubOffset + 25).write(UInt8(0xB8))
        (page + stubOffset + 26).write(UInt8(1))
        for (i in 27..30) {
            (page + stubOffset + i).write(UInt8(0))
        }
        (page + stubOffset + 30).write(UInt8(0x0F))
        (page + stubOffset + 31).write(UInt8(0x05))
        (page + stubOffset + 32).write(UInt8(0xC3))
    }
    true
}

@When[os == "Linux" && arch == "x86_64"]
func registerRawStopHandler(sig: Int32, handlerAddr: UInt64): Bool {
    let words = unsafe { malloc(UIntNative(192)) }
    if (unsafe { words.isNull() }) {
        return false
    }
    unsafe {
        for (i in 0..192) {
            (words + i).write(UInt8(0))
        }
        var v = handlerAddr
        for (i in 0..8) {
            (words + i).write(UInt8(v & UInt64(0xff)))
            v = v >> 8
        }
        // SA_RESTART (0x10000000) little-endian at byte offset 139 of struct sigaction.
        (words + 139).write(UInt8(0x10))
        let r = sigaction(sig, words, CPointer<UInt8>())
        free(words)
        r == 0
    }
}

func armSignalSetStopSource(s: StopSignalSource): StopSignalSource {
    let sigSet = signal.SignalSet([signal.SIGINT, signal.SIGTERM])
    if (sigSet.valid && sigSet.Block()) {
        sigSet.Ignore()
        s.sigSet = Some(sigSet)
    }
    s
}

@When[os == "Linux" && arch == "x86_64"]
func createStopSignalSource(): StopSignalSource {
    let s = StopSignalSource()
    let flagPage = unsafe { mmap(CPointer<UInt8>(), UIntNative(4096), 3, 0x22, -1, 0) }
    if (flagPage.isNull() || flagPage.toUIntNative() == UIntNative.Max) {
        return armSignalSetStopSource(s)
    }
    let codePage = unsafe { mmap(CPointer<UInt8>(), UIntNative(4096), 3, 0x22, -1, 0) }
    if (codePage.isNull() || codePage.toUIntNative() == UIntNative.Max) {
        unsafe { munmap(flagPage, UIntNative(4096)) }
        return armSignalSetStopSource(s)
    }
    let pipeMem = unsafe { malloc(UIntNative(8)) }
    if (unsafe { pipeMem.isNull() }) {
        unsafe {
            munmap(codePage, UIntNative(4096))
            munmap(flagPage, UIntNative(4096))
        }
        return armSignalSetStopSource(s)
    }
    let fds = unsafe { CPointer<Int32>(pipeMem) }
    let pipeOk = unsafe { pipe2(fds, 2048 | 524288) } == 0 // O_NONBLOCK | O_CLOEXEC
    var pipeR: Int32 = -1
    var pipeW: Int32 = -1
    if (pipeOk) {
        pipeR = unsafe { fds.read() }
        pipeW = unsafe { (fds + 1).read() }
    }
    unsafe { free(pipeMem) }
    if (!pipeOk) {
        unsafe {
            munmap(codePage, UIntNative(4096))
            munmap(flagPage, UIntNative(4096))
        }
        return armSignalSetStopSource(s)
    }
    // Dedicated non-zero wake byte for startup-failure notification (flag words stay clean).
    unsafe { (flagPage + 16).write(UInt8(1)) }
    let flagBase = UInt64(flagPage.toUIntNative())
    let base = UInt64(codePage.toUIntNative())
    let written = writeRawStopStub(codePage, 0, flagBase, pipeW) && writeRawStopStub(codePage, 64, flagBase + 4, pipeW)
    let executable = written && unsafe { mprotect(codePage, UIntNative(4096), 5) } == 0
    if (executable && registerRawStopHandler(2, base) && registerRawStopHandler(15, base + 64)) {
        s.page = codePage
        s.flagPage = flagPage
        s.pipeR = pipeR
        s.pipeW = pipeW
        return s
    }
    registerRawStopHandler(2, 0)
    registerRawStopHandler(15, 0)
    unsafe {
        munmap(codePage, UIntNative(4096))
        munmap(flagPage, UIntNative(4096))
    }
    armSignalSetStopSource(s)
}

@When[os != "Linux"]
func createStopSignalSource(): StopSignalSource {
    armSignalSetStopSource(StopSignalSource())
}

@When[os == "Linux" && arch != "x86_64"]
func createStopSignalSource(): StopSignalSource {
    armSignalSetStopSource(StopSignalSource())
}

func pollSignalSetStopSource(s: StopSignalSource): Int64 {
    if (let Some(sigSet) <- s.sigSet) {
        if (let Some(sig) <- sigSet.Wait(timeoutNs: 200000000)) {
            if (sig == signal.SIGINT || sig == signal.SIGTERM) {
                return Int64(sig)
            }
        }
        return 0
    }
    sleep(Duration.millisecond * 50)
    0
}

@When[os == "Linux"]
func wakeStopSignal(s: StopSignalSource): Unit {
    if (s.pipeW >= 0 && !s.flagPage.isNull()) {
        // Non-blocking write; a full pipe already guarantees a pending wakeup.
        let _ = unsafe { write(s.pipeW, s.flagPage + 16, UIntNative(1)) }
    }
}

@When[os != "Linux"]
func wakeStopSignal(s: StopSignalSource): Unit {
    let _ = s
}

@When[os == "Linux"]
func pollStopSignal(s: StopSignalSource): Int64 {
    if (s.pipeR >= 0 && !s.flagPage.isNull()) {
        let pfd = unsafe { malloc(UIntNative(8)) }
        if (!unsafe { pfd.isNull() }) {
            // struct pollfd { int fd; short events; short revents; }
            unsafe {
                CPointer<Int32>(pfd).write(s.pipeR)
                CPointer<Int16>(pfd + 4).write(Int16(1)) // POLLIN
                CPointer<Int16>(pfd + 6).write(Int16(0))
            }
            while (true) {
                let rc = unsafe { poll(pfd, UIntNative(1), -1) }
                if (rc < 0) {
                    continue
                }
                let revents = unsafe { CPointer<Int16>(pfd + 6).read() }
                if ((revents & Int16(1)) != 0) {
                    let drain = unsafe { malloc(UIntNative(16)) }
                    if (!unsafe { drain.isNull() }) {
                        let _ = unsafe { read(s.pipeR, drain, UIntNative(16)) }
                        unsafe { free(drain) }
                    }
                    let flags = CPointer<Int32>(s.flagPage)
                    let sigTermHit = unsafe { (flags + 1).read() } != 0
                    let sigIntHit = unsafe { flags.read() } != 0
                    unsafe { free(pfd) }
                    if (sigTermHit) {
                        return 15
                    }
                    if (sigIntHit) {
                        return 2
                    }
                    // Wake byte without a signal (e.g. startup failure): let caller re-check flags.
                    return 0
                }
            }
        }
    }
    pollSignalSetStopSource(s)
}

@When[os != "Linux"]
func pollStopSignal(s: StopSignalSource): Int64 {
    pollSignalSetStopSource(s)
}

func runStandalone(configPath: String): Unit {
    // Arm signal observation BEFORE spawning startup work. Linux x86_64 uses raw machine-code
    // handler stubs (never drops SIGINT/SIGTERM regardless of which thread or instruction window
    // receives them); other platforms and fallback paths keep SignalSet.
    let stopSrc = createStopSignalSource()
    let stBox = KernelBox()
    let stFailed = AtomicBool(false)
    spawn {
        try {
            applyBuildInfoFromEnv()
            var readOk = false
            var raw = Array<Byte>(0, repeat: 0)
            try {
                raw = fs.File.readFrom(configPath)
                readOk = true
            } catch (e: Exception) {
                println("clashic-core: read config ${configPath} failed: ${e.message}")
            }
            if (readOk) {
                let cleanRaw = if (raw.size >= 3 && raw[0] == 0xEF && raw[1] == 0xBB && raw[2] == 0xBF) {
                    raw[3..raw.size]
                } else {
                    raw
                }
                let text = String.fromUtf8(cleanRaw)
                let dir = fs.Path(configPath).parent.toString()
                let home = if (dir.size > 0) { dir } else { "." }
                let k = KernelInstance(home, hardenSandbox: true)
                let policy = GatePolicy(onDevice: false, forceTunDisable: true)
                let opts = StartOptions(forceTunDisable: true)
                let receipt = k.start(text, policy, options: opts)
                var rcOpt: Option<route.Config> = None
                if (!receipt.Ok) {
                    println("clashic-core: start failed: ${receipt.Error}")
                    stFailed.store(true)
                } else {
                    // Standalone desktop mode uses local external-controller as its control plane.
                    // EmbedController forces route.SetEmbedMode(true) (which returns 405 on
                    // PATCH/PUT /configs), so reopen the controller router with embedMode=false.
                    // rc 的构造与停止门互斥段分离，缩短持锁时间。
                    try {
                        let (parsedCfg, perr) = config.Parse(cleanRaw)
                        if (perr.isNone()) {
                            if (let Some(cfg) <- parsedCfg) {
                                let rc = route.Config()
                                rc.Addr = cfg.Controller.ExternalController
                                rc.TLSAddr = cfg.Controller.ExternalControllerTLS
                                rc.UnixAddr = cfg.Controller.ExternalControllerUnix
                                rc.PipeAddr = cfg.Controller.ExternalControllerPipe
                                rc.RoutingMark = cfg.Controller.ExternalControllerRoutingMark
                                rc.Secret = cfg.Controller.Secret
                                rc.Certificate = cfg.TLS.Certificate
                                rc.PrivateKey = cfg.TLS.PrivateKey
                                rc.ClientAuthType = cfg.TLS.ClientAuthType
                                rc.ClientAuthCert = cfg.TLS.ClientAuthCert
                                rc.EchKey = cfg.TLS.EchKey
                                rc.DohServer = cfg.Controller.ExternalDohServer
                                rc.IsDebug = cfg.General.LogLevel == log.LogLevel.DEBUG
                                rc.Cors.AllowOrigins = cfg.Controller.Cors.AllowOrigins
                                rc.Cors.AllowPrivateNetwork = cfg.Controller.Cors.AllowPrivateNetwork
                                rcOpt = Some(rc)
                            }
                        }
                    } catch (_: Exception) {}
                }
                // 与主信号循环共用同一把锁做停止判定：SIGTERM 一旦先置 stopRequested，
                // 这里绝不再调 ReCreateServer；若本段先拿到锁，ReCreateServer 已入队，
                // 主循环随后的 CloseServers 会递增 serverGen 并关闭监听。
                var launched = false
                stBox.mux.lock()
                stBox.k = Some(k)
                if (!stBox.stopRequested && receipt.Ok) {
                    if (let Some(rc) <- rcOpt) {
                        route.SetEmbedMode(false)
                        route.ReCreateServer(rc)
                        launched = true
                    }
                }
                stBox.mux.unlock()
                if (launched) {
                    println("clashic-core: standalone started config=${configPath}")
                }
            } else {
                stFailed.store(true)
            }
        } catch (e: Exception) {
            println("clashic-core: startup task exception: ${e.message}")
            stFailed.store(true)
        } finally {
            stBox.mux.lock()
            stBox.startupDone = true
            stBox.mux.unlock()
            if (stFailed.load()) {
                wakeStopSignal(stopSrc)
            }
        }
    }
    var shutdown = false
    var gotSig: Int64 = 0
    while (!shutdown) {
        let sig = pollStopSignal(stopSrc)
        if (sig != 0) {
            gotSig = sig
            shutdown = true
        } else if (stFailed.load()) {
            shutdown = true
        }
    }
    if (gotSig != 0) {
        println("clashic-core: signal=${gotSig} received, shutting down...")
    }
    stBox.mux.lock()
    stBox.stopRequested = true
    var startupDone = stBox.startupDone
    stBox.mux.unlock()
    // 等启动任务越过停止门（有界等待，避免异常卡死时进程不退）。
    var waitMs: Int64 = 0
    while (!startupDone && waitMs < 15000) {
        sleep(Duration.millisecond * 5)
        waitMs += 5
        stBox.mux.lock()
        startupDone = stBox.startupDone
        stBox.mux.unlock()
    }
    // executor.Shutdown 不覆盖 route 控制器面，必须显式 CloseServers 清掉外部控制器监听。
    try {
        route.CloseServers()
    } catch (_: Exception) {}
    stBox.mux.lock()
    let kOpt = stBox.k
    stBox.mux.unlock()
    if (let Some(k) <- kOpt) {
        let sr = k.stop(timeoutMs: 5000)
        if (!sr.Ok) {
            println("clashic-core: standalone stop unverified: ${sr.Error}")
        }
    }
    try {
        route.CloseServers()
    } catch (_: Exception) {}
    println("clashic-core: standalone stopped gracefully")
}

func loop(conn: mnet.Conn): Unit {
    while (true) {
        let lenBuf = Array<Byte>(4, repeat: 0)
        let (_, le) = io.ReadFull(conn, lenBuf, 0, 4)
        if (le.isSome()) {
            return
        }
        let n = Int64(UInt32(lenBuf[0])) | (Int64(UInt32(lenBuf[1])) << 8) |
            (Int64(UInt32(lenBuf[2])) << 16) | (Int64(UInt32(lenBuf[3])) << 24)
        if (n <= 0 || n > maxFrame) {
            return
        }
        let body = Array<Byte>(n, repeat: 0)
        let (_, be) = io.ReadFull(conn, body, 0, n)
        if (be.isSome()) {
            return
        }
        handleFrame(conn, String.fromUtf8(body))
    }
}

func sendFrame(conn: mnet.Conn, text: String): Unit {
    let data = text.toArray()
    writeMux.lock()
    try {
    let hdr = Array<Byte>(4, repeat: 0)
    let n = UInt32(data.size)
    hdr[0] = UInt8(n & 0xff)
    hdr[1] = UInt8((n >> 8) & 0xff)
    hdr[2] = UInt8((n >> 16) & 0xff)
    hdr[3] = UInt8((n >> 24) & 0xff)
        let _ = conn.Write(hdr, 0, 4)
        let _ = conn.Write(data, 0, data.size)
    } finally {
        writeMux.unlock()
    }
}

func sendLogEvent(conn: mnet.Conn, sub: observable.Subscription<log.Event>): Unit {
    while (true) {
        match (sub.Take()) {
            case Some(ev) =>
                let data = HashMap<String, Any>()
                data.add("type", ev.Type())
                data.add("payload", ev.Payload)
                let msg = HashMap<String, Any>()
                msg.add("type", "log")
                msg.add("data", data)
                let args = HashMap<String, Any>()
                args.add("method", "message")
                args.add("arguments", msg)
                sendFrame(conn, json.MarshalNoEscapeHTML(args))
            case None =>
                return
        }
    }
}

func handleFrame(conn: mnet.Conn, text: String): Unit {
    var root: Any = HashMap<String, Any>()
    try {
        root = json.Parse(text)
    } catch (_: Exception) {
        return
    }
    let objOpt = root as HashMap<String, Any>
    if (objOpt.isNone()) {
        return
    }
    let obj = objOpt.getOrThrow()
    let id = strOf(obj.get("id"))
    let method = strOf(obj.get("method"))
    let args = obj.get("arguments")
    var result: Any = json.Null
    var errCode = ""
    var errMsg = ""
    try {
        let (r, ec, em) = dispatch(conn, method, args)
        result = r
        errCode = ec
        errMsg = em
    } catch (e: Exception) {
        errCode = "internal_error"
        errMsg = e.message
    }
    let resp = HashMap<String, Any>()
    if (id != "") {
        resp.add("id", id)
    }
    resp.add("result", result)
    if (errCode != "") {
        let errObj = HashMap<String, Any>()
        errObj.add("code", errCode)
        errObj.add("message", errMsg)
        errObj.add("details", json.Null)
        resp.add("error", errObj)
    }
    sendFrame(conn, json.MarshalNoEscapeHTML(resp))
}

func strOf(v: Option<Any>): String {
    if (let Some(x) <- v) {
        if (let Some(s) <- (x as String)) {
            return s
        }
    }
    return ""
}

func boolArg(v: Option<Any>, def: Bool): Bool {
    if (let Some(x) <- v) {
        if (let Some(b) <- (x as Bool)) {
            return b
        }
    }
    return def
}

func intArg(v: Option<Any>, def: Int64): Int64 {
    if (let Some(x) <- v) {
        if (let Some(i) <- (x as Int64)) {
            return i
        }
        if (let Some(f) <- (x as Float64)) {
            return Int64(f)
        }
    }
    return def
}

func objArg(v: Option<Any>): HashMap<String, Any> {
    if (let Some(x) <- v) {
        if (let Some(m) <- (x as HashMap<String, Any>)) {
            return m
        }
    }
    return HashMap<String, Any>()
}

func readConfigBytes(path: String): (Array<Byte>, Option<Exception>) {
    try {
        return (fs.File.readFrom(path), None)
    } catch (e: Exception) {
        return (Array<Byte>(0, repeat: 0), Some(e))
    }
}

func dispatch(conn: mnet.Conn, method: String, argsOpt: Option<Any>): (Any, String, String) {
    let args = objArg(argsOpt)
    match (method) {
        case "getIsInit" =>
            return (initialized, "", "")
        case "initClash" =>
            homeDir = strOf(args.get("home-dir"))
            constant.Path.SetHomeDir(homeDir)
            constant.Path.SetConfig("${homeDir}/config.yaml")
            let _ = config.Init(homeDir)
            match (kernel) {
                case Some(k) => k.rebindHome(homeDir)
                case None => kernel = Some(KernelInstance(homeDir))
            }
            initialized = true
            return (true, "", "")
        case "validateConfig" =>
            let path = strOf(argsOpt)
            let (buf, re) = readConfigBytes(path)
            if (re.isSome()) {
                return (json.Null, "core_error", re.getOrThrow().message)
            }
            let (_, err) = config.Parse(buf)
            if (err.isSome()) {
                return (json.Null, "core_error", err.getOrThrow().message)
            }
            return ("", "", "")
        case "setupConfig" =>
            return (setupConfig(args), "", "")
        case "startListener" =>
            return (startListener(), "", "")
        case "stopListener" =>
            if (let Some(k) <- kernel) {
                let receipt = k.stop(timeoutMs: 5000)
                if (!receipt.Ok) {
                    log.Errorln("clashic-core: stopListener unverified: ${receipt.Error}")
                }
            }
            running = false
            return (true, "", "")
        case "shutdown" =>
            if (let Some(sub) <- logSub) {
                log.UnSubscribe(sub)
                logSub = None
            }
            if (let Some(k) <- kernel) {
                let receipt = k.stop(timeoutMs: 5000)
                if (!receipt.Ok) {
                    log.Errorln("clashic-core: shutdown unverified: ${receipt.Error}")
                }
            }
            running = false
            initialized = false
            cfgOpt = None
            cfgText = ""
            return (true, "", "")
        case "forceGc" =>
            return (true, "", "")
        case "getProxies" =>
            return (proxiesJSON(), "", "")
        case "changeProxy" =>
            return (changeProxy(args), "", "")
        case "getTraffic" =>
            let only = boolArg(args, false)
            let _ = only
            let (up, down) = statistic.DefaultManager.Now()
            return (trafficJSON(up, down), "", "")
        case "getTotalTraffic" =>
            let (up, down) = statistic.DefaultManager.Total()
            return (trafficJSON(up, down), "", "")
        case "resetTraffic" =>
            statistic.DefaultManager.ResetStatistic()
            return (true, "", "")
        case "asyncTestDelay" =>
            return (delayJSON(args), "", "")
        case "getConnections" =>
            let snap = statistic.DefaultManager.MakeSnapshot()
            return (route.SnapshotJSONMap(snap), "", "")
        case "closeConnections" =>
            return (closeConnectionsIPC(args), "", "")
        case "resetConnections" =>
            let _ = statistic.DefaultManager.CloseAll()
            return (true, "", "")
        case "getMemory" =>
            let out = HashMap<String, Any>()
            out.add("inuse", Int64(statistic.DefaultManager.Memory()))
            out.add("oslimit", Int64(statistic.DefaultManager.MemoryLimit()))
            return (out, "", "")
        case "startLog" =>
            if (logSub.isNone()) {
                let sub = log.Subscribe()
                logSub = Some(sub)
                spawn {
                    sendLogEvent(conn, sub)
                }
            }
            return (true, "", "")
        case "stopLog" =>
            if (let Some(sub) <- logSub) {
                log.UnSubscribe(sub)
                logSub = None
            }
            return (true, "", "")
        case _ =>
            return (json.Null, "not_implemented", "unknown method: ${method}")
    }
}

func configPath(): String {
    if (homeDir == "") {
        return "config.yaml"
    }
    return "${homeDir}/config.yaml"
}

func setupConfig(args: HashMap<String, Any>): String {
    if (!initialized) {
        return "not initialized"
    }
    testURL = strOf(args.get("test-url"))
    if (testURL == "") {
        testURL = "https://www.gstatic.com/generate_204"
    }
    let path = configPath()
    let (buf, re) = readConfigBytes(path)
    var perr = re
    var cfg: Option<config.Config> = None
    if (re.isNone()) {
        let (c, e) = config.Parse(buf)
        cfg = c
        perr = e
    }
    if (perr.isSome()) {
        // 对照参考核 common.go applyConfigForPlatform（非 strict 面，Linux 宿主）：
        // 读失败与 parse 失败同族——先 log.Errorln（这是 app 桥唯一到用户的面），
        // 再退到内建默认配置让 listeners 可继续服务，result 串原样回错误。
        let msg = perr.getOrThrow().message
        log.Errorln("config apply failed, falling back to the built-in default - no proxies will be available: ${msg}")
        let (fallback, ferr) = config.Parse("{}".toArray())
        if (ferr.isSome()) {
            return msg
        }
        cfgOpt = fallback
        // "{}" 解码到 DefaultRawConfig 与 ParseRawConfig(DefaultRawConfig()) 同值；
        // 内核走 EmbedController 时只接受字节，不能用空字节（空字节会去读原坏文件）。
        cfgText = "{}"
        if (running) {
            if (let Some(k) <- kernel) {
                if (let Some(e) <- k.reload(cfgText, hostPolicy)) {
                    log.Errorln("clashic-core: fallback reload failed: ${e.message}")
                }
            }
        }
        return msg
    }
    cfgOpt = cfg
    cfgText = String.fromUtf8(buf)
    if (running) {
        if (let Some(k) <- kernel) {
            if (let Some(e) <- k.reload(cfgText, hostPolicy)) {
                return e.message
            }
        }
    }
    return ""
}

func startListener(): Bool {
    if (cfgOpt.isNone()) {
        return false
    }
    let k = match (kernel) {
        case Some(x) => x
        case None =>
            if (homeDir == "") {
                log.Errorln("clashic-core: startListener before initClash")
                return false
            }
            let created = KernelInstance(homeDir)
            kernel = Some(created)
            created
    }
    if (running) {
        if (let Some(e) <- k.reload(cfgText, hostPolicy)) {
            log.Errorln("clashic-core: reload on startListener failed: ${e.message}")
            return false
        }
        return true
    }
    let receipt = k.start(cfgText, hostPolicy)
    if (!receipt.Ok) {
        log.Errorln("clashic-core: start failed: ${receipt.Error}")
        running = false
        return false
    }
    running = true
    return true
}

func proxiesJSON(): Any {
    let proxies = tunnel.Proxies()
    let m = HashMap<String, json.RawJson>()
    for (name in proxies.keys()) {
        let p = proxies.get(name).getOrThrow()
        m.add(name, json.RawJson(String.fromUtf8(p.MarshalJSON())))
    }
    let all = ArrayList<String>()
    if (let Some(cfg) <- cfgOpt) {
        for (name in cfg.Proxies.keys()) {
            all.add(name)
        }
    }
    for (name in proxies.keys()) {
        if (!all.contains(name)) {
            all.add(name)
        }
    }
    let out = HashMap<String, Any>()
    out.add("proxies", m)
    out.add("all", all)
    return out
}

func changeProxy(args: HashMap<String, Any>): String {
    let group = strOf(args.get("group-name"))
    let name = strOf(args.get("proxy-name"))
    let proxies = tunnel.Proxies()
    let proxyOpt = proxies.get(group)
    if (proxyOpt.isNone()) {
        return "Not found group"
    }
    let adapter = proxyOpt.getOrThrow().Adapter()
    if (!(adapter is outboundgroup.SelectAble)) {
        return "Group is not selectable"
    }
    let sel = (adapter as outboundgroup.SelectAble).getOrThrow()
    if (name == "") {
        sel.ForceSet(name)
        return ""
    }
    let err = sel.Set(name)
    if (err.isSome()) {
        return err.getOrThrow().message
    }
    return ""
}

func closeTrackerById(id: String): Bool {
    if (id == "") {
        return false
    }
    if (let Some(t) <- statistic.DefaultManager.Get(id)) {
        if (let Some(ct) <- (t as statistic.ClosableTracker)) {
            ct.Close()
            return true
        }
        if (let Some(cc) <- (t as constant.Conn)) {
            cc.Close()
            return true
        }
        if (let Some(pc) <- (t as constant.PacketConn)) {
            pc.Close()
            return true
        }
    }
    return false
}

func closeConnectionsIPC(args: Option<Any>): Bool {
    match (args) {
        case Some(x) =>
            if (let Some(s) <- (x as String)) {
                if (s != "") {
                    return closeTrackerById(s)
                }
                let _ = statistic.DefaultManager.CloseAll()
                return true
            }
            if (let Some(m) <- (x as HashMap<String, Any>)) {
                let singleId = strOf(m.get("id"))
                if (singleId != "") {
                    return closeTrackerById(singleId)
                }
                if (let Some(rawIds) <- m.get("ids")) {
                    if (let Some(ids) <- (rawIds as ArrayList<Any>)) {
                        for (item in ids) {
                            let cid = strOf(Some(item))
                            if (cid != "") {
                                let _ = closeTrackerById(cid)
                            }
                        }
                        return true
                    }
                }
                let _ = statistic.DefaultManager.CloseAll()
                return true
            }
            if (let Some(ids) <- (x as ArrayList<Any>)) {
                for (item in ids) {
                    let cid = strOf(Some(item))
                    if (cid != "") {
                        let _ = closeTrackerById(cid)
                    }
                }
                return true
            }
            let _ = statistic.DefaultManager.CloseAll()
            return true
        case None =>
            let _ = statistic.DefaultManager.CloseAll()
            return true
    }
}

func trafficJSON(up: Int64, down: Int64): Any {
    let out = HashMap<String, Any>()
    out.add("up", up)
    out.add("down", down)
    return out
}

func delayJSON(args: HashMap<String, Any>): Any {
    let name = strOf(args.get("proxy-name"))
    var url = strOf(args.get("test-url"))
    if (url == "") {
        url = testURL
    }
    var timeout = intArg(args.get("timeout"), 5000)
    if (timeout <= 0) {
        timeout = 5000
    }
    var value: Int64 = -1
    if (let Some(p) <- tunnel.Proxies().get(name)) {
        let (ctx, cancel) = context.WithTimeout(context.Background(), Duration.millisecond * timeout)
        try {
            let d = p.URLTest(ctx, url, utils.NewUInt16Ranges(""))
            if (d != 0) {
                value = Int64(d)
            }
        } finally {
            cancel()
        }
    }
    let out = HashMap<String, Any>()
    out.add("url", url)
    out.add("name", name)
    out.add("value", value)
    return out
}