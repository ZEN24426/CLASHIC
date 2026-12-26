# mutsumi → HarmonyOS(OHOS) 缺口与最小改动规格

> 取证对象：`/home/zen/MiaoMeng/mutsumi`，tag `v1.0.0`（提交 `55db8fa`）。
> 取证方式：只读。`modules/` 共 9 个模块、494 个 `.cj`，逐行引用见下文 `文件:行`。
> **本文只记录缺口与规格，不改 `mutsumi-v1.0.0` 一个字节。** 并行会话在 `/home/zen/MiaoMeng/mutsumi`
>
> 注：文中 `文件:行` 锚点来自早期审计快照，切到正式版 v1.0.0 后请按实际内核树复核后再引用。
> 的 `perf/wave3` 上的改动一律不追踪；合入后按 `adapter/kernel.path` 单点切指即可（见 §6）。

## 0. 冻结面基线（供后续反证对照）

| 项 | 实测值 |
|---|---|
| 提交 | `55db8fa100db4b253849e8fce553c7778b98d6c9`（tag `v1.0.0`） |
| 模块 | `mortis_ctl` `mutsumi_base` `mutsumi_contract` `mutsumi_core` `mutsumi_inbound` `mutsumi_log` `mutsumi_outbound` `mutsumi_proto` `mutsumi_schema` |
| 各模块 `cjpm.toml` | `cjc-version = "1.0.6"` / `output-type = "static"` / `compile-option = "-O2"`，**9 份逐字同形** |
| `[target.*]` / `link-option` | 全仓 10 份 toml **零命中**（唯一命中是 `README.md:128` 正文） |
| `main()` | **本仓不含**，由宿主可执行工程提供（`README.md:113`） |
| 条件编译 | **全仓零处** `#[Platform]` / `cfg(...)` / 按 target 分源；平台差异目前只靠手写 `[-]` 桩注释 |
| `@C foreign` 分布 | 12 个 `.cj`：`component/tls/openssl.cj` 56 条、`component/quic/tls_bridge.cj` 16、`common/signal/signal.cj` 14、`crypto/x25519.cj` 13、`transport/ssh/key.cj` 13、`crypto/opensslgcm.cj` 11、`crypto/ed25519.cj` 6、`listener/redir/udp.cj` 6、`component/tun/io.cj` 5、`listener/tun_impl.cj` 3、`component/iface/iface.cj` 2、`component/process/process.cj` 2 |

一句话定性：**这不是"缺一个开关"的问题，而是"整棵树没有平台维度"的问题。** 因此下文所有规格都优先走
**运行期注入**（v1.0.0 已有先例），而不是要求 v1.0.0 引入条件编译。

---

## 1. 外部 `tunFd` 注入

### 1.1 结论（先说答案）

**能直接接管，零改动。** v1.0.0 已经留了三条并行的外部 fd 缝，且语义正好是"鸿蒙 VPN 扩展给的现成 fd"：

1. **构造器**——`mutsumi_core/src/component/tun/io.cj:44-48`
   ```cj
   // 复用外部 fd（如鸿蒙 VPN 扩展传入；owns=false 时 Close 不关闭 fd）。
   public init(fd: Int32, owns!: Bool = true) {
       this.fd = fd
       this.owns = owns
   }
   ```
   `FdTun <: TunIO` 持 `private let fd: Int32` + `private let owns: Bool`（`:39-40`）；
   `Close()` 仅在 `owns == true` 时 `close(fd)`（`:124-135`）⇒ **引擎停止不会关掉宿主的 VPN fd**，
   这正是 `VpnExtensionAbility` 的所有权语义。Linux 自建路径是另一个构造器
   `init(deviceName!: String = "tun0")`（`:51-75`，`open("/dev/net/tun",2,0)` +
   `ioctl(f, tunSetIff, …)`，`tunSetIff = 0x400454ca` 在 `:19`）——OHOS 侧永不走这条。

