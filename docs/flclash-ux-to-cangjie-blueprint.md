# FlClash 交互流 → CLASHIC（ArkTS UI + 仓颉控制面）重构映射蓝图

> 分支：`feat/arkts-ui-cj-core`（UI 基线 `backup/arkts-v131` @ `6c2b9ec`）
> 控制面资产：从 `feat/pure-cangjie`（`2507609`）仅迁入 `control-cj/` 与 `docs/pure-cangjie-rewrite-plan.md`（彻底弃用 `app-cj/` 双标签简化壳）
> 外部只读参照：`D:\dev\_ref\FlClash`（`https://github.com/concord-net/FlClash.git`，`--depth 1`，严禁入仓）
> 内核底座：`mutsumi v1.3.1`（`app/entry/libs/arm64-v8a/` 25 个 `.so` 预编译库，保持 gitignored）
> 本轮范围：**只建基线与架构蓝图，暂不修改 `app/` 业务代码**

---

## 0. FlClash 4 大核心业务流只读拆解摘要

### ① VPN 申请与内核启动时序（为什么体感快、不会假运行态锁死）
核心文件：
- `android/app/src/main/kotlin/com/follow/clash/ServiceStateMachine.kt`
- `android/app/src/main/kotlin/com/follow/clash/plugins/VpnConsent.kt`
- `android/app/src/main/kotlin/com/follow/clash/ServiceRunner.kt`
- `android/app/src/main/kotlin/com/follow/clash/ServiceController.kt`
- `android/service/src/main/java/com/follow/clash/service/VpnService.kt`
- `android/service/src/main/java/com/follow/clash/service/ManagedRuns.kt`

精确时序：
1. **先抢意图令牌，再异步申请权限**：`ServiceStateMachine.ordinary()` 在 `startPreparationLock.withLock` 下先执行 `requestNotificationPermission` → `requestLocalNetworkPermission` → `prepareVpn(request, ServiceMode.of(options))`；权限弹窗期间 `VpnConsent.request()` 返回 `VpnPreparation.Shown`，并在新请求到达时通过 `pendingConsent?.withdraw()` 撤销旧等待，**绝不卡死主线程或按钮**。
2. **授权后先绑定服务并建立 TUN，再把 `fd` 交给内核**：
   - `ServiceRunner.start()` → `bindFor(mode)`（`ManagedServiceBinding.service()` 带 `CONNECTION_TIMEOUT_MILLIS = 5_000L` 超时）→ `service.start(run, options, wanted)`；
   - `ManagedRuns.start()` 先 `resources.startModules()`，再调用 `VpnService.openTunnel(options)`（`Builder().establish()?.detachFd()`）；
   - `VpnService.openTunnel` 返回 `Tunnel` 对象后，在 `synchronized(lock)` 内二次校验 `current.get() === run && admitted()`：**若中途被取消，立刻 `tunnel.discard()` 关闭 fd**；否则才调用 `tunnel.attach()` → `Core.startTun(fd, protect = this@VpnService::protect, ...)`；
   - 随后 `ServiceRunner.start()` 调用 `system.startListener().getOrThrow()` 并执行 `commit(run)`。
3. **派生状态（Single Source of Truth）+ 失败/吊销/断连即时回滚**：
   - `ServiceStateMachine.publish()` 注释明确：**没有任何步骤直接赋值 `runState`**，而是由 `arbiter.current()`（最新意图）、`transition`（当前过渡态）与 `liveRuntime()`（真实持有 run 的底层服务）实时派生出 `RunState`（`STARTED / STARTING / STOPPING / STOPPED`）与 `TileState`。
   - 启动失败：`ServiceRunner.start()` 在 `onFailure` 中立刻 `service::stop` + `release()`（调用 `system.stopListener()` 并置空 `bound`），`ServiceStateMachine.abandon()` 调用 `settleStopped(request)` + `reconcileStopped()` 并透传 `ServiceFailure`（`VpnPermission / Start / Tun`）。
   - 系统吊销 / 绑定丢失：`VpnService.onRevoke()` 调 `runs.end()` + `stopSelf()` + 广播 `VPN_REVOKED`；`ServiceStateMachine.handleBindingLost()` 在返回前先清 `runtime = null` 并 `settleStopped`，再异步 `release()`。

