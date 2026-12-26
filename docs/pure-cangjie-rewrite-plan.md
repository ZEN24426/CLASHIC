# CLASHIC 纯仓颉彻底重构蓝图（Phase 0 取证 + Phase 1 控制面架构）

> 分支：`feat/pure-cangjie`（基线 `backup/arkts-v131` @ `6c2b9ec`，严禁修改备份分支）
> 核验时间：2026-12-25
> 目标内核：`mutsumi v1.3.1`（直接面向内核，取消冗余 `config_inspection.c` 桥接）

---

## 1. Phase 0 真机取证与源码审计结论

### 1.1 真机 `hilog` 取证情况
- 设备连接：`D:\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe list targets` → `192.168.31.135:43397`（在线）。
- 日志缓存：`hdc shell "hilog -x | grep -iE 'clashic|mutsumi|VpnExtension|ScanKit|YAML|ClashicStart|ClashicControl|ClashicVpn'"` 命中 31 条（`22:58:29–22:58:33`），均为系统 `sceneboard` / `testTag` 退后台与销毁事件（`Ability onBackground`、`Ability onWindowStageDestroy`、`Ability onDestroy`、`AppLifeCycleManager: onProcessDied`），**无** `ClashicStart` / `ClashicControl` / `ClashicVpn` / `mutsumi` / `ScanKit` 报错行（此前复现日志已被环形缓存冲掉）。
- 补齐方式：对现有 `app/entry/src/main/ets/` 关键入口进行只读静态审计，定位到导致订阅打开/启动 VPN 失败及扫码解析 YAML 失败的确定性阻断链。

### 1.2 README 订阅导入与启动 VPN 失败的真实根因
全部集中在旧 Harbor 遗留约束：
1. **48 KiB 体积硬上限**：
   - `app/entry/src/main/ets/vault/VaultTransaction.ts:3`：`MAX_SAVED_PROFILE_BYTES = 48 * 1024`。
   - `app/entry/src/main/ets/subscription/SubscriptionDownloader.ts:76`：`maxLimit: MAX_SAVED_PROFILE_BYTES + 1`；`RemoteConfigImport.ts:83` 同理。
   - 真实机场 Clash YAML（通常 80 KiB–1 MiB）直接触发 `HTTP_FILE_SIZE_EXCEEDED (2300063)`、`HTTP_RECEIVE_WRITE_FAILED (2300023)` 或 `body.byteLength > 48 KiB` → 返回 `too-large`。
   - `Index.ets`（1238/1471/1656 行）、`ProfileRegionPolicy.ts:29`、`RestrictedStartWorkflow.ts:86`、`SelectorJournal.ts:11` 均写死了 `48 * 1024`。
2. **强制拒绝 HTTP 重定向**：
   - `SubscriptionDownloader.ts:78` 与 `ReadmeSubscriptionNetwork.ts:27` 强制 `maxRedirects: 0`、`usingProxy: false`，捕获 `HTTP_REDIRECT_BLOCKED (2300047)` 直接返回 `bad-response`，拒绝 `301/302/307/308` 跳转。
3. **运行中与异常态锁死配置切换**：
   - `Index.ets:1304-1310` 中 `connectionSettingsEditable()` 要求 `!this.vpnCanStop && !this.vpnStartInFlight && this.vpnPhase !== 'uncertain'`，导致 VPN 运行中或处于异常/不确定态时 `profileImportAvailable()` 为 `false`，用户无法导入、切换或修复配置。
4. **README 账号与旧 Vault 强耦合**：
   - `ClashicReadmeImport.ets` 登录成功后经 `Index.ets:335-336` 写入 `VaultTransaction(HarmonyVaultFiles('readme-accounts'), HuksCipher('readme'))`，受旧事务锁与状态门控制约。