2. **公开 API**——`mutsumi_inbound/src/listener/tun_impl.cj:487`
   ```cj
   public func StartTunWithFd(fd: Int32, tunnel: constant.Tunnel): Option<Exception> {
       stopTunLocked()
       let (policy, perr) = buildTunPolicy(GetTunConf())
       ...
       let io = tun.FdTun(fd, owns: false)
       let err = startEngine(io, tunnel, policy, true)
   ```
   全仓 **无任何调用点**（只在 `:5` 与 `:484` 注释里出现）⇒ 这是留给宿主的入口，
   **缺的不是内核能力，而是客户端侧的 napi/FFI 桥**。
   关键副作用差异：fd 路径**不执行任何 auto-route / addr / mtu 命令**，
   地址、MTU、路由、DNS 全由 OHOS VpnExtension 侧配置；且启用 legacy DNS 兜底 `172.19.0.2`
   （`tun_impl.cj:403-413`，与 `mutsumi_core/src/dns/server.cj:218,283` 的
   "TUN DNS（如 OHOS 172.19.0.2）"注释呼应——上游已为鸿蒙预留过）。

3. **配置字段**——`mutsumi_inbound/src/listener/config/tun.cj:103-104`
   ```cj
   @Tag["file-descriptor"]
   public var FileDescriptor: Int64 = 0
   ```
   贯通 YAML→`mortis_ctl/src/config/rawconfig.cj:256`、`schema160.cj:192`
   （`t.add("tun.file-descriptor","int")`）、REST 面 `hub/route/configs.cj:231,587`，
   分派在 `tun_impl.cj:520-536`（`if (tunConf.FileDescriptor > 0) { … FdTun(Int32(…), owns:false) }`）。

数据面本身天然可移植：`TunEngine`（`mutsumi_core/src/component/tun/engine.cj:13`）只依赖接口
`TunIO`（`io.cj:10-14`，`Read`/`Write`/`Close`），读写是对 fd 的直接 `read`/`write`
（`io.cj:29-32,87,113`），**不经 `std.net` 封装**；读循环 `engine.cj:82-140` 阻塞在
`ioV.Read(buf,0,65535)`，`Stop()` 靠 `ioV.Close()` 唤醒（`:60`）——注意这条唤醒手段在
`owns=false` 时**不成立**，见缺口 G-3。

### 1.2 次级缺口与最小规格

| 编号 | 缺口 | 最小改动规格 | 落在哪 |
|---|---|---|---|
| **G-1** | fd 生命周期只有"启动"没有"换代"：`StartTunWithFd` 先 `stopTunLocked()` 再重建，但**没有配对的公开 `StopTun()`**（`cleanupTunImpl` 走 `listener.Cleanup()`，会连带把 tproxy 清理一起拉进来） | 只要 v1.0.0 补 `public func StopTun(): Unit`（内部即现成的 `stopTunLocked()`）；补不了就由 adapter 用"新 fd=0 触发 recreate"变通，**并明确记录该变通的代价** | 首选 v1.0.0（1 行 API）；变通在 adapter |
| **G-2** | 两条 fd 路径（`StartTunWithFd` 与 `tun.file-descriptor>0` 的 recreate）**互不知情**：VPN 扩展重连换 fd 时，若配置里也带 `file-descriptor`，`recreateTunImpl` 会用配置值覆盖运行期注入值 | adapter 侧定死唯一入口：**禁用 YAML 的 `file-descriptor`**（进入 CLASHIC 前把它剥掉并告警），fd 只经 `StartTunWithFd` 注入 | CLASHIC adapter |
| **G-3** | `owns=false` 时 `Close()` 不关 fd ⇒ 引擎无法用"关 fd"唤醒阻塞中的 `Read`，停止 VPN 时纤程可能悬住 | 宿主侧在调用 `StopTun` 前先 `shutdown(fd, SHUT_RDWR)`（VpnExtension 允许），或保留 fd 但由 adapter 维护 `pipe2` 自唤醒；**不得**为唤醒而 `close()` 系统交给它的 fd | CLASHIC native/adapter |
| **G-4** | 没有 napi/FFI 桥把 ArkTS 拿到的 fd 送进 `StartTunWithFd`，且 Cangjie 导出符号是 `_CN<包长><包名>…` mangled 形式 | 沿用已验证做法：`native/` 里以 `@C` 导出 C ABI（`MihomoHarbor/docs` 批 118 已真机验证 `HarborStart`→`multitun-vpn1` UP 的链路），C 侧 `core_tun_fd.c` 按 mangled 名调；CLASHIC 侧符号改名为 `Clashic*`（见 `docs/MIGRATION.md` 符号表） | CLASHIC native |
| **G-5** | `bindToDevice`/`SO_MARK` 在 OHOS 不可用，fd 路径的出站回程绑定无处落 | v1.0.0 侧不改；adapter 把策略组退回"按 TUN 地址绑定"（`dialer.cj:180,189,238` 的 `bindToDevice`/`SO_MARK` 是 best-effort，失败静默）⇒ 文档明确 **CLASHIC 的 process/uid/mark 类规则在 OHOS 上恒降级** | 口径确认，无改动 |

