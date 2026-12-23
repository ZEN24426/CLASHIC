# CLASHIC

**Clash In Cangjie** —— 纯仓颉客户端：ArkTS UI + VPN 扩展 + 仓颉内核宿主，
代理能力全部由 [mutsumi](https://github.com/ZEN24426/mutsumi) 内核提供。

内核接入面钉在**冻结版本** `v1.0.0`（提交 `55db8fa`）：指向只在 `adapter/kernel.path` 一处，
换内核改这一行再跑 `scripts/sync-deps.sh`。缺口与最小改动规格见
[`docs/mutsumi-ohos-gaps.md`](docs/mutsumi-ohos-gaps.md)，迁移与清洗记录见
[`docs/MIGRATION.md`](docs/MIGRATION.md)。

## 目录

| 目录 | 职责 |
| --- | --- |
| `adapter/` | 唯一指向内核的薄适配层：嵌入式生命周期、`CLASHIC_*`→`CLASH_*` 环境映射、配置硬闸、冻结面自述 |
| `core/` | Linux 内核宿主（可执行）：Unix socket JSON IPC，供 CLI/桌面端反向连接 |
| `native/` | OHOS 动态库壳：38 个 `Clashic*` `@C` 导出符号，供 NAPI/ArkTS 侧调用 |
| `app-cj/` | 仓颉应用侧：订阅解析、`kernel_api` 接口层、测试套件 |
| `app/` | HarmonyOS 工程（`tgw.clashic.mutsumi`）：ArkTS 沉浸光效多端 UI（`phone` / `tablet` / `2in1`）、`VpnExtensionAbility`、C/NAPI 壳、主机侧工具脚本 |
| `scripts/` | `sync-deps.sh`（生成依赖/链接块）、`verify-bridge.sh`（桥符号面校验）、`rebrand.sh` |
| `third_party/` | QuicTLS C 桥源与 host/OHOS 两枚 `libquictlsbridge.so` |

## 构建（Linux 宿主面，已验可过）

```sh
. "$HOME/cangjie/cangjie/envsetup.sh"        # Cangjie SDK 1.0.6
sh scripts/sync-deps.sh                      # 按 adapter/kernel.path 生成 cjpm 块
sh scripts/verify-bridge.sh                  # 校验 qh_tls_* 符号面（host + OHOS 两枚库）
(cd adapter && cjpm build)                   # libclashic_adapter.a
(cd core && cjpm build)                      # core/target/release/bin/main = clashic-core
(cd app-cj && cjpm test)                     # 141 项
sh app/tools/linux-host/build-core.sh        # 落 build-linux/clashic-core
```

## 当前状态

- **Linux 宿主面已通**：适配层/内核宿主编译链接、仓颉应用侧 141 项测试、桥符号面 15/15 双向对齐、v1.0.0 内核树零污染。
- **HarmonyOS 真机链路已通（`feat/hap-build`）**：
  - `aarch64-linux-ohos` 交叉编译已完成，`libclashicohos.so`（38 个 `Clashic*` 符号）及 `libclashic_core.so` / `libssl.so.4` / `libcrypto.so.4` / `libquictlsbridge.so` 等共 59 个 `.so` 已打入 HAP。
  - 包名统一为 `tgw.clashic.mutsumi`，`deviceTypes` 已覆盖 `phone`、`tablet`、`2in1`。
  - UI 已接入 HarmonyOS 7（API 26）`uiMaterial.ImmersiveMaterial`（`lightEffect` / `interactive`）、环境柔光背景、统一同心圆角与手机/平板/PC 三端响应式布局（底部悬浮导航 / 左侧导航轨 / 桌面侧边栏）。
  - 已在 **Nova 14 Ultra（`MRT-AL10`，HarmonyOS `7.0.0.130`）** 完成 AGC 调试签名、安装与拉起运行（`bm dump -a` 已核验）。
- **纯仓颉 UI 边界说明**：已实测 Cangjie 1.2.1（HarmonyOS SDK `26.0.1.130`）提供 89 个 `ohos.arkui.*` 组件库，但暂不含 `VpnExtensionAbility` 及 `uiMaterial` / `lightEffect` / `barFloatingStyle`；因此 VPN 扩展层需保留薄 ArkTS `ClashicVpnAbility.ets` 壳。
- **待办**：真机 `hilog` 与 `fd` 启停监控验证；以及如后续迁往纯仓颉 UI，需先在 DevEco Studio 侧接通 `libclashic_core.so` 的 C ABI。

## 许可

GPL-3.0，详见 [LICENSE](LICENSE)。第三方声明**尚未收齐**，发布前必读
`app/entry/src/main/resources/rawfile/licenses/README.txt`。