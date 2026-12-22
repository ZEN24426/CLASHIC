# 隔离的 N-API 描述符实验

这里不是应用代码，不随 HAP 打包、不调用系统 VPN，也不能视为已完成的 VPN 桥。`napi_experiment.c` 源自本项目 `research/ohclash/entry/src/main/cpp/napi_init.c`，上游固定提交与 GPL-3.0 许可见 `research/ohclash/native/SOURCE.md` 和项目的 `research/PORT-REPORT.md`。本目录的改动仅用于验证描述符转交；保留上游许可及对应源码是未来分发的前提。

上游异步 `startTunAsync` 在接收有效 fd 之后、分配工作对象失败时抛异常但不关闭该 fd；其调用方又已放弃该 fd，可能泄漏。本实验将接口改为**借用传入 fd**：分配工作对象后以 `F_DUPFD_CLOEXEC` 复制 fd，异步排队失败或任务未执行由桥关闭副本；任务执行时副本转交给承诺所有路径消费它的 `ClashicStartTunAtEpoch`。桥不关闭原始 fd。同步的消费式 `startTun` 不再导出。调用方须保留原 fd 直至系统接口的所有权契约明确，不能把本实验推断成系统授权应用关闭原 fd。副本的内核侧所有后续失败和关闭路径仍要继续验证，包括 sing-tun 随依赖升级的行为。

本次增加 N-API 参数获取、Promise 和资源名称创建结果检查，失败时复用排队失败的资源清理路径；AArch64 交叉编译链接通过。这些错误分支尚未通过真实 N-API 环境注入验证，不能据此断言异常或任务调度行为已经完成验证。

2026-11-20 修复整数截断边界：实验 N-API 先读取 double，再检查有限、整数及 0 至 `INT32_MAX` 后才转换；拒绝过大值、小数、NaN 和无穷。重复函数意外返回借用源 fd 时，也不再宣称拥有或关闭该数字。注入式 C 宿主测试覆盖数值端点和重复函数异常，目标 AArch64 链接通过；未在真实 N-API 运行时或系统 TUN 上验证。应用的 `TunConnection` 和 `VpnSession` 同样检查该范围，但它们的系统启动门控仍关闭。

`fd_lease_test.c` 使用注入式假复制和关闭函数，在 Windows 宿主执行 C 代码，覆盖无效输入、复制失败、重复建立、失败清理、重复清理及所有权转交；它不测试真实系统 fd、N-API 队列、线程竞争、Go 运行时或设备。运行：

```powershell
./tools/vpn-bridge/native/run-host-test.ps1 -LlvmBin '<HarmonyOS NDK>/llvm/bin'
```

已使用 SDK 26 NDK 交叉编译并链接实验 SO 和旧探针核心，`llvm-readelf` 显示 AArch64 ELF；该实验桥未在设备加载。`research/ohclash` 的核心采用 `OH_NetConn_BindSocket`，仅限经过内核 dialer 钩子的 socket，不能声称全部出站、DNS 或 UDP 已受保护。物理网络选择依赖 `GET_NETWORK_INFO`；主应用已声明该权限，独立探针在无 VPN 时观察到一次绑定成功，但并不证明 VPN 激活时的路由与全路径覆盖。若不能证明覆盖，必须禁止启动，不能退回未保护的流量。

例如，已有 `research/probe/clashic_core.h` 和 `research/probe/libclashic_core.so` 时，从项目根目录运行以下命令；只写入临时目录，不修改探针或应用。`$ndk` 为 CLT 的 `sdk/default/openharmony/native`：

```powershell
& "$ndk/llvm/bin/clang.exe" --target=aarch64-linux-ohos "--sysroot=$ndk/sysroot" -fPIC -shared -Iresearch/probe -Itools/vpn-bridge/native tools/vpn-bridge/native/napi_experiment.c tools/vpn-bridge/native/fd_lease.c -Lresearch/probe -lclashic_core '-lace_napi.z' '-Wl,-rpath,$ORIGIN' -o "$env:TEMP/libclashic_napi_experiment.so"
& "$ndk/llvm/bin/llvm-readelf.exe" -h -d "$env:TEMP/libclashic_napi_experiment.so"
```

SDK 26 的 `VpnConnection.protectProcessNet()` 自 API 22 起可用，文档说明使受保护的应用进程发出数据走物理网络，系统示例先等待其成功再创建 VPN。公开 OpenHarmony 版本以 socket hook 施加保护而且保护失败不一定阻止 socket 返回；本机 OpenHarmony Go 的直接 socket 系统调用不能假定经过该 hook。不能据此声称所有出站受保护。详细源码证据见 `research/NETWORK-PROTECTION-REVIEW.md`。文档也未清楚说明受保护进程边界、既有 socket、撤销和重启时机。尤其须验证 UI 和扩展的进程隔离、物理网络切换与取消。`protect(fd)` 只保护指定 socket。两者都尚未在此实验中调用。

设备加载、签名、系统 VPN 授权、TUN 收发、IPv4/IPv6、DNS、代理协议、网络切换、异常退出及泄漏测试均未执行。参考：[华为 VPN API](https://developer.huawei.com/consumer/en/doc/harmonyos-references/js-apis-net-vpnextension/)。