---

## 2. 嵌入式启停生命周期

### 2.1 现状：模板确实是 `ArmSignals()` + 阻塞 `Main(argv)`

`README.md:113-123` 给的接入模板：
```cj
main(argv: Array<String>): Int64 {
    // 必须在 main 的第一条语句调用，确保信号掩码贴在线程组组长上
    entry.ArmSignals()
    return Int64(entry.Main(argv))
}
```

公开面只有 5 个（`mortis_ctl/src/hub/entry/entry.cj`）：
`class EntryOptions`(`:55`)、`fromEnv()`(`:87`)、`parseFlags(argv)`(`:109`)、
`ArmSignals(): Bool`(`:171`)、`Main(argv, block!: Bool = true): Int32`(`:399`)。

对嵌入真正有利的三点，v1.0.0 **已经具备**：

- `Main(argv, block: false)` = 同步装配、**不进信号循环、不做 Shutdown**，注释原文
  "block: false 供测试直接断言装配结果（不进入信号循环、不做 executor.Shutdown()）"（`:398`）
  ⇒ 这就是现成的 **Start 原语**。
- `route.SetEmbedMode(embed: Bool)`（`mortis_ctl/src/hub/route/route.cj:48`，对齐上游
  `patch_android` 注入 `true`）已经会关掉 `PUT/PATCH /configs`(`configs.cj:34`)、
  `restart`(`route.cj:395`)、`rules` 改写(`rules.cj:20`)、`upgrade`(`upgrade.cj:15`)
  ⇒ 嵌入所需"宿主独占控制面"的开关已存在，**CLASHIC 必须默认置 true**。
- `hub.Parse(configBytes, options:)`（`mortis_ctl/src/hub/hub.cj:95`）、
  `executor.ApplyConfig(cfg, force)`(`executor.cj:97`)、`executor.Shutdown()`(`:611`) 全公开
  ⇒ Reload 的两条不依赖信号的路已在。

### 2.2 阻塞点（逐条实测）