### 1.3 二维码扫描解析 YAML 失败的真实根因
1. **`classifyImportText()` 过于狭窄**（`RemoteConfigImport.ts:57-62`）：
   - 仅接受 `http://` / `https://` URL，**完全拒绝** `clash://`、`clashmeta://`、`hy2://`、`hysteria2://`、`ss://`、`trojan://`、`vmess://`、`vless://` 与 Base64 载荷，直接返回 `'unsupported'`。
   - YAML 判定仅匹配 `startsWith('proxies:') || includes('\nproxies:') || includes('proxy-groups:')`，对带注释/前导配置项（如 `mixed-port:`）或仅含 `proxy-providers:` 的 YAML 容易误判。
2. **同样被 48 KiB 拦截**：
   - `Index.ets:1656-1659` 对扫码得到的 YAML 再次执行 `bytes.length > MAX_SAVED_PROFILE_BYTES` 直接拒存。
3. **错误码被吞掉**：
   - `scanConfigQr`（`RemoteConfigImport.ts:117-133`）调用 `@kit.ScanKit` 的 `scanBarcode.startScanForResult`，除 `1000500002`（用户取消）外全部吞掉为 `'unavailable'`，无法区分相机/权限/格式异常。
4. **冗余检查链路**：
   - 扫码内容仍需经 `config_inspection.c` C 桥（`Index.ets:1230`）与 `VaultTransaction`，与 `mutsumi` 真实解析器口径割裂。

---

## 2. 本机 DevEco Studio 26.0 纯仓颉鸿蒙能力探测实况

### 2.1 工具链与插件路径
| 组件 | 实测状态 | 真实路径 / 版本 |
| --- | --- | --- |
| DevEco Studio | 已安装 | `D:\DevEco Studio\build.txt` → `DS-261.23567.138.36.2600851`（26.0.0.851） |
| Cangjie Mgmt Plugin | 已内置 | `D:\DevEco Studio\plugins\harmony\lib\cangjie-mgmt-plugin-26.0.0.851.jar` |
| Hvigor 仓颉插件 | 已内置 | `D:\DevEco Studio\tools\hvigor\hvigor-ohos-plugin\node_modules\@ohos\cangjie-build-support`（含 `cangjie-hap-plugin.js` / `har` / `hsp`） |
| Cangjie HarmonyOS SDK | 已安装 | `C:\Users\Administrator\.cangjie-sdk\26.0\cangjie`（`oh-uni-package.json`: `apiVersion: 26`, `version: 26.0.1.130`, Release） |
| SDK 内置 `cjc` | 已安装 | `C:\Users\Administrator\.cangjie-sdk\26.0\cangjie\build-tools\bin\cjc.exe` → `Cangjie Compiler: 1.2.1 (cjnative)` |
| ArkUI 状态宏插件 | 已安装 | `C:\Users\Administrator\.cangjie-sdk\26.0\cangjie\api\macro\ohos\lib-macro_ohos.arkui.state_macro_manage.dll` |
| 目标平台库 | 已安装 | `C:\Users\Administrator\.cangjie-sdk\26.0\cangjie\api\modules\linux_ohos_aarch64_cjnative` 及 `api\lib\linux_ohos_aarch64_cjnative` |
| 独立仓颉工具链 | 已安装 | `C:\Program Files (x86)\Cangjie\bin\cjc.exe`（`1.2.1 (cjnative)`, `x86_64-w64-mingw32`） |

### 2.2 关键 HarmonyOS 仓颉原生绑定核查
核查范围：`C:\Users\Administrator\.cangjie-sdk\26.0\cangjie\api\modules\linux_ohos_aarch64_cjnative` 全量 `.cj.d` 声明文件。

