# CLASHIC ArkUI-X 多平台适配蓝图（Step A）

> 基准分支：`feat/hap-build` @ `906f508`  
> 适配分支：`feat/arkui-x`  
> 环境取证日期：2026-12-25（Windows 本机只读探测）

---

## 1. 本机工具链现状

| 工具 / SDK | 状态 | 实测详情 |
|---|---|---|
| `ace` CLI（ArkUI-X） | **未安装** | PATH 中无 `ace`；`ARKUIX_SDK_HOME` 未设；常见安装目录（`C:\ArkUI-X`、`D:\ArkUI-X`、`~/.arkui-x`）均不存在 |
| DevEco Studio / OHOS SDK | **已安装** | `D:\DevEco Studio`；`DEVECO_SDK_HOME = D:\DevEco Studio\sdk`；含 `default/openharmony/{ets,js,native,previewer,toolchains}` 与 `default/hms` |
| Android SDK | **部分安装（缺 NDK）** | `D:\Android\Sdk`；含 `build-tools/30.0.3`、`build-tools/33.0.0`、`cmdline-tools/latest`、`platform-tools`、`platforms/android-33`；**未安装 NDK**，`ANDROID_HOME` / `ANDROID_SDK_ROOT` / `ANDROID_NDK_HOME` / `ANDROID_NDK_ROOT` 均未设 |
| Java | **已安装** | Oracle JDK `17.0.10`（`JAVA_HOME` 未设） |
| Gradle | **未安装** | PATH 中无 `gradle` |
| Cangjie（仓颉） | **仅宿主版** | `C:\Program Files (x86)\Cangjie`；`cjc` `1.2.1 (cjnative)`，Target: `x86_64-w64-mingw32`；`runtime/lib/` 仅含 `windows_x86_64_cjnative`，**无 `aarch64-linux-android` 与 `aarch64-linux-ohos` 目标库** |
| Node.js | **已安装** | `v24.16.0`（支持原生 TypeScript strip-types 运行单测） |

### 结论

- 本机已具备完整的 HarmonyOS `CompileArkTS` 验证条件（DevEco Studio + OpenHarmony SDK）。
- 本机**暂不具备** ArkUI-X 打包与 Android 原生交叉编译条件（缺 `ace` CLI、Android NDK、Gradle、以及仓颉 `aarch64-linux-android` runtime）。

---

## 2. `libclashic_core.so` 的 Android `arm64-v8a` 交叉编译可行性

### 当前 OHOS 构建链（参考 `native/cjpm.toml`、`app/entry/src/main/cpp/CMakeLists.txt`、`docs/mutsumi-ohos-gaps.md`）

1. `adapter/kernel.path` 单点指向冻结内核（`/home/zen/MiaoMeng/mutsumi`），`scripts/sync-deps.sh` 生成 9 个内核模块的 `path` 依赖。
2. `native/src/exports.cj` 通过仓颉 `@C` ABI 导出 `Clashic*` 符号，产出 `libclashic_core.so`。
3. `app/entry/src/main/cpp/CMakeLists.txt` 编译两个 NAPI 桥接库：
   - `libclashic_core_info.so`：直接链接 `libclashic_core.so` + `libace_napi.z.so` + `dl`；
   - `libclashic_config_inspection.so`：仅链接 `libace_napi.z.so` + `dl`，按需 `dlopen` `libclashic_core.so`。
4. 外部 C 依赖：`third_party/quictls/quic_tls_bridge.c`（产出 `libquictlsbridge.so`）与 OpenSSL 4（`libssl.so.4` / `libcrypto.so.4`）。

### Android `arm64-v8a` 真实阻塞点

