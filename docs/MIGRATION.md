# Harbor → CLASHIC 迁移记录

口径：本工程基于**冻结内核** `mutsumi v1.0.0-rc1`（提交 `1f9237b`），以只读 worktree
`/home/zen/MiaoMeng/mutsumi-rc1` 接入；内核指向只在 `adapter/kernel.path` 一处，
`cjpm.toml` 的依赖块与链接块由 `scripts/sync-deps.sh` 生成，不要手改。

## 1. 源 → 目标映射

| 来源（迁移时快照，全程只读） | 目标 | 说明 |
| --- | --- | --- |
| `/home/zen/MihomoHarbor/app` | `app/` | ArkTS UI、`ets/vpn` 扩展、`cpp` NAPI 壳、`tools/`（Linux 宿主脚本、vpn-bridge） |
| `/home/zen/MihomoHarbor/app-cj` | `app-cj/` | 仓颉侧逻辑：订阅、内核接口层 `kernel_api`、测试套件 |
| `/home/zen/MiaoMeng/harbor-core-cj` | `core/` | Linux 内核宿主：Unix socket JSON IPC，可执行 `clashiccore` |
| `/home/zen/MiaoMeng/harbor-ohos`（同 `mm-workspace/projects/harbor-ohos`） | `native/` | OHOS 侧 `@C` 动态库壳，导出 38 个 C ABI 符号 |
| 新增（无来源） | `adapter/` | 唯一指向 rc1 的薄适配层：生命周期、环境映射、配置硬闸、冻结面自述 |
| 新增（无来源） | `scripts/` | `sync-deps.sh`、`verify-bridge.sh`、`rebrand.sh` |
| 新增（无来源） | `third_party/quictls/` | QuicTLS C 桥源 + host/OHOS 两枚 `libquictlsbridge.so` |

git 历史按用户决定**干净重建**：不搬 `mm-workspace` 的提交历史，原目录全程只读。

## 2. 排除清单（未迁入）

- `app/research/`（246M，含 Go 内核 `ohclash` 与相关取证材料）——本仓内核只有仓颉一条路线。
- 全部构建产物：`target/`、`build/`、`.cxx/`、`oh_modules/`、`node_modules/`、`*.log`。
- `app/entry/libs/**/*.so*`（103M，含 43M `libflclash_core.so.go-backup`）——改由 `app/entry/libs/README` 说明放置口径。
- Go 侧构建与安装件：`build-core.sh`(Go 版)、`build-ohos-core.sh`(Go 版)、`install-core-cj.sh`
  （会写在线 `harbor.service`，红线禁止）。
- 一次性审计台架：`build-integration-core.ps1`、`core-export-audit`、`network-audit`、
  `sing-tun-close-test`、`trusted-intent`（其结论文档移到 `docs/notes/trusted-intent-capability-model.md`）。
- `harbor-ohos/{Scrt1,crti,crtn}.o`：指向 DevEco sysroot 的断链软链（缺口 N-3），只留做法说明。
- 全部 `*.exe`。

## 3. 品牌与 C ABI 清洗

规则由 `scripts/rebrand.sh` 承载（幂等，映射表在脚本内）：
`MihomoHarbor`→`CLASHIC`、`FlClash`→`Clashic`、`Harbor/HARBOR`→`Clashic/CLASHIC`、
bundle `org.example.mihomoharbornova`→`org.clashic.app`、cjpm name → `clashic*`。

`native/src/exports.cj` 的 38 个导出符号逐一对应（旧 → 新 = 前缀替换，仅 1 处去掉了 `Go`）：

| 旧 | 新 |
| --- | --- |
| `FlClashBeginDelayJob` … `FlClashTestProfileDelay`（31 个） | `Clashic*` 同后缀 |
| `HarborConfigFeatureInventory`、`HarborConfigInspect`、`HarborCoreRuntimeVersion`、`HarborFreeNodeNames`、`HarborNodeNames`、`HarborStartPreflight` | `Clashic*` 同后缀 |
| `HarborGoSocketProbe` | `ClashicSocketProbe`（**唯一非纯前缀替换**：内核已是仓颉实现，`Go` 字样作废） |