| 编号 | 阻塞点 | 证据 | 对嵌入的后果 |
|---|---|---|---|
| **B-1** | `Main(block:true)` 的常驻循环永不返回：`while (!p.Terminated()) { p.Poll(reload, sliceNs: SteadyWaitNs) }`（`entry.cj:597-602`）；信号掩码不可用时的兜底更狠——`while (true) { sleep(Duration.second) }`（`:612-614`，**不可中断**） | 见左 | 宿主主线程绝不能走 `block:true`；CLASHIC 只用 `block:false` |
| **B-2** | 信号机是**进程级独占**：`ArmSignals()` 必须贴在 OS 线程组组长上且必须是 main 第一条语句（`entry.cj:171-180`；`signal.cj:34-44` 说明入队前被丢弃）；只用同步 `sigtimedwait`，异步 handler 实测崩（`signal.cj:86-89`）；`Ignore()` 会改**进程级** `SIGHUP/SIGINT/SIGTERM` 处置（`entry.cj:535-539`） | 见左 | 与宿主（OHOS 运行时）自己的信号处置不可共存 ⇒ **CLASHIC 一律不调 `ArmSignals()`**，SIGHUP 重载在 OHOS 上作废，重载只走 `ApplyConfig` |
| **B-3** | 无持有者结构体：**全部内核状态散在包顶层 `var`**。抽样即有 `executor.applyMux`(`executor.cj:57`)、`route.uiPath/embedMode/http·tls·unix Server+Listener`(`route.cj:35,38,41-46`)、`tunnel.state/Tunnel`(`tunnel.cj:63,388`)、`statistic.DefaultManager`(`statistic.cj:506`)、`listener` 的 8 处顶层 `var`(`listener.cj:32-39,399,401,428-429,473-474,541`)、`tun_impl.cj:37-44,315-319` 等 | 见左 | **同进程只能有一个内核实例**；"Stop 后重新 Start"能否成立取决于每个 `var` 是否被复位，v1.0.0 未提供该保证 ⇒ 规格上把 Stop→Start 当**冷启**对待 |
| **B-4** | 包初始化即起后台纤程：`let _ = spawn { DefaultManager.handle() }`（`statistic.cj:509`，对齐 Go `init` 的 `go handle()`） | 见左 | 一 `import mutsumi_core.tunnel.statistic` 就有 1s ticker 常驻，`Stop()` 无法停它 ⇒ 文档记为"进程寿命级副作用" |
| **B-5** | **会杀死宿主**：`iptablesFailed()` 记错误后 `env.exit(2)`（`executor.cj:552-556`，对齐上游 `os.Exit(2)`），由 `updateIPTables`（`:559-608`）在**首次 ApplyConfig 与每次 reload** 都可能触发 | 见左 | OHOS 侧必须在进入内核前保证不触发该路径（tproxy 关闭）；见 P-1 |
| **B-6** | `Shutdown()` **不幂等且不完整**：`listener.Cleanup()` 实际只清 Tun（`listener.cj:586-590` 原文"关闭 Tun 监听器"），REST 控制器、DNS server、各代理监听、provider、NTP、statistic ticker **都不在此路径内**；无幂等标志 | 见左 | Stop 不能只靠它；CLASHIC 侧需自建"收尾清单"并逐项 try |
| **B-7** | 首次装配会**写盘**：`config.Init(HomeDir())` 在缺 `config.yaml` 时写出 `mixed-port: 7890`（`mortis_ctl/src/config/initial.cj:24-31`）；`Path` 惰性读 `HOME`/`XDG_CONFIG_HOME`/`SAFE_PATHS`/`SKIP_SAFE_PATH_CHECK`（`mutsumi_contract/src/constant/path.cj:149-200`） | 见左 | OHOS 沙箱只能写应用 files 目录 ⇒ 进入前必须 `SetHomeDir(<app files dir>)`，且 `SAFE_PATHS` 口径要显式设定 |
| **B-8** | `loadProvider` 阻塞：`executor.cj:401-430` 内部 `spawn` 后 `wg.Wait()`；REST 服务则是异步起 ⇒ `hub.Parse` 既不是"立即返回"也不是"全就绪" | 见左 | Start 必须是"提交装配 + 轮询就绪"，不能承诺同步完成 |

### 2.3 最小接口规格（CLASHIC 侧新写，不改 v1.0.0）

```cj
// adapter/src/kernel/lifecycle.cj（规格草案，包名 clashic.adapter.kernel）
public class KernelInstance {          // B-3：进程内只允许构造一次，构造即校验全局未被污染
    public init(homeDir: String) {}    //    B-7：内部立刻 constant.Path.SetHomeDir
    public func start(configBytes: Array<Byte>, opts: entry.EntryOptions): StartReceipt
    public func reload(configBytes: Array<Byte>): ReloadReceipt      // 走 hub.Parse / executor.ApplyConfig(force:true)
    public func attachTun(fd: Int32): Option<Exception>              // 走 listener.StartTunWithFd(fd, tunnel.Tunnel)
    public func detachTun(): Option<Exception>                       // G-1/G-3（v1.0.0 未给 StopTun 时按 §1.2 变通）
    public func stop(): StopReceipt    // B-6：逐项收尾 + 显式标 unverified，绝不宣称"已停干净"
    public func state(): KernelState   // idle / assembling / running / stopping / stopped / unverified
}
```

三条硬约束写进实现：**①** `route.SetEmbedMode(true)` 必须是 `init` 的第一件事；
**②** 全程不触碰 `entry.ArmSignals()`（B-2）；**③** `stop()` 的返回值必须允许
"已请求但未证明"这一态——沿用客户端 `app-cj` 已有的 `CoreStop`/`CheckedStop` 合流语义
（`MihomoHarbor/app-cj/src/cangjie/vpn/core_stop.cj`），不要新造一套。

---

## 3. 平台隔离（Linux 专属代码清单）