### ② 运行中无锁切配与热应用
核心文件：
- `lib/manager/core_manager.dart`
- `lib/providers/actions/setup.dart`
- `lib/providers/actions/setup_apply.dart`
- `lib/manager/vpn_manager.dart`

关键机制：
1. **不锁 UI 的串行队列**：`SetupAction._setupScheduler = SerialTaskScheduler()` 负责排队配置构建与下发，UI 始终可点击切换 Profile、编辑设置；切换 Profile 时 `CoreManager.initState()` 监听 `currentProfileIdProvider` 后在 `runAfterFrame` 触发 `fullSetup()`（先取消进行中的测速 `cancelDelayTests()`、清空旧延迟与日志/连接表，再 `applyProfile(force: true)`）。
2. **自适应防抖（Adaptive Debounce）**：`SetupAction.applyProfileDebounce()` 按上一次推送耗时 `lastPushDuration` 动态夹逼防抖窗口：`minApplyDebounce = 2s`、`maxApplyDebounce = 10s`；`_pendingForceApply |= force` 确保连续修改不丢失强制重载标记。
3. **跳过无变化重载 + 失败保留意图不静默回退**：
   - `SetupConfigApplier.apply()` 先 `canSkipApply(globalState.appliedConfig, key)`，无变化则仅 `patchHostSettings`；
   - `_pushToCore()` 遇 `CoreMethodException(kind == 'rejected')` 时：若核心返回 `fellBack: true` 则记录 `AppliedFallback()`；否则调用 `keep()` 恢复旧运行记录并抛 `MessageException(error.rejection)`。
   - 注释明确强调：**被拒绝的 Profile 故意保持选中状态**，避免静默跳回上一个配置导致用户以为“切换没生效”。
4. **需要重建 TUN 时仅弹警告横幅，不锁死操作**：`VpnManager` 对比 `requested` 与 `running` 的 `vpnOptions.effective`，不一致时弹 `BannerLevel.warning`，由用户点击后走 `setupActionProvider.notifier.restartVpn(target)`。

### ③ 订阅导入、刷新与配置卡片状态模型
核心文件：
- `lib/models/profile.dart`
- `lib/providers/actions/profiles.dart`
- `lib/common/request.dart`

关键机制：
1. **统一入口与校验**：URL / `addProfileFromLink()`（识别 `link.isShareLink` 与订阅 URL）/ `addProfileFormQrCode()` / `addProfileFormFile()` 均收敛到 `validateProfile(path, ageSecretKey)`（先处理 age 解密 → `previewProfile` 校验 → 失败时尝试 `convertSubscription` 转为 `proxies:` YAML 再二次校验）。
2. **大体积与重定向**：`Request._download()` 使用 `Dio` 默认跟随重定向 + `maxSubscriptionDownloadBytes` 进度实时取消 + `downloadTimeoutDuration` 超时取消；`Profile._update()` 对响应字节执行 `decompressUnlabeled()` 解压。
3. **`subscription-userinfo` 与卡片元信息**：`SubscriptionInfo.formHString()` 按 `;` 与 `=` 大小写无关解析 `upload / download / total / expire`（兼容整数与浮点数截断），并提供 `usage`（`0.0..1.0` 进度条）与 `expireDate`。
4. **原子写入、防竞态、失败零覆盖**：
   - `Profile._saveFile()` 遵循 `写临时文件 coreTempFilePath → validate() → accept?.call() 二次校验未过期/未被删除或改 URL → copy 覆盖正式文件 → finally 删除临时文件`。
   - `ProfilesAction._refresh()` 用 `updatingKeysProvider`（按 `profile_$id` 分配 operation 令牌）驱动卡片 loading；任一步失败都不覆盖旧文件，仅通过 `dialogs.showFailures(failures)` 汇总失败列表。

### ④ 代理组、节点切换与延迟测速交互
核心文件：
- `lib/providers/actions/proxies.dart`

