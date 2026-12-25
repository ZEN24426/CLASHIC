# CLASHIC ArkUI-X 适配问题与限制日志

> 记录 Step A（2026-12-25）期间在 Windows 本机环境探测、API 扫描及平台解耦中发现的真实限制，供后续交叉编译与社区反馈使用。

| 编号 | 类别 | 现象 / 限制 | 证据 / 影响 | 建议动作 |
|---|---|---|---|---|
| AX-001 | 工具链 | 本机未安装 ArkUI-X `ace` CLI 与 SDK | `ace` 不在 PATH，`ARKUIX_SDK_HOME` 未设；无法执行 `ace check` / `ace analysis` 或生成 ArkUI-X Android 工程骨架 | 仅在目标构建机按官方指引安装 `ace` 后补跑 `ace analysis`（本轮严格遵守只读探测红线，未下载安装） |
| AX-002 | 工具链 | 本机 Android SDK 缺少 NDK 与 Gradle | `D:\Android\Sdk` 含 `platforms/android-33` 与 `build-tools/30.0.3,33.0.0`，但无 `ndk/`；PATH 无 `gradle`；`ANDROID_HOME` 未设 | Step B 前在构建机补齐 Android NDK 与 Gradle 配置 |
| AX-003 | 仓颉交叉编译 | 本机仓颉 1.2.1 仅含 Windows 宿主目标库 | `C:\Program Files (x86)\Cangjie\runtime\lib\` 仅有 `windows_x86_64_cjnative`，缺少 `aarch64-linux-android` 与 `aarch64-linux-ohos` runtime | Android `libclashic_core.so` 交叉编译当前受阻；需获取官方/社区 Android ARM64 仓颉 runtime 或在 Linux 构建机完成验证 |
| AX-004 | 原生依赖 | `third_party/quictls/quic_tls_bridge.c` 缺乏参数化跨编脚本 | 仓内仅有 C 源码，无 Android NDK / OHOS 构建脚本（延续 `docs/mutsumi-ohos-gaps.md` N-1） | Step B 新增 `third_party/quictls/build.sh` 支持多 target 参数化编译 |
| AX-005 | API 差异 | OHOS `@kit.ArkData` 的 `StorageType.GSKV` 多进程共享语义 | `CoreSettingsPreferences.ets`、`ListenerConsentPreferences.ets`、`RegionPreferences.ets` 均强依赖 GSKV；Android 无内置等价物 | 已抽象至 `PlatformStorageHost.openKeyValueStore(name, shared)`；Android 侧需用 `DataStore` / ContentProvider / 进程内锁明确实现跨进程一致性 |
| AX-006 | API 差异 | `@kit.ArkUI` 的 `uiMaterial` 跨平台支持度存疑 | `pages/ClashicTheme.ets:1`、`pages/Index.ets:6` 直接引用 `uiMaterial`（可能属于 HarmonyOS 扩展视觉材质 API） | 在具备 `ace analysis` 环境后优先核查 `uiMaterial` 是否在 ArkUI-X 子集中；如不支持需在 `ClashicTheme.ets` 做降级回退 |
| AX-007 | 系统能力 | `VpnExtensionAbility` / `BackgroundTasksKit` / `NotificationKit` 无跨平台抽象 | `vpn/ClashicVpnAbility.ets`、`vpn/VpnKeepAlive.ets`、`vpn/SystemTunConnection.ets` 深度绑定 OHOS 扩展进程模型 | 通过 `platform/PlatformBridgeContract.ts` 定义统一消息协议，Android 侧由 `VpnService` + Foreground Service 承接 |
| AX-008 | NAPI 桥接 | `app/entry/src/main/cpp/` 直接链接 `libace_napi.z.so` | 13 处 ArkTS 文件直接依赖 `libclashic_core_info.so` / `libclashic_config_inspection.so` | 后续在 Android 侧为同一个 `@C` `Clashic*` ABI 补齐 JNI 封装层，并统一由 Platform Bridge 或条件桥入口暴露 |
| AX-009 | 内核可移植性 | `mutsumi` 内核无编译期平台维度 | `docs/mutsumi-ohos-gaps.md` §0 已证实 494 个 `.cj` 无 `#[Platform]` / `cfg(...)` | Android 与 OHOS 统一走 `embedMode = true` + 外部 `StartTunWithFd` 注入，避免触发 `iptables` / `/dev/net/tun` |