| 能力 | 状态 | 实测声明模块 / 说明 |
| --- | --- | --- |
| 纯仓颉 ArkUI 声明式 UI | **原生可用** | `kit.ArkUI`、`ohos.arkui.*`、`ohos.arkui.component.*`、`ohos.arkui.state_management`、`ohos.arkui.state_macro_manage`、`ohos.arkui.ui_context` |
| `UIAbility` / `AbilityStage` | **原生可用** | `kit.AbilityKit`、`ohos.app.ability.ui_ability`、`ohos.app.ability.ability_stage`、`ohos.app.ability.common`、`ohos.ability_access_ctrl` |
| `VpnExtensionAbility` / `vpnExtension` | **缺失** | `kit.NetworkKit.cj.d` 仅导出 `ohos.net.*`、`ohos.net.connection.*`、`ohos.net.http.*`；全量 `.cj.d` 搜索 `vpn`/`Vpn`/`ExtensionAbility` 为 0 命中 |
| `http` / 网络请求 | **原生可用** | `ohos.net.http.cj.d`（`libohos.net.http.so`）、`ohos.net.connection.cj.d`；亦可用仓颉标准库网络或 `mutsumi` 内置客户端 |
| `ScanKit` / `scanBarcode` | **缺失** | 无 `kit.ScanKit.cj.d` 与 `ohos.scan*`；全量 `.cj.d` 搜索 `scanBarcode`/`ScanKit`/`barcode` 为 0 命中 |
| `fileIo` (`ohos.file.fs`) | **原生可用** | `kit.CoreFileKit`、`ohos.file.fs.cj.d`、`ohos.file.fileuri.cj.d` |
| `picker`（文件选择器 `DocumentViewPicker`） | **缺失** | 仅存在 ArkUI `date_picker`/`text_picker` 与图库 `ohos.file.photo_access_helper`，无 `ohos.file.picker` |
| `preferences` | **原生可用** | `kit.ArkData`、`ohos.data.preferences.cj.d` |
| `huks` | **原生可用** | `kit.UniversalKeystoreKit`、`ohos.security.huks.cj.d` |
| `hilog` | **原生可用** | `kit.PerformanceAnalysisKit`、`ohos.hilog.cj.d` |

### 2.3 最终架构落位建议：**路线 B（98% 纯仓颉 + 极薄 ArkTS 系统壳）**
因本机 Cangjie HarmonyOS SDK `26.0.1.130` 尚未提供 `VpnExtensionAbility`、`ScanKit`、`file.picker` 的原生绑定，**路线 A（100% 纯仓颉 HAP）不可直接落地**。

采用 **路线 B**：
- **纯仓颉（约 98%）**：全部 ArkUI 主界面、页面状态、`VpnSessionMachine`、`SubscriptionEngine`、`ImportPayloadParser`、`ProfileVault` 以及与 `mutsumi v1.3.1` 内核的直连控制面。
- **极薄 ArkTS 系统壳（约 2%，零业务逻辑）**：仅托管 SDK 缺失的 3 个系统能力入口，通过明确窄接口向仓颉层传递字节/字符串/fd/状态事件，严禁包含任何规则校验、体积限制、配置解析或状态机逻辑。

---

## 3. 彻底清除的 Harbor 旧债务与退场方式

| 旧债务 | 现有位置 | 退场方式 |
| --- | --- | --- |
| 48 KiB 体积硬上限 | `VaultTransaction.ts:3`、`SubscriptionDownloader.ts:76`、`RemoteConfigImport.ts:83`、`ProfileRegionPolicy.ts:29`、`RestrictedStartWorkflow.ts:86`、`SelectorJournal.ts:11`、`Index.ets` 多处 | **删除**；统一提升至 16 MiB（`16 * 1024 * 1024`）并交由 `mutsumi` 解析器做真实校验 |
| 拒绝 HTTP 重定向（`maxRedirects: 0`） | `SubscriptionDownloader.ts:78`、`ReadmeSubscriptionNetwork.ts:27`、`RemoteConfigImport.ts:87` | **删除**；新 `SubscriptionEngine` 允许最多 5 次 `301/302/307/308` 重定向 |
| 运行中/异常态锁死配置切换 | `Index.ets:1304-1310` `connectionSettingsEditable()` | **删除**；由 `VpnSessionMachine` 的 `SWITCHING` 状态原子接管，允许运行中切换并支持失败回滚 |
| 2313 行单体 `Index.ets` | `app/entry/src/main/ets/pages/Index.ets` | Phase 2–3 由纯仓颉 ArkUI 页面替换，切换验收后整文件退场 |
| 18 个冗余 C/NAPI 桥接文件 | `app/entry/src/main/cpp/*.c`（含 `config_inspection.c`） | 取消 `config_inspection.c` 与全部控制面 NAPI 桥；仅保留内核加载与 TUN fd 所需的最小 FFI |
| 狭窄扫码/导入文本判定 | `RemoteConfigImport.ts:57-62` `classifyImportText` | **删除**；由纯仓颉 `ImportPayloadParser` 统一处理全协议 URI、Base64 与明文 YAML |
| README 账号与旧 Vault 强耦合 | `ClashicReadmeImport.ets` + `VaultTransaction` | **重构**为无 Harbor 限制的 `ProfileVault`（纯仓颉本地配置仓） |