| 阻塞项 | 严重度 | 说明 |
|---|---|---|
| 缺仓颉 Android `arm64-v8a` 工具链与 runtime | **硬阻塞** | 本机仓颉 1.2.1 仅含 `windows_x86_64_cjnative`；产出 Android `.so` 需要官方支持 `aarch64-linux-android` 的 `cjc` 与随包 runtime（`libcangjie-runtime.so`、`libcangjie-std-*.so` 等） |
| 缺 Android NDK（`clang` / `sysroot`） | **硬阻塞** | `D:\Android\Sdk` 无 `ndk/` 目录，无法交叉编译 `libquictlsbridge.so`、OpenSSL 4 与 JNI 桥 |
| `quic_tls_bridge.c` 跨编未脚本化 | 中 | 仓内仅有源文件（232 行），尚无 Android NDK / OHOS 参数化构建脚本（与 `docs/mutsumi-ohos-gaps.md` N-1 一致） |
| Linux 专属系统调用与路由面 | 中 | `mutsumi` 内核树无平台条件编译（`#[Platform]`），`iptables` / `auto-route` / `SO_MARK` / `/dev/net/tun` 在 Android 均须走 `VpnService` + `attachTunFd` 外部注入（与 OHOS 同口径） |
| NAPI 与 JNI 桥接差异 | 中 | OHOS 侧 `app/entry/src/main/cpp/core_*_napi.c` 依赖 `libace_napi.z.so`；Android 侧须改走 JNI（或 ArkUI-X Platform Bridge + JNI）调用同一个 `@C` `Clashic*` ABI |

### 可行路径建议

- **主路径**：待仓颉官方提供 `aarch64-linux-android` target runtime 或在 Linux 构建机补齐 Android NDK + OpenSSL Android 预编译库后，保持 `native/src/exports.cj` 的 `@C` `Clashic*` ABI 不变，仅替换外层胶水为 Android JNI + `VpnService`。
- **过渡路径（验证 UI/交互）**：在 Android `StageActivity` 宿主中挂载 ArkUI-X UI 层，通过 `platform/PlatformBridgeContract.ts`（`clashic.platform.bridge.v1`）对接宿主侧；未接通的 VPN / Core 能力严格抛出 `PlatformNotImplementedError`，绝不造假。

---

## 3. 全量非跨平台 API 缺口矩阵（`app/entry/src/main/ets/`，排除 `test/`）

共扫描到 **95 处** 直接依赖（14 个 `@kit.*` 模块 + 2 个 NAPI `.so` 模块）。

### 3.1 改造前分布总览

| 分类 | 模块 | 命中数 | ArkUI-X 跨平台状态 |
|---|---|---:|---|
| 系统 VPN 与 Extension | `@kit.NetworkKit` | 8 | `VpnExtensionAbility` / `vpnExtension` 独占 OHOS；`http` 需桥接或跨平台封装 |
| 系统 VPN 与 Extension | `@kit.BackgroundTasksKit` | 1 | OHOS 独占（Android 对应 Foreground Service） |
| 系统 VPN 与 Extension | `@kit.NotificationKit` | 1 | OHOS 独占（Android 对应 NotificationChannel） |
| 宿主与 Ability | `@kit.AbilityKit` | 21 | `UIAbility` / `common.Context` / `Want` 在 ArkUI-X 需通过宿主适配 |
| 存储与文件 | `@kit.CoreFileKit` | 7 | `DocumentViewPicker` / `BackupExtensionAbility` OHOS 独占；`fileIo` 需平台适配 |
| 存储与文件 | `@kit.ArkData` | 6 | `preferences`（尤其 `StorageType.GSKV`）需平台适配（Android 对应 SharedPreferences/DataStore） |
| 安全与加密 | `@kit.UniversalKeystoreKit` | 1 | HUKS OHOS 独占（Android 对应 AndroidKeyStore） |
| 安全与加密 | `@kit.CryptoArchitectureKit` | 4 | 需确认 ArkUI-X 子集支持度或下沉宿主桥 |
| UI 与窗口 | `@kit.ArkUI` | 3 | `uiMaterial` / `window` 存在子集差异，需按 ArkUI-X 版本实测 |
| 基础与工具 | `@kit.ArkTS` | 13 | `util` / `url` 多数可用，仍需 `ace analysis` 实测确认 |
| 基础与工具 | `@kit.BasicServicesKit` | 9 | `BusinessError` 等基础类型，需核对子集 |
| 日志 / 扫描 / 资源 | `@kit.PerformanceAnalysisKit` | 6 | `hilog` 需封装（Android 对应 `android.util.Log`） |
| 日志 / 扫描 / 资源 | `@kit.LocalizationKit` | 1 | `resourceManager` 需核对 ArkUI-X 支持度 |
| 日志 / 扫描 / 资源 | `@kit.ScanKit` | 1 | 扫码能力 OHOS 独占（Android 需 MLKit/ZXing 桥接） |
| 原生桥接（NAPI） | `libclashic_core_info.so` | 8 | OHOS NAPI，Android 须替换为 JNI / Platform Bridge |
| 原生桥接（NAPI） | `libclashic_config_inspection.so` | 5 | OHOS NAPI，Android 须替换为 JNI / Platform Bridge |

