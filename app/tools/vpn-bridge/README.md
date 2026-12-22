# VPN 生命周期主机测试

生产桥接和构建路径见[原生内核集成](../../entry/src/main/cpp/INTEGRATION.md)。使用 Node 24，在仓库根目录运行本目录的主机测试。

```powershell
$tests = @(rg --files app/tools/vpn-bridge -g '*.test.mjs')
node --test @tests
```

## 早期生命周期实验记录

以下段落记录真实内核接入前的实验。

应用中的 `entry/src/main/ets/vpn/VpnSession.ts` 是可注入生命周期协调器；`tools/vpn-bridge/VpnSession.ts` 仅重导出同一实现供主机测试。扩展为预备 TUN 适配器创建没有内核的会话，并在销毁时请求关闭；没有实际内核适配器时拒绝启动。实验 HAP 的 N-API 已提供版本查询和异步受检停止入口，及独立的停止状态适配器，但没有实际引擎调用方，也未接通内核数据通路。测试中的系统和内核均为假对象，不能证明 VPN 工作或设备安全。

它先等待内核准备，然后调用系统侧创建，最后将返回的文件描述符借给内核；清理时先等待内核停止，再尝试销毁该 VPN。若内核停机报错或未完成，不能证明 I/O 已停止，故保留 TUN，不调用 destroy；清理失败时阻止再次启动并允许重试。停止竞争启动时请求取消，等待正在执行的调用完成后清理；重复和重入的停止请求合并。若创建拒绝，连接所有权和结果被视为未知，不调用 destroy，也不允许再次启动，必须由真实平台适配器通过系统状态与错误码核实并恢复；当前未实现这一恢复。参考实现特别对 2203002 避免销毁已有 VPN，不能推定 destroy 总是安全。

`VpnSession`、`CoreStop` 和 `CoreLifecycleStop` 的安全关键状态、任务和内部方法使用 ECMAScript 私有成员，并冻结实例，阻止普通调用方通过同名实例字段或属性遮蔽来重置状态、替换停止 Promise。主机测试覆盖在未确认清理时尝试篡改状态或伪造已完成任务；这些措施不防止控制同进程原型或底层运行时的代码，也尚未在鸿蒙设备验证运行时语义。

`PacketEngine.prepare()` 是适配器必须满足的契约，不是现有功能：必须保证每个上游 socket 在连接或发送前受到系统保护。公开 OpenHarmony 实现的 `protectProcessNet()` 经 socket hook 工作，且失败未必阻断 socket；本机 OpenHarmony Go 使用原始 socket 系统调用，不能假设这些调用必然经过该 hook，详见 `research/NETWORK-PROTECTION-REVIEW.md`。`stop()` 默认等待最多 5 秒，超时只向调用者报告仍在进行；它不会取消系统调用、不会假装资源已释放，后台任务仍被持有，新的启动被拒绝。迟到的创建成功后才按已确认的所有权清理。若平台 `create()` 或 `engine.stop()` 永不返回，隧道仍可能无法销毁；若 `engine.stop()` 报错，协调器保留 TUN 并等待后续重试。实际设备仍需要可证明的工作线程退出、系统生命周期和异常恢复设计，不能凭有界等待宣称无黑洞。

应用代码中的 `SystemTunConnection.ets` 和 `TunConnection.ts` 是系统 `VpnConnection` 的预备适配边界。创建对象本身不调用系统接口；`create()` 首先经过当前恒拒绝的保护门控，再延迟创建系统连接。仅在系统 `create()` 正常返回后允许调用 `destroy()`；拒绝时标记所有权不明并禁止销毁。后端成功返回但 fd 无效时，包装器产生与其精确实例绑定的错误证明，协调器确认来自该实例后才尝试清理；其他适配器不能通过重放另一实例的错误宣称所有权。授权回调或后端抛错仍被转换为不携带该证明的错误。组合及伪造错误回归测试仅证明契约。扩展工厂当前未被调用且每个实例只允许创建一次；它创建不含引擎的会话，尚未与真实内核接通。

扩展的 `onDestroy()` 同步关闭本地门控、使适配器失效，并以 best-effort 方式请求会话 `close()`；本地门控关闭不撤销系统网络保护。必须先停止实际内核的收发线程，避免与系统销毁并发。迟到成功的创建返回与适配器实例绑定的“已创建、需清理”证明，不把 fd 暴露给调用方；协调器在停止内核后才销毁，失败或所有权未知时保持阻断。适配器的 `shutdown()` 仅供调用方已确保内核收发停止后使用。`close()` 禁止重启；即使等待超时，后台任务仍保留且不能重新启动。组合测试覆盖这些竞态，但扩展尚未接通真实内核；SDK 的 `onDestroy(): void` 不保证系统等待异步清理，进程可能提前终止，实际设备仍需完整恢复机制。门控不得开放。所返回的 fd 暂按借用处理，应用不会关闭它；这是保守实验约定，并非已经验证的商用设备契约。

