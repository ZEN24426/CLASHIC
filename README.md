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
| `app/` | HarmonyOS 工程：ArkTS UI、`VpnExtensionAbility`、C/NAPI 壳、主机侧工具脚本 |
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

- 已通：适配层/内核宿主编译链接、仓颉应用侧 141 项测试、桥符号面 15/15 双向对齐、v1.0.0 内核树零污染。
- 未通（卡点，非代码缺陷）：`native/` 的 OHOS 交叉编译缺 **aarch64-linux-ohos 的仓颉运行时**，
  且本机无 DevEco native SDK / `hdc` / 签名材料 ⇒ HAP 打包与真机链路待验。详见 `docs/MIGRATION.md` §5。

## 许可

GPL-3.0，详见 [LICENSE](LICENSE)。第三方声明**尚未收齐**，发布前必读
`app/entry/src/main/resources/rawfile/licenses/README.txt`。