### 3.2 关键文件:行号清单（改造前基线）

#### 系统 VPN 与 Extension
- `vpn/ClashicVpnAbility.ets:1,2,3`（`VpnExtensionAbility`、`Want`、`hilog`）
- `vpn/SystemTunConnection.ets:1,2`（`common`、`vpnExtension`）
- `vpn/HarmonyVpnConfig.ets:1`（`vpnExtension`）
- `vpn/VpnKeepAlive.ets:15,16,17,18,19`（`wantAgent`、`backgroundTaskManager`、`notificationManager`、`hilog`）
- `vpn/VpnControlClientNative.ets:1,2,3,4`（`common`、`util`、`connection`/`vpnExtension`、`hilog`）

#### 存储、文件与 Preferences
- `pages/Index.ets:8`（`@kit.CoreFileKit`：`DocumentViewPicker` + `fs.open`）→ **本轮已收敛至 `platform/ohos/OhosFilePickerAdapter.ets`**
- `subscription/CoreSettingsPreferences.ets:2`（`@kit.ArkData`：`preferences` GSKV）→ **本轮已收敛至 `platform/ohos/OhosStorageAdapter.ets`**
- `subscription/ListenerConsentPreferences.ets:2`（`@kit.ArkData`：`preferences` GSKV）→ **本轮已收敛至 `platform/ohos/OhosStorageAdapter.ets`**
- `subscription/RegionPreferences.ets:1,2`（`@kit.AbilityKit`、`@kit.ArkData`）
- `subscription/ProfileRegistry.ts:1,2,3,4`（`@kit.AbilityKit`、`@kit.ArkData`、`@kit.CoreFileKit`、`@kit.BasicServicesKit`）
- `vault/AppVaultLock.ets:1,2,3`（`@kit.CoreFileKit`、`@kit.BasicServicesKit`、`libclashic_config_inspection.so`）
- `vault/HarmonyVaultFiles.ets:1,2,3,4`（`@kit.CoreFileKit`、`@kit.BasicServicesKit`、`@kit.CryptoArchitectureKit`、`libclashic_config_inspection.so`）
- `vault/HuksCipher.ets:1,2`（`@kit.UniversalKeystoreKit`、`@kit.CryptoArchitectureKit`）
- `runtime/HarmonyGeoStorage.ets:1,2`（`@kit.CoreFileKit`、`@kit.NetworkKit`）
- `runtime/HarmonyLocalGeoAdapter.ets:1,2`（`@kit.CoreFileKit`、`@kit.CryptoArchitectureKit`）
- `entrybackupability/EntryBackupAbility.ets:16,17`（`@kit.PerformanceAnalysisKit`、`@kit.CoreFileKit`）

#### UI 与路由/弹窗
- `entryability/EntryAbility.ets:16,17,18`（`UIAbility`、`hilog`、`window`）
- `pages/ClashicTheme.ets:1`（`uiMaterial`）
- `pages/Index.ets:5,6,7`（`common`、`uiMaterial`、`util`）
- `pages/UrlProbe.ets:1`（`url`）
- 注：`pages/ClashicConfig.ets`、`pages/ClashicNodes.ets`、`pages/ClashicSettings.ets`、`pages/ClashicReadmeImport.ets` **已零 `@kit.*` 依赖**，天然适合跨平台复用。