关键机制：
1. **流式增量更新 + 后台 worker 串行构建**：`ProxiesAction._watchGroups()` 订阅 `_core.api.watchProxies()`，更新喂给 `proxyWorkerProvider`，由 `_groupBuild` / `_nextGroupBuild` 合并连续重建（最多保留 1 个待执行 build），避免大图谱频繁重构卡顿 UI。
2. **乐观选中 + 防抖 + 失败回滚**：`changeProxyDebounce()` 先记录 `_pendingSelectedRollback.putIfAbsent(groupName, ...)` 并立即更新 UI 的 `selectedMap`，防抖后调 `_core.api.selectProxy(groupName, proxyName)`；失败立即回滚 `selectedMap` 并弹错误横幅，成功且 `changed == true` 后按设置 `closeConnections()` 或 `resetNetwork()`。
3. **单节点插队 + 全组并发池 + 去重取消**：
   - `proxyDelayTest()` 设 `queued: false` 直接发探针，不排在全组测速后面；
   - `delayTest()` / `delayTestGroups()` 使用 `_DelayWindow` 内的 `TaskPool(maxConcurrentDelayTests)` 控制并发，`probes` Map 按 `delayTestKey(testUrl, proxyName)` 去重，切配置或断连时 `cancelDelayTests()` 立即触发 `window.cancelled.complete()` 取消所有在途探针。

---

## 1. UI 保留清单 vs Harbor 债务清除清单

### 1.1 必须完整保留的 ArkTS UI 与视觉组件（`app/entry/src/main/ets/`）
以 `backup/arkts-v131`（`6c2b9ec`）恢复的 `app/` 为唯一 UI 基线：

| 文件 | 保留原因 / 职责 |
| --- | --- |
| `pages/Index.ets` | 主框架布局、多 Tab 导航、连接控制视觉区（**保留 UI 布局与交互组件**；Phase B 仅替换其内部状态机/导入/48 KiB 判定等业务调用） |
| `pages/ClashicTheme.ets` | 全局视觉令牌、配色、圆角、排版系统 |
| `pages/ClashicConfig.ets` | 配置列表与卡片视觉展示、导入入口交互 |
| `pages/ClashicNodes.ets` | 代理组切换、节点卡片与延迟显示 UI |
| `pages/ClashicReadmeImport.ets` | README 订阅登录表单与引导 UI（保留交互体验，后端改接 `ReadmeSubscriptionService`） |
| `pages/ClashicSettings.ets` | 设置页视觉布局 |
| `pages/UrlProbe.ets` | URL 探测/测速交互页面 |
| `vpn/ClashicVpnAbility.ets` | 系统 `VpnExtensionAbility` 宿主页（DevEco Cangjie SDK 26.0 无 `VpnExtension` 原生绑定，必须保留极薄壳） |
| `entryability/EntryAbility.ets`、`entrybackupability/EntryBackupAbility.ets` | HarmonyOS 生命周期入口壳 |
| `platform/ohos/OhosFilePickerAdapter.ets` | 系统 `DocumentViewPicker` 壳（SDK 无 `ohos.file.picker` 绑定） |

### 1.2 必须摘除的 Harbor 旧债务清单（已逐行核实）