分组口径：**P1 必须桩掉 / P2 必须由注入接管 / P3 原样可用 / P4 v1.0.0 已 `[-]` 桩**。
`mutsumi-v1.0.0` 里**没有任何编译期开关**（§0），所以"条件编译"在本树只能落成
**按 target 分文件 + 宿主选择依赖**，或**运行期注入开关**。建议后者（对 v1.0.0 零改动），
只在 8 个热点文件上考虑前者。

### 3.1 P1 · OHOS 必须桩掉（app 沙箱无 root / 无 iproute2 / 无 /proc 跨进程）

| 位置 | 原文/调用 | 说明 |
|---|---|---|
| `mortis_ctl/src/hub/executor/iptables.cj:30` | `executeWithOutput("iptables", ["-V"])` | 无 iptables 可执行文件 |
| `iptables.cj:118-119,123` | `ip -f inet rule add fwmark …` / `ip route add local default` / `sysctl -w net.ipv4.ip_forward=1` | 需 CAP_NET_ADMIN + iproute2 |
| `iptables.cj:124-142` + 清理 `:215` | 约 20 条 `iptables -t mangle …` | 同上 |
| `mortis_ctl/src/hub/executor/executor.cj:552-605` | `iptablesFailed(…)`→`env.exit(2)`；`setTProxyIPTables(…)` | **与 B-5 同一条**，桩掉是硬前提 |
| `mutsumi_inbound/src/listener/tun_impl.cj:24-25,46-51` | `@C foreign func system(cmd: CString): Int32` + `runCmd` | 沙箱内 shell 语义不可用 |
| `tun_impl.cj:208-267,295-297` | `applyAutoRoute`，`while ip rule del pref …` | 路由由 VpnExtension 装 |
| `tun_impl.cj:63-67` | `fs.Directory.readFrom("/sys/class/net")` | sysfs 枚举大概率被拒（只影响自动命名） |
| `tun_impl.cj:558` | `resolver.AddSystemDnsBlacklist(…)` | 系统 DNS 语义不同 |
| `mutsumi_core/src/component/tun/io.cj:52-71` | `open("/dev/net/tun")` + `TUNSETIFF` | OHOS 打不开，走 `init(fd, owns:false)` |
| `mutsumi_core/src/component/process/process.cj:126,197,201,230,236,289` | `/proc/<pid>/{status,exe,fd}`、`/proc/net/<proto>` | 沙箱看不到他进程；`:67,:195` 已自认"Android/OHOS 降级" |
| `mutsumi_core/src/component/resolver/hosts/hosts.cj:19` | `let hostsFilePath = "/etc/hosts"` | 读取失败必须非致命 |
| `mutsumi_inbound/src/listener/redir/udp.cj:21-70,220-230,293` | `setsockopt(IP_TRANSPARENT)` / `IP_RECVORIGDSTADDR` | TPROXY 全家需 NET_ADMIN |
| `mutsumi_inbound/src/listener/redir/server.cj:4` | `getsockopt(SOL_IP, SO_ORIGINAL_DST=80)` | 同上 |
| `mutsumi_core/src/component/dialer/bind.cj:10`、`component/dhcp/dhcp.cj:5` | `SO_BINDTODEVICE`（std.net 无接口） | 沙箱不可用 |
| `mutsumi_inbound` `listener/dhcp.cj` | UDP 端口 68 绑定 | OHOS 应用侧不成立 |

### 3.2 P2 · 必须由注入/预处理接管