---

## 4. 新纯仓颉无 Harbor 控制面分层架构（Phase 1 核心建模）

所有业务模块**直接面向 `mutsumi v1.3.1`**，不再经由冗余的 `config_inspection` C 桥。

```text
┌────────────────────────────────────────────────────────────────┐
│                 纯仓颉 ArkUI 主界面（kit.ArkUI）                │
│         首页 / 配置与订阅 / 节点与策略组 / 日志与设置           │
└───────────────────────────────┬────────────────────────────────┘
                                │ 响应式状态绑定（state_macro_manage）
┌───────────────────────────────▼────────────────────────────────┐
│                   纯仓颉控制面核心（app-cj）                    │
│  ┌──────────────────┐  ┌──────────────────┐  ┌──────────────┐  │
│  │VpnSessionMachine │  │SubscriptionEngine│  │ ProfileVault │  │
│  │单真源状态机/看门狗│  │16MiB/5次重定向    │  │零Harbor阻断  │  │
│  └────────┬─────────┘  └────────┬─────────┘  └──────┬───────┘  │
│           │            ┌────────▼─────────┐         │          │
│           │            │ImportPayloadParser│        │          │
│           │            │URI/Base64/YAML   │         │          │
│           │            └──────────────────┘         │          │
└───────────┼─────────────────────────────────────────┼──────────┘
            │ 直接 FFI / 仓颉接口                      │
┌───────────▼─────────────────────────────────────────▼──────────┐
│                     mutsumi v1.3.1 内核                        │
│              真实 YAML 解析 / 校验 / 路由 / 热重载              │
└───────────┬────────────────────────────────────────────────────┘
            │ 极薄 ArkTS 系统壳（仅 3 个缺失绑定入口）
┌───────────▼────────────────────────────────────────────────────┐
│  ClashicVpnShell.ets │ QrScanBridge.ets │ FilePickerBridge.ets │
│ (VpnExtensionAbility)│ (@kit.ScanKit)   │ (DocumentViewPicker) │
└────────────────────────────────────────────────────────────────┘
```

### 4.1 `VpnSessionMachine`
- **单一真源状态枚举**：`IDLE`、`STARTING`、`RUNNING`、`SWITCHING`、`STOPPING`、`ERROR`。
- **强制启动看门狗与失败自动归位**：`STARTING` / `SWITCHING` / `STOPPING` 均绑定单调超时计时器；超时或内核返回错误时自动落入 `ERROR` 并记录可读错误码，**允许用户立即重试或切换配置，绝不反向锁死 UI**。
- **运行中直接切换配置（`RUNNING -> SWITCHING -> RUNNING`）**：
  - 优先调用 `mutsumi` 热重载接口；
  - 若热重载失败或当前内核不支持热重载特定字段，执行原子“停旧启新”；
  - 若新配置启动失败，**自动回滚至上一个可用配置并恢复运行**（或安全回到 `ERROR` 并保留旧配置为默认可用项）。