| 债务类型 | 精确位置（当前分支实测） | 替换 / 清除动作 |
| --- | --- | --- |
| **48 KiB 体积硬上限（全仓多处）** | 1. `vault/VaultTransaction.ts:3` (`MAX_SAVED_PROFILE_BYTES = 48 * 1024`)<br>2. `vault/HuksCipher.ets:7` (`MAX_PLAINTEXT = 48 * 1024 + 4`)<br>3. `subscription/SubscriptionDownloader.ts:78,91`<br>4. `subscription/RemoteConfigImport.ts:83,100`<br>5. `runtime/ProfileRegionPolicy.ts:29`<br>6. `runtime/RestrictedStartWorkflow.ts:86`<br>7. `runtime/SelectorJournal.ts:11`<br>8. `subscription/SavedProfileInspection.ts:38`<br>9. 间接引用：`pages/Index.ets:612,1238,1471,1656`、`subscription/CoreSettingsPreferences.ets:59`、`subscription/ProfileManager.ts:53,114`、`subscription/ProfileRegistry.ts:123,192,231`、`vault/ConfigSaveWorkflow.ts:49` | 全部摘除；统一由 `control-cj` 的 `SubscriptionEngine` / `ProfileVault` 以 **16 MiB（`16 * 1024 * 1024`）** 管理，真实合法性交给 `mutsumi v1.3.1` 解析器 |
| **`maxRedirects: 0` 拒绝重定向** | `subscription/SubscriptionDownloader.ts:80`（及 `ReadmeSubscriptionNetwork.ts` 同类策略） | 改由 `control-cj` `SubscriptionEngine` 跟随最多 **5 次 `301/302/307/308`**（含相对 URL 解析与循环检测） |
| **`connectionSettingsEditable()` 反向锁死** | `pages/Index.ets:1304-1310`（调用点：`240,716,1203,1310,1344,1914,2204`） | 废除锁死判定；改由 `VpnSessionMachine.canEditOrImportProfile()` / `canSwitchProfile()`（恒返回 `true`）接管 |
| **旧 `VaultTransaction` 耦合** | `vault/VaultTransaction.ts`、`vault/ConfigSaveWorkflow.ts`、`vault/VaultRecoveryWorkflow.ts`、`pages/Index.ets` 中 README 账号与配置保存链路 | 改接 `control-cj` `ProfileVault`（临时文件 + `flush` + 原子 `rename`） |
| **冗余 `config_inspection.c` 与 18 个 C 桥** | `app/entry/src/main/cpp/config_inspection.c` 及 `core_*_napi.c` 等控制面胶水 | Phase B/C 分批下线；仅保留 `mutsumi v1.3.1` 核心运行时与 TUN fd 所需的最小桥接 |
| **`ScanKit` 错误码吞错与狭窄判定** | `subscription/RemoteConfigImport.ts:124`（`scanBarcode.startScanForResult` 吞掉非取消错误）及旧 `classifyImportText` | 仅透传原始扫码文本与真实 `BusinessError.code` 给 `control-cj` `ImportPayloadParser`（5 层路由：`clash://` / HTTP(S) / 6 类节点 URI / Base64 / 宽松 YAML） |

---

## 2. 微内核架构升级设计（比 FlClash 更稳）

借鉴 FlClash 的 **“派生状态 + 先拿 VPN/TUN 再拉核 + 失败立即回收”** 经验，将现有 `control-cj/src/vpn_session_machine.cj` 的 6 态（`Idle / Starting / Running / Switching / Stopping / Error`）细化为可观测子阶段：

```text
Idle
 │ 用户点击连接（先抢 Intent 生成序号）
 ▼
PreparingVpn      ── 申请系统 VPN 授权 & 拉起 ClashicVpnAbility（绝不阻塞 UI 线程）
 │ 授权成功并拿到 tunFd（失败/取消 → 清理并回 Error，透传可读原文）
 ▼
TunReady          ── 二次校验 Intent 仍最新（若已取消则立即 close(tunFd) 退回 Idle）
 │ 调用 mutsumi v1.3.1 protect(fd) + startTun(fd) + 启动监听
 ▼
CoreStarting      ── 挂载单调超时看门狗（默认 10s，可配置）
 │ 内核就绪并提交 commit(run)
 ▼
Running ◄───────────────────────────────────────────┐
 │                                                  │
 ├── 运行中切配 / 刷新订阅 / 修改参数（永不锁死 UI）   │
 ▼                                                  │
Switching ── 优先 hot reload；失败则原子 stop-old → start-new
 │            • 新配置成功 ──────────────────────────┘
 │            • 新配置失败 → 自动回滚旧配置恢复 Running（记录 lastError 说明已回滚）
 │            • 若回滚也失败 → 自动拆 TUN、进 Error，保留旧配置可一键重试
 │
 ▼ 用户停止 / 系统 onRevoke / 进程重连对账
Stopping ── 停监听 → detach/stopTun → 关闭 tunFd → 退回 Idle
```