#### 原生桥接（NAPI ↔ ArkUI-X Platform Bridge）
- `libclashic_core_info.so`（8 处）：
  - `core/CoreBuildInfo.ets:1`
  - `runtime/CoreDisabledNodesNative.ets:2`
  - `runtime/CoreHealthNative.ets:1`
  - `runtime/CoreNodeRuntimeNative.ets:2`
  - `runtime/RestrictedSessionFactory.ets:1`
  - `runtime/RestrictedStartAdapters.ets:1`
  - `vpn/CorePacketEngineNative.ets:2`
  - `vpn/CoreStopNative.ets:1`
- `libclashic_config_inspection.so`（5 处）：
  - `pages/Index.ets:9`
  - `runtime/RestrictedSessionEntrypoint.ets:9`
  - `subscription/ProfileManager.ts:1`
  - `vault/AppVaultLock.ets:3`
  - `vault/HarmonyVaultFiles.ets:4`

---

## 4. 本轮已落地的 `platform/` 抽象层

目录：`app/entry/src/main/ets/platform/`

- `PlatformRuntime.ts`：平台无关接口契约（`PlatformId`、`PlatformCapabilities`、`PlatformHostPaths`、`PlatformNotImplementedError`、`PlatformRuntime` 及全局注册/获取器）。
- `PlatformStorageAdapter.ts`：通用 KV 存储接口与单键后端适配器。
- `PlatformFilePickerAdapter.ts`：通用文档选择器接口。
- `PlatformVpnAdapter.ts`：通用 VPN 隧道配置、状态与回执接口。
- `PlatformBridgeContract.ts`：ArkUI-X Platform Bridge 协议定义（通道名 `clashic.platform.bridge.v1`，覆盖 `host.*`、`vpn.*`、`storage.*`、`picker.*`、`core.*` 方法名与信封结构）。
- `ohos/OhosStorageAdapter.ets`：鸿蒙 `@kit.ArkData` `preferences`（含 GSKV）封装。
- `ohos/OhosFilePickerAdapter.ets`：鸿蒙 `@kit.CoreFileKit` `DocumentViewPicker` + `fs` 封装。
- `ohos/OhosVpnAdapter.ets`：鸿蒙 VPN 控制适配器（透传既有 `VpnControlClient`，不破坏安全门禁）。
- `ohos/OhosRuntime.ets`：鸿蒙 `PlatformRuntime` 汇总实现与 `installOhosPlatformRuntime()`。
- `android/AndroidPlatformAdapters.ts`：诚实 Android 骨架，所有未接通方法显式抛出 `PlatformNotImplementedError` 并附带对应桥方法名。

---

## 5. Step B 路线图（接入 Android `VpnService` 宿主）

1. **补齐工具链**：在构建机安装 ArkUI-X SDK（`ace` CLI）、Android NDK、Gradle，并确认仓颉 `aarch64-linux-android` target runtime 可用性。
2. **产出 Android 原生库**：编写参数化 `third_party/quictls/build.sh`（支持 OHOS 与 Android NDK）；交叉编译 OpenSSL 4 与 `libclashic_core.so`（`arm64-v8a`）。
3. **实现 Android `StageActivity` 宿主**：
   - 注册 `ClashicBridgePlugin` 处理 `clashic.platform.bridge.v1` 消息；
   - 实现 `ClashicVpnService`（继承 `android.net.VpnService`），完成 `prepare` / `Builder.establish()` 获取 TUN fd / `protect(socket)` / `stopSelf()`；
   - 使用 Android `SharedPreferences` / `DataStore` 与 `ACTION_OPEN_DOCUMENT` 对接 `storage.*` 与 `picker.*`。
4. **继续收敛剩余直连模块**：按第 3 节清单将 `RegionPreferences.ets`、`ProfileRegistry.ts`、`VpnKeepAlive.ets`、`HuksCipher.ets` 以及 `Core*Native.ets` 逐步迁入 `platform/`。
5. **实机验证与兼容性扫描**：安装 `ace` 后运行 `ace analysis`，修复所有跨平台子集告警，在 Android `arm64-v8a` 真机完成 TUN 建链与流量回归。