| 位置 | 现状 | CLASHIC 接管方式 |
|---|---|---|
| `mutsumi_core/src/component/dialer/dialer.cj:180,189,238` | `sock.bindToDevice = ifaceName` / `SO_MARK`（best-effort 静默） | 退回"绑 TUN 地址"；UDP 侧本就没有 bindToDevice（`:11,:219`）⇒ 记 G-5 口径 |
| `mutsumi_core/src/dns/system.cj:146,172-176,214-215` | 读 `/etc/resolv.conf`，失败兜底硬编码 `114.114.114.114` / `8.8.8.8` | 用 VpnExtension 交接的 `DnsServers` 覆写系统 DNS 来源（**这条不做就会静默用公网 DNS 兜底**） |
| `mutsumi_core/src/component/geodata/init.cj:100-121,143-165,176-193,213` | 自动下载/删除 `GeoSite.dat`/`GeoIP.dat`/`Country.mmdb`/`ASN.mmdb`，落在 `HomeDir()`（`mutsumi_contract/src/constant/path.cj:291-359`） | 随包预置到应用 files 目录 + `SetHomeDir` 指过去 + 关闭写侧（禁下载/禁删除） |
| `mutsumi_core/src/component/iface/iface.cj:53-57,212-214` | `getifaddrs`（可用）+ `/sys/class/net/<name>/<leaf>` 读 mtu/ifindex（可能被拒） | MTU/ifindex 由 VpnExtension 配置注入 |
| `mutsumi_core/src/component/tls/openssl.cj:6-8` | 注释原文：`OHOS：[-] 待接线（应用层无法链接期引用 libssl，需 dlsym 运行时装载，MihomoHarbor API26 先例；本文件 FFI 声明面保持稳定，届时仅换绑定层）` | 换绑定层为运行时装载（v1.0.0 已把"只换绑定、声明面不动"写进注释）⇒ 56 条 FFI 声明不动 |
| `mutsumi_core/src/component/quic/tls_bridge.cj:261-306` + `quic/{client,server}.cj` | `@C` 外部函数，C 体在**仓外** | 见 §4 |

### 3.3 P3 · 原样可用（别乱动）

`component/tun/policy.cj:754-778` 的 `PlanAutoRoute` 是**纯计划计算**（产出 iproute2 串而不执行），
执行者才是 P1 ⇒ 保留计划、只桩执行器即可。
`mutsumi_base/src/common/signal/signal.cj:98-143`（`sigaction`/`pthread_sigmask`/`sigtimedwait`/`gettid`）
在 OHOS musl 下是普通进程语义，能跑（但见 B-2：**CLASHIC 不使用**）。
`/proc/self/statm`（`component/memory/memory.cj:24`、`statistic.cj:167`）沙箱内可读。
全仓约 90 处 `spawn { … }` 是 Cangjie 运行时纤程（MProc），**不是进程创建**，完全可移植。
`quic`/`tuic`/`hysteria` 传输逻辑本体可移植（受 §4 链接前提约束）。

### 3.4 P4 · v1.0.0 已有桩（注释级，非宏级）

`mutsumi_base/src/common/sockopt/sockopt.cj:5-24`（`SO_MARK is not implemented (no fd access in Cangjie std.net)`，fail-fast）、
`mortis_ctl/src/hub/route/restart.cj:4,18-24`（"Cangjie 运行时无 syscall.Exec"，恒 500）、
`mutsumi_core/src/component/updater/updater.cj:5`（HTTP 下载 mmdb/dat `[-]`）、
`mutsumi_inbound/src/listener/listener.cj:58,395`（`TProxyPort: Int64 // [-] tproxy 未移植，恒 0`）。
⇒ **好消息**：tproxy 面已经恒 0，说明 `updateIPTables` 在默认配置下未必被触发；
**坏消息**：`listener.cj:572` 的 `ReCreateTun` 由 `executor.cj:99-126` 的 `ApplyConfig` 第 12 步固定调用，
且 `executor.cj:568` 只规定"tun 启用时禁止自动设 iptables"——即 **P1 与 B-5 的触发条件取决于配置组合**，
CLASHIC 必须把"tun 启用 + tproxy 关闭"钉成硬前提（见 §5 C-2）。

---

## 4. 底层 C 依赖交叉编译（QuicTLS 桥 + libssl/libcrypto）

### 4.1 实测事实

- v1.0.0 树内 **零 C/二进制/构建脚本**：扩展普查 = 494 `.cj` / 10 `.toml` / 2 `.md` / 1 yaml / 1 lock；
  对 `*.c *.h *.cc *.cpp *.so *.a Makefile *.sh CMakeLists.txt` **全部零命中**。
  `README.md:125-128` 明确"本仓库以纯静态库 workspace 发布，不内置"，两项外部依赖（QuicTLS 桥、
  OpenSSL 运行库）**由宿主工程自备**。
- 桥源：`/home/zen/MiaoMeng/third_party/quictls/quic_tls_bridge.c`（232 行）；已随迁到
  `CLASHIC/third_party/quictls/`。