### 4 条严格不变量
1. **永不出现“假运行态锁死”**：`state` 只在底层真实结果（授权/建 TUN/拉核/吊销/看门狗）确认后派生推进；任何阶段超时或异常都强制回收 `tunFd` 并落入 `Error`（或 `Idle`），保留 `ControlError(code, message, detail)` 原文给 UI 展示。
2. **切配恒可用（Zero Reverse Locking）**：无论处于 `Idle`、`PreparingVpn`、`Running`、`Switching` 还是 `Error`，`canEditOrImportProfile()` 与 `canSwitchProfile()` 恒为 `true`。
3. **单调意图令牌防并发竞态**：快速连续点击连接/断开/切配时，以递增 `intentSeq` 判定归属；过期回调一律直接 `discard(tunFd)` 或丢弃结果。
4. **失败零覆盖（Zero Overwrite）**：订阅刷新、扫码导入、文件导入在未通过 `SubscriptionEngine` 与 `mutsumi` 真实校验前，绝不覆盖 `ProfileVault` 中已有可用配置。

---

## 3. ArkTS UI ↔ 仓颉（`control-cj` + `mutsumi v1.3.1`）最优桥接方案

基于 `docs/pure-cangjie-rewrite-plan.md` 第 2 节与第 6 节的 DevEco Studio 26.0.1.130 实测结论，对比三种接入方式：

| 方案 | 零破坏原 ArkTS UI | 维护成本 | 构建链成熟度 | 结论 |
| --- | --- | --- | --- | --- |
| A. 整包改纯仓颉 ArkUI（`app-cj`） | 否（需重写全部好 UI） | 高 | `VpnExtension`/`ScanKit`/`picker` 仍缺绑定 | **否决** |
| B. 独立 C 进程 / Socket IPC | 是 | 高（需维护双进程与序列化协议） | 中 | 不推荐 |
| **C. 在现有 `app/entry` 启用 `cangjieOptions` + `ohos.ark_interop` 导出窄控制面** | **是（100% 保留原有 `.ets` 页面）** | **低（一份 `control-cj` 同时跑宿主 `cjpm test` 与 OHOS arm64）** | **高（DevEco 26.0 内置 `cangjie-hap-plugin`）** | **选定** |

### 3.1 工程接线方式
1. 在 `app/entry/build-profile.json5` 的 `buildOption` 增配 `cangjieOptions`：
   - `path: "./src/main/cangjie/cjpm.toml"`、`abiFilters: ["arm64-v8a"]`、`arguments: ["--cfg", "ohos"]`、`collectSDKLibs: true`。
2. `app/entry/src/main/cangjie/` 仅放极薄互操作门面（`bridge_entry.cj`、`ohos_http_transport.cj`、`ohos_vpn_adapter.cj`），通过路径依赖直接引入仓根 `control-cj`（无 OHOS 强依赖，Windows 上继续保持 `cjpm test` 全绿）与 `mutsumi v1.3.1` 内核 FFI。
3. 通过 `ohos.ark_interop.JSModule.registerModule("clashicControl", ...)` 向现有 ArkTS 页面导出单一对象，所有跨线程回调遵守 `context.isInBindThread()` + `context.newScope { ... }`。
4. 构建时设置 `$env:DEVECO_CANGJIE_PATH = "C:\Users\Administrator\.cangjie-sdk\26.0\cangjie"`，继续复用 `D:\DevEco Studio\tools\hvigor\bin\hvigorw.bat assembleHap --no-daemon`。

### 3.2 精确接口契约清单（ArkTS UI → `clashicControl`）