C 侧调用面同步改名：`cpp/harbor_*.{c,h}`→`clashic_*`、`prebuilt/arm64-v8a/libflclash_core.h`→
`libclashic_core.h`、`cpp/types/libharbor_{core_info,config_inspection}`→`libclashic_*`、
`ets/pages/Harbor*`→`Clashic*`、`ets/vpn/HarborVpnAbility.ets`→`ClashicVpnAbility.ets`、
CLI `harbor`→`clashic`、`clashic-host.py`、单元 `harbor.service`→`clashic.service`、
`HARBOR_CORE`/`HARBOR_ROOT`→`CLASHIC_CORE`/`CLASHIC_ROOT`。

残留说明（有意保留，不是漏洗）：

- `scripts/rebrand.sh` 的映射表本身。
- `docs/mutsumi-ohos-gaps.md`、`docs/notes/*`、`app/tools/vpn-bridge/*` 里指向
  `/home/zen/MihomoHarbor`、`/home/zen/MiaoMeng/third_party`、`research/ohclash` 的**取证出处**——
  那些是别的工作树的绝对路径，删掉会让结论失去可核对性。
- `adapter/kernel.path` 与三份 `cjpm.toml` 生成块里的 `/home/zen/MiaoMeng/mutsumi-rc1/...`：**目录名不是品牌**，
  是内核快照的实际落点；换机时改 `kernel.path` 一行再跑 `scripts/sync-deps.sh`。
- `rawfile/licenses/*.txt` 的上游许可文件名（OHClash / Clash-Meta / chacha / go-lzo 等）：
  `README.txt` 已重写，说明哪些仍适用、哪些只是旧 Go 核心的留档。

## 4. 本地可验证面（本轮实测）

| 目标 | 命令 | 结果 |
| --- | --- | --- |
| 适配层 | `cd adapter && cjpm build` | success ⇒ `target/release/clashic_adapter/libclashic_adapter.a`（仅 1 条 rc1 侧 deprecated 警告） |
| Linux 内核宿主 | `cd core && cjpm build` | success ⇒ `core/target/release/bin/main`（26,173,432 B，ELF x86-64 PIE） |
| 运行时链接 | `LD_LIBRARY_PATH=<SDK>/runtime/lib/linux_x86_64_cjnative ./core/target/release/bin/main <sock>` | 可执行；`libssl.so.4`/`libcrypto.so.4`/`libquictlsbridge.so` 全部解析成功（缺 `LD_LIBRARY_PATH` 时 `libcangjie-runtime.so`/`libboundscheck.so` not found，systemd 单元由 `app/tools/linux-host/clashic` 写入 `Environment=LD_LIBRARY_PATH=`） |
| 仓颉应用侧测试 | `cd app-cj && cjpm test` | TOTAL 141 / PASSED 141 / FAILED 0 / SKIPPED 0 |
| QuicTLS 桥符号面 | `sh scripts/verify-bridge.sh` | `BRIDGE: OK … 声明 15 个 qh_tls_*｜host 导出 15（缺 0，x86-64）｜ohos 导出 15（缺 0，AArch64）｜桥源 232 行` |
| 内核隔离 | `git -C /home/zen/MiaoMeng/mutsumi-rc1 status --porcelain` | 空；rc1 树内无 `target/`、无 `.so`（cjpm 产物全落 CLASHIC 侧） |

## 5. 卡点与待办

1. **OHOS 交叉编译第一卡点**：两个 Cangjie SDK（1.0.6 / 1.2.1）的 `lib`、`runtime/lib`、`modules`
   只有 `linux_x86_64_cjnative` 与 `windows_x86_64_cjnative`，**没有 aarch64-linux-ohos 运行时** ⇒ `native/` 现在编不出。
2. 无 DevEco native SDK：`/home/zen/DevEco-Studio` NOT FOUND、`DEVECO_OH_NATIVE_HOME` 未设、无 `hdc`
   ⇒ `scripts/sync-deps.sh` 的 OHOSLINK 块只写「待接线」（缺口 N-3）。
3. 签名与真机：AGC 调试证书/Profile 材料不在本仓，HAP 打包与设备安装链路未验。
4. `native/`、`core/` 的 OHOS 面待 1、2 就位后复跑；`app/`（ArkTS/Hvigor）需 DevEco 才能验。
5. 合入 `perf/wave3` 之后：改 `adapter/kernel.path` → `scripts/sync-deps.sh` → `scripts/verify-bridge.sh`
   → 复跑 `docs/mutsumi-ohos-gaps.md` 的 文件:行 锚点（文档结论全部钉在 rc1 上，切指即作废）。