### 4.2 `SubscriptionEngine`
- **体积上限**：最高 `16 MiB`（`16 * 1024 * 1024` 字节），流式读取并保护内存峰值。
- **重定向策略**：最多跟随 `5` 次 `301 / 302 / 307 / 308` 重定向，并防范循环跳转。
- **请求头**：默认携带 Clash 标准 `User-Agent: clash.meta`（可配置回退），解析 `subscription-userinfo` 与 `Content-Disposition`。
- **原子更新与失败零覆盖**：下载到临时缓冲/临时文件 → 直接交给 `mutsumi` 真实解析器校验 → 校验通过后由 `ProfileVault` 原子切换活动指针；任一步失败均保留旧配置完整无损。

### 4.3 `ImportPayloadParser`
统一识别与规范化以下载荷（不再拒收主流分享协议）：
- 订阅/唤醒协议：`clash://`、`clashmeta://`、`http://`、`https://`
- 节点 URI 协议：`hy2://`、`hysteria2://`、`ss://`、`trojan://`、`vmess://`、`vless://`
- 编码载荷：Base64（标准/URL-safe/无 padding）自动解码后再分类
- 明文 YAML：允许前导注释、BOM、CRLF、`mixed-port:`、`proxy-providers:`、`proxies:`、`proxy-groups:`、`rules:` 等任意合法 Clash YAML 结构，最终合法性只以 `mutsumi` 解析器为准。

### 4.4 `ProfileVault`
- 纯仓颉本地配置仓，基于 `ohos.file.fs`（元数据可配合 `ohos.data.preferences`；如需加密凭证使用 `ohos.security.huks`）。
- **零 Harbor 规则阻断**：无 48 KiB 上限、无 `saveMayHaveCompleted` 死锁状态、无强制单槽覆盖风险。
- 原子写入协议：`write temp -> fsync -> atomic rename -> update active pointer`。

---

## 5. 基于探测结果的 UI 与 `VpnExtension` 接线方案

### 5.1 需要保留的极薄 ArkTS 系统壳（仅 3 个文件，不含业务逻辑）
1. `app/entry/src/main/ets/shell/ClashicVpnShell.ets`
   - 继承 `VpnExtensionAbility`，仅负责：接收系统 `onCreate` / `onDestroy`、`protect(fd)`、`createVpnConnection()` 建立 TUN 并获取 `tunFd`，通过窄接口把生命周期事件与 `tunFd` 交回仓颉/内核层。
2. `app/entry/src/main/ets/shell/QrScanBridge.ets`
   - 封装 `@kit.ScanKit` `scanBarcode.startScanForResult`，透传原始扫码文本与真实 `BusinessError.code` 给仓颉 `ImportPayloadParser`，不吞错误、不做 YAML 判定。
3. `app/entry/src/main/ets/shell/FilePickerBridge.ets`
   - 封装系统 `DocumentViewPicker` 返回文件 URI/字节流，不做任何 48 KiB 限制或内容校验。

### 5.2 纯仓颉新增/演进模块（`app-cj/src/cangjie/`）
- `control/vpn_session_machine.cj`（新增）：`IDLE/STARTING/RUNNING/SWITCHING/STOPPING/ERROR` 状态机、看门狗、运行中切换与回滚。
- `control/subscription_engine.cj`（新增）：16 MiB、最多 5 次重定向、标准 UA、原子更新、`mutsumi` 直连校验。
- `control/import_payload_parser.cj`（新增）：全协议 URI / Base64 / YAML 统一解析。
- `control/profile_vault.cj`（新增）：无 Harbor 阻断的本地原子配置仓。
- `ui/`（Phase 2 新增）：基于 `kit.ArkUI` 与 `ohos.arkui.state_macro_manage` 的声明式主界面。
- `kernel_api/`（演进）：收敛为直接面向 `mutsumi v1.3.1` 的唯一内核边界，彻底移除 `inspection_shape.cj` 对 `config_inspection.c` 的映射。