生命周期适配器内部不得等待对同一 `VpnSession.stop()` 的重入调用，否则会形成循环等待；同步取消回调中的重复停止请求可以加入已发布的停止任务。真实适配器必须区分可撤销请求、已退出和结果未知，并防止旧会话的异步回调在新会话中使用已复用的 fd 数值。

传入的 TUN fd 只是借用。公开 API 文档没有明确谁关闭原 fd。固定的 [OpenHarmony 实现 f50aa80](https://github.com/openharmony/communication_netmanager_ext/blob/f50aa80af15c13982add1279ea2dc891b8094aad/frameworks/native/netvpnclient/src/vpn_interface.cpp#L105-L182) 将收到的 fd 保存于 VPN 客户端并在重建或销毁时关闭，[N-API 返回该 fd](https://github.com/openharmony/communication_netmanager_ext/blob/f50aa80af15c13982add1279ea2dc891b8094aad/frameworks/js/napi/vpnext/src/vpn_exec_ext.cpp#L60-L88)；[create 后续阶段也可能失败](https://github.com/openharmony/communication_netmanager_ext/blob/f50aa80af15c13982add1279ea2dc891b8094aad/frameworks/native/netvpnclient/src/networkvpn_client.cpp#L231-L295)。这是开源版本的实现证据，并非商用 HarmonyOS API 26 固件的契约。若原 fd 由系统持有，应用自行关闭后系统再次关闭同一整数可能误关复用的其他 fd；复制和系统销毁必须串行化，副本与原 fd 指向同一打开文件描述，销毁原 fd 不等于内核副本已释放。此处模型既不关闭、也不复制；必须核实实际设备及 NAPI/进程边界。实际实现还需完整的数据收发、线程安全回调、路由/DNS、健康检查、保护所有出站 socket、系统销毁及设备测试。

注意：`research/ohclash` 的 `ClashicStartTunAtEpoch` 会**消费并关闭**其传入 fd（包括部分失败路径），与本实验的借用契约不兼容，绝不可直接对接。内核第二层副本现通过同一个 `os.File` 交到 NativeTun，错误和 panic 清理使用同一对象，但真实 TUN 和全部后台活动仍未验证；详见 `research/TUN-FD-DUPLICATION-REVIEW.md`。该参考项目用物理网络绑定处理出站，尚未证明覆盖全部连接和 DNS。`ClashicLaunch` 也会初始化配置并监听本地端口，而不是无副作用的准备操作。

`research/probe` 的完整参考 N-API 桥仅做过交叉编译/链接，未在设备加载。实验 N-API 提供 `goRuntimeVersion`、`stopCheckedAsync`、`lifecycleEpochAsync` 和 `cancelLifecycleAsync`；`CoreStopNative.ets`、`CoreStop.ts` 和 `CoreLifecycleStop.ts` 提供未被真实引擎调用的停止适配边界。停止、取消和 epoch 获取均由 worker 调用，epoch 以十进制字符串保持 uint64 精度；epoch 快照可能过期，不能作为停止授权。取消请求合并为一个 Promise，受检停止必须等待其返回的 epoch。核心目前将状态 0 保留而不返回，因为真实静止尚未证明；应用适配器对包括意外 0 在内的所有状态都保持未确认，不允许销毁 TUN。同 epoch 重试等待同一任务，超时不会取消后台工作。N-API 排队与错误路径和状态适配有注入式主机测试，但尚无真实设备 ABI、内核加载、停止或 VPN 数据通路测试，不能据此打开门控。详见 `entry/src/main/cpp/INTEGRATION.md`。

`ClashicInspectProfile` 的可见主路径解析输入，并非启动代理；但本次未证明所有 Go 包初始化和三方依赖均无网络副作用。参考核心 `Clash.Meta/common/convert/converter.go` 的部分转换错误会记录原始输入行，分享链接可能含凭据；使用前必须移除或脱敏日志，并验证实际加载和调用行为。其 GPL-3.0 源码、来源及依赖审核记录见 `research/PORT-REPORT.md`。

官方资料：[VPN 开发指南](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides-V13/net-vpnextension-V13/)、[VPN API 参考](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-net-vpnextension/)。