| 业务域 | 导出函数签名（TS/ArkTS 视角） | 对应 `control-cj` / 内核实现 |
| --- | --- | --- |
| **VPN 启停与对账** | `startVpn(profileId: string): Promise<VpnStateSnapshot>`<br>`stopVpn(): Promise<VpnStateSnapshot>`<br>`onTunReady(tunFd: number, intentSeq: number): void`<br>`onVpnRevoked(intentSeq: number): void`<br>`reconcileVpnState(): VpnStateSnapshot`<br>`getVpnSnapshot(): VpnStateSnapshot` | `VpnSessionMachine`（细化子阶段 + 看门狗 + 失败拆 TUN + 回滚 + `reconcile`） |
| **无锁切配** | `switchProfile(targetId: string): Promise<VpnStateSnapshot>`<br>`listProfiles(): ProfileCardDTO[]`<br>`deleteProfile(id: string): ControlResult` | `VpnSessionMachine.switchProfile()` + `ProfileVault` |
| **README 订阅登录/刷新** | `readmeLoginAndImport(origin: string, email: string, password: string, name: string): Promise<ImportResultDTO>`<br>`refreshProfile(profileId: string): Promise<ImportResultDTO>` | `ReadmeSubscriptionService` + `SubscriptionEngine`（16 MiB / 5 跳重定向 / `subscription-userinfo` 解析 / 失败零覆盖） |
| **5 类扫码/文本/文件导入** | `parseAndImportPayload(rawText: string, name?: string): Promise<ImportResultDTO>`<br>`importRawFileBytes(bytes: ArrayBuffer, name: string): Promise<ImportResultDTO>` | `ImportPayloadParser.parse()`（1. `clash://`/`clashmeta://` 2. HTTP(S) 3. 6 类节点 URI 4. Base64 5. 宽松 YAML）→ `SubscriptionEngine` / `ProfileVault` |
| **节点读取/测速/切换** | `getProxyGroups(): Promise<ProxyGroupDTO[]>`<br>`selectProxy(group: string, proxy: string): Promise<SelectResultDTO>`<br>`testProxyDelay(proxy: string, testUrl?: string, timeoutMs?: number): Promise<DelayResultDTO>`<br>`testGroupDelays(group: string, concurrency?: number): Promise<void>`<br>`cancelDelayTests(): void` | `mutsumi v1.3.1` 内核 FFI（单节点插队测速 + 并发池去重 + 切配取消在途探针 + 乐观切换失败回滚） |

---

## 4. 下一阶段分步实施路线（Phase A / B / C）

每一步均须保证**独立可编译、测试全绿、可签名上真机验收**，严禁一次性大改失控。

### Phase A：控制面子阶段升级 + `app/entry` 启用仓颉互操作门面（不动现有页面视觉）
- 在 `control-cj/src/vpn_session_machine.cj` 细化 `PreparingVpn / TunReady / CoreStarting` 子阶段、`intentSeq` 令牌与 `discardTun` 回调契约，补齐对应 `cjpm test` 用例；
- 在 `app/entry/build-profile.json5` 启用 `cangjieOptions` 并新增 `app/entry/src/main/cangjie/` 极薄互操作模块（注册 `clashicControl`）；
- **验收门禁**：`cjpm test` 100% PASS；`hvigorw assembleHap --no-daemon` 0 ERROR 出包；真机安装启动无白屏、原有 UI 100% 一致。

### Phase B：逐域切线替换 Harbor 旧逻辑（保留全部 ArkTS 页面）
按风险从低到高逐域把 `Index.ets` / `ClashicReadmeImport.ets` / `ClashicConfig.ets` / `ClashicNodes.ets` 接到 `clashicControl`：
1. **导入域**：`RemoteConfigImport.ts` 仅保留 `ScanKit` 原始文本 + 错误码透传，文本分类/下载/大体积写入全切 `ImportPayloadParser` + `SubscriptionEngine`；
2. **README 域**：`ClashicReadmeImport.ets` 切到 `readmeLoginAndImport` / `refreshProfile`，摆脱旧 `VaultTransaction` 48 KiB 锁死；
3. **VPN 域**：`Index.ets` 移除 `connectionSettingsEditable()` 反向锁死，连接按钮与 `ClashicVpnAbility` 接入 `VpnSessionMachine` 的“先拿 TUN 再拉核 + 失败拆 TUN + 无锁切配”；
4. **节点域**：`ClashicNodes.ets` 接入 `mutsumi` 节点读取、乐观切换与并发去重测速。
- **验收门禁**：真机实测 >100 KiB 重定向订阅、README 登录刷新、扫码 5 类载荷、运行中无锁切换与坏配置回滚。

### Phase C：清理 Harbor 债务与冗余 C 桥
- 下线 `VaultTransaction.ts` 中的 `48 * 1024` 限制、旧 `SubscriptionDownloader.ts`（`maxRedirects: 0`）、冗余 `config_inspection.c` 与废弃的 `core_*_napi.c`；
- 同步更新或归档受影响的旧 Harbor 单元测试，保持新仓颉测试与 UI 构建持续全绿。