### 5.3 实施里程碑
- **Phase 0 & 1 蓝图（当前）**：备份分支、真机/源码取证、DevEco 26.0 SDK 实测、架构蓝图落盘。
- **Phase 1 代码实现**：在 `app-cj` 落地上述 4 个纯仓颉核心模块及单元测试，跑通 `cjpm test`（零 Harbor 债务）。
- **Phase 2 极薄壳 + 纯仓颉 UI**：接入 3 个 ArkTS 壳与纯仓颉 `kit.ArkUI` 页面，验证 Hvigor `cangjie-hap-plugin` 构建 HAP。
- **Phase 3 真机验收与旧代码退场**：在 HarmonyOS 真机验证 README 订阅、大体积/重定向订阅、扫码全协议导入、运行中切换与失败回滚，随后清除旧 `Index.ets` 与冗余 C 桥。

---

## 6. Phase 2 实施细则（仓颉 ↔ 3 个极薄 ArkTS 壳互调与构建配置实测）

基于对 `C:\Users\Administrator\.cangjie-sdk\26.0\cangjie` 与 `D:\DevEco Studio\tools\hvigor\hvigor-ohos-plugin\node_modules\@ohos\cangjie-build-support` 的只读核查结果。

### 6.1 仓颉 ↔ 极薄 ArkTS 壳互调方案（`ohos.ark_interop` + `ohos.ark_interop_macro`）

SDK 26.0.1.130 已原生内置：
- 模块声明：`api\modules\linux_ohos_aarch64_cjnative\ohos\ohos.ark_interop.cj.d`、`ohos.ark_interop_macro.cj.d`、`ohos.ark_interop_helper.cj.d`
- 动态库与 `.cjo`：`api\lib\linux_ohos_aarch64_cjnative\ohos\libohos.ark_interop.so`、`ohos.ark_interop.cjo`
- 编译宏：`api\macro\ohos\lib-macro_ohos.ark_interop_macro.dll`、`ohos.ark_interop_macro.cjo`

**实测核心 API 签名**：
1. **向 ArkTS 注册仓颉模块/回调**（`ohos.ark_interop.JSModule`）：
   ```cangjie
   public class JSModule {
       public static func registerModule(register: ModuleRegister): Unit
       public static func registerModule(name: String, register: ModuleRegister): Unit
       public static func registerClass(name: String, register: ClassRegister): Unit
       public static func registerFunc(name: String, register: FuncRegister): Unit
       public static func registerFunc(name: String, lambda: JSLambda): Unit
   }
   ```
   以及宏导出（`ohos.ark_interop_macro`）：
   ```cangjie
   public macro Interop(attrTokens: Tokens, input: Tokens): Tokens
   ```
2. **从仓颉调用 ArkTS 壳函数 / 接收异步结果**（`JSContext` / `JSFunction` / `JSPromise`）：
   ```cangjie
   public class JSContext {
       public func isInBindThread(): Bool
       public prop global: JSObject
       public prop env: JSEnv
       public func getNapiEnv(): napi_env
       public func newScope<T>(callback: () -> T): T
   }

   public class JSFunction <: JSHeapObject {
       public func call(thisArg!: JSValue = context.undefined().toJSValue()): JSValue
       public func call(arg: JSValue, thisArg!: JSValue = context.undefined().toJSValue()): JSValue
       public func call(args: Array<JSValue>, thisArg!: JSValue = context.undefined().toJSValue()): JSValue
   }

   public class JSObject <: JSObjectBase {}
   public class JSPromise <: JSHeapObject {}
   public class JSPromiseCapability {}
   public class JSArrayBuffer <: JSHeapObject {
       public prop byteLength: Int32
       public func readBytes(): Array<Byte>
       public func toUInt8Array(): Array<UInt8>
   }
   ```