- **符号面已逐符号核对通过**（本次实测，纠正"未证"记录）：
  v1.0.0 `tls_bridge.cj` 声明 15 个 `qh_tls_*`
  （`new_client new_server new_server_pem set_transport_params export_keying_material handshake feed
  take_crypto take_secret take_peer_params is_done alert_code free_crypto free last_error`）
  与 `third_party/quictls/libquictlsbridge.so`（x86-64）**及** `third_party/quictls/ohos/libquictlsbridge.so`
  （ARM aarch64，33264B）的 `nm -D` 导出集 **两侧 diff 为空**。
  预编件 NEEDED：`libssl.so.4 libcrypto.so.4 libc(.so.6)`，**无 rpath**。
- 盘上库架构实测（`file`）：`/usr/lib/{libssl.so.4,libcrypto.so.4}` = x86-64（OpenSSL 4.1.1）；
  `/home/zen/MihomoHarbor/.deps/openssl-ohos/lib/{libssl.so.4,libcrypto.so.4,libssl.a,libcrypto.a}` = **aarch64**
  （OpenSSL 4.0.0，HANDOVER 记为 DevEco clang 15 交叉编成）。
- 真实链接行只存在于**外部工程**，且全是构建机绝对路径：
  `harbor-ohos/cjpm.toml:12-13`
  `[target.aarch64-linux-ohos] link-option = '--sysroot=${DEVECO_OH_NATIVE_HOME}/sysroot -L${DEVECO_OH_NATIVE_HOME}/sysroot/usr/lib/aarch64-linux-ohos -L/home/zen/MihomoHarbor/.deps/openssl-ohos/lib -l:libssl.so.4 -l:libcrypto.so.4 -L/home/zen/MiaoMeng/third_party/quictls/ohos -l:libquictlsbridge.so'`

### 4.2 缺口清单

| 编号 | 缺口 | 需要补什么 |
|---|---|---|
| **N-1** | 桥的跨编**从未脚本化**：能找到的只有宿主版 `cc -O2 -fPIC -c` + `ar rcs`（`app-win/native/harbor-core-win/build-linux.sh:11-12`）与 mingw 版（`build-win.sh:34`）；OHOS 版只有 `tracking/features.md:312` 的一句叙述，**无命令** | 新增 `third_party/quictls/build.sh`，参数化 `CC`/`--target=aarch64-unknown-linux-ohos`/`--sysroot`/`-D__MUSL__`/`-I<openssl-ohos include>`，并产出 `ohos/libquictlsbridge.so`；**改符号后必须重跑**，否则 `.so` 与 v1.0.0 声明面漂移无人察觉（本次 15/15 一致只是当前快照） |
| **N-2** | 链接路径全为构建机绝对路径，`third_party/quictls` 不在快照内（`features.md:2895`、`HANDOVER.md:2468`：换机即失效） | CLASHIC 内一律用 `$CLASHIC_ROOT` 相对派生；`adapter/kernel.path` 单点指内核（§6） |
| **N-3** | **本机没有 OHOS 工具链**：`/home/zen/DevEco-Studio` NOT FOUND；`harbor-ohos/{Scrt1,crti,crtn}.o` 是指向 DevEco sysroot 的**断链软链**（已随迁排除）；`DEVECO_OH_NATIVE_HOME` 未设；无 `hdc`；无 `aarch64-unknown-linux-ohos-clang` | 装 DevEco SDK（native + Cangjie 插件）；恢复三个 crt 软链的做法要记进构建文档——`HANDOVER` 记录了原因："cjc 直调 ld.lld 时裸 `Scrt1.o/crti.o/crtn.o` 不查 `-L`，需在工程根目录放软链" |
| **N-4** | **Cangjie 侧没有 aarch64-linux-ohos 运行时/标准库**：SDK 1.0.6（`/home/zen/cangjie/cangjie/bin/cjc` → `Cangjie Compiler: 1.0.6 (cjnative) / Target: x86_64-unknown-linux-gnu`）与 1.2.1（`/home/zen/.cangjie-sdk/26.0/...`）的 `lib/ runtime/lib/ modules/` **只有 `linux_x86_64_cjnative` 与 `windows_x86_64_cjnative`**，两 SDK 内 `*aarch64*`/`*ohos*` 零命中 | 装 **DevEco 自带的 Cangjie 26 工具链**（历史成功即用它，见 `HANDOVER` M2a"全量 127 包交叉编译 aarch64-linux-ohos 成功"），并把它设为 OHOS 构建的 `cjc`；**这是 OHOS 编译的第一卡点** |
| **N-5** | v1.0.0 自身无任何 `[target.aarch64-linux-ohos]` 段（§0），即 **v1.0.0 静态库在 OHOS target 下的编译开关只能落在宿主** | 宿主（CLASHIC）在调用 `cjc/cjpm` 时带 `--target aarch64-linux-ohos` + sysroot，v1.0.0 侧不动；`third_party/` 之外还要随包 `libcangjie-runtime.so`、`libcangjie-std-*.so`、`libboundscheck.so`、`libc++.so`、`libpcre2-8.so.0`（M2e 真机清单） |
| **N-6** | OHOS 侧 `libssl/libcrypto` 的装载形态未定：链接期 `-l:libssl.so.4` vs §3.2 要求的 `dlsym` 运行时装载（`openssl.cj:8` 已声明要后者） | 先按已验证的链接期方案（`.deps/openssl-ohos` 随包）跑通，再评估切运行时装载；**两条路都要留开关**，切换点唯一在 `component/tls` 绑定层 |
| **N-7** | `mutsumi_base/src/common/crypto/{x25519,ed25519,opensslgcm}.cj` 与 `mutsumi_proto/src/transport/ssh/key.cj:11-200` 合计约 40 条 `EVP_*` libcrypto FFI | 确认 OHOS NDK 自带 libcrypto 与随包 OpenSSL 4 **符号版本不撞车**（同名不同版本是链接期最阴的坑）；建议只随包 `-l:libcrypto.so.4` 全名形式，禁 `-lcrypto` |