3. **3 个极薄 ArkTS 壳接线模式**：
   - 在 ArkTS 入口（如 `EntryAbility` 或 shell 引导处）将 3 个壳方法（`startVpnExtension` / `stopVpnExtension` / `scanQrCode` / `pickConfigFile`）挂载到 `globalThis.__clashicShell` 或通过 `JSModule.registerFunc` 注册仓颉侧接收回调；
   - 仓颉控制面通过 `JSContext.global` 获取 `JSObject` 并用 `JSFunction.call(args: ...)` 触发 ArkTS 壳能力；
   - 壳层返回原始字符串、`ArrayBuffer`（可通过 `JSArrayBuffer.toUInt8Array()` 零拷贝/直读为仓颉字节数组）、`tunFd` 或真实 `BusinessError.code`，**零业务逻辑、零 48 KiB 截断、零错误吞噬**；
   - 涉及 `VpnExtensionAbility` 的生命周期事件与 `tunFd`，经 `JSModule.registerFunc` 反向回调到 `VpnSessionMachine.reconcile(...)` 与 `mutsumi` 内核；
   - 任何跨线程调用须先以 `context.isInBindThread()` 校验并在句柄域 `context.newScope { ... }` 内执行，避免 JS 引用泄漏与 `34300004` 线程错配异常。

### 6.2 `cangjie-hap-plugin` 与 `build-profile.json5` 配置要点

依据 `@ohos/cangjie-build-support/res/cangjie-schema-config.json` 与 `src/plugin/cangjie-plugin-factory.js`：

1. **环境变量激活开关**（CLI 构建 `hvigorw` 必须满足其一）：
   ```powershell
   $env:DEVECO_CANGJIE_PATH = "C:\Users\Administrator\.cangjie-sdk\26.0\cangjie"
   # 或显式设置：
   $env:DEVECO_CANGJIE_PLUGIN_ENABLED = "true"
   ```
   插件内部通过 `isCommandToolLines()` 检测 `DEVECO_CANGJIE_PATH\oh-uni-package.json` 存在即自动启用 `CangjieHapPlugin`。

2. **模块级 `build-profile.json5` 的 `cangjieOptions` 合法字段**（来自 `cangjie-schema-config.json`）：
   ```json5
   {
     "apiType": "stageMode",
     "buildOption": {
       "cangjieOptions": {
         "path": "./src/main/cangjie/cjpm.toml",
         "abiFilters": ["arm64-v8a"],
         "strictCheckDependencies": true,
         "arguments": ["--cfg", "ohos"],
         "collectSDKLibs": true,
         "checkDeviceTypes": true
       }
     }
   }
   ```
   其中 `abiFilters` 仅允许 `"arm64-v8a"` 与 `"x86_64"`；`path` 指向相对于该 `build-profile.json5` 的 `cjpm.toml`。

3. **链接 `control-cj` 与 `mutsumi v1.3.1` 的推荐方式**：
   - 在 OHOS HAP 模块的 `cjpm.toml` `[dependencies]` 中以路径依赖直接引入纯仓颉控制面：
     ```toml
     [dependencies]
     clashic_control = { path = "../../../../control-cj" }
     mutsumi = { path = "../../../../third_party/mutsumi" } # Phase 2 接入实际内核路径
     ```
   - 由于 `control-cj` 不硬依赖 OHOS 专属 API（网络/存储/VPN 驱动/校验器均经 `interface` 抽象），同一份控制面源码可同时在 Windows 宿主机跑 `cjpm test` 与在 `aarch64-linux-ohos` 目标编译打包进 HAP。

4. **模块 `hvigorfile.ts`**：
   - 保持标准 `hapTasks`（DevEco 的 `cangjie-hap-plugin` 由 `@ohos/hvigor-ohos-plugin` 内置的 `cangjie-plugin-factory` 在检测到 `cangjieOptions` 且环境变量启用时自动挂载 `SyncCangjieResource`、`GenerateCangjieInteropApi`、`GenerateApiDependencies` 任务）：
     ```ts
     import { hapTasks } from '@ohos/hvigor-ohos-plugin';
     export default { system: hapTasks, plugins: [] };
     ```