---

## 5. CLASHIC 侧对接清单（本轮已落 / 待落）

| 编号 | 事项 | 状态 |
|---|---|---|
| C-1 | 依赖指向单点化：`adapter/kernel.path` + `scripts/sync-deps.sh` 生成各 `cjpm.toml` 的 9 模块 path 依赖 | 已落 |
| C-2 | 配置前置器：进入内核前剥 `tun.file-descriptor`（G-2）、强制 `tproxy` 关闭（B-5/P-1）、`SetHomeDir` 指沙箱（B-7）、geo 关写侧（P-2） | **待落**（规格见 §1.2/§2.3/§3.2） |
| C-3 | `KernelInstance` 生命周期封装（不用 `ArmSignals`，只用 `Main(block:false)`/`hub.Parse`/`ApplyConfig`/`Shutdown`） | 规格已定，实现待落 |
| C-4 | 控制面：保持 v1.0.0 自带 REST/WS（`mortis_ctl.hub.route`）兼容层，另留直读 `RuntimeSnapshot` 的抽象边界（`mutsumi_core/src/tunnel/tunnel.cj` 的 `currentSnapshot()` 一族）——**注意**：`SetEmbedMode(true)` 会关掉写侧 REST，读侧不受影响 | 边界已预留，快照读侧待接 |
| C-5 | 符号/品牌：`FlClash*`→`Clashic*`、`libflclash_core.so`→`libclashic_core.so`、`harbor_*` 文件→`clashic_*`、cjpm name、bundle、`HARBOR_CORE`→`CLASHIC_CORE` | 已落（对照表见 `docs/MIGRATION.md`） |
| C-6 | 内核日志串仍含 `Mihomo`（如 `executor.cj:615` 的 `"Mihomo shutting down"`）—— **v1.0.0 冻结面，不改**；客户端 UI 不得按日志文案匹配，只按 IPC 结构化字段 | 已记为约束 |

## 6. 日后切到 `perf/wave3` 的操作口径

只改 `adapter/kernel.path` 一行（或设 `CLASHIC_KERNEL_ROOT` 环境变量覆盖），再跑
`scripts/sync-deps.sh` 重新生成各 `cjpm.toml`，然后**第一件事是复跑 §4.1 的逐符号 diff 与
§1.1/§2.1 的四处 `文件:行` 锚点**——本文件的所有结论都钉在 `55db8fa` 上，
切指即作废，不得沿用。
