# Changelog

本文件记录 CLASHIC 的主要版本变更，格式参考 [Keep a Changelog](https://keepachangelog.com/)。

## [2.0.0] - 2026-12-31

### 内核与桥接（`mutsumi` / `mortis` / `raana` + `quictlsbridge`）

- 升级至 **Cangjie 1.2.1** 三大家族 11 模块架构：`mutsumi`（数据面 8 模块）、`mortis/ctl`（控制面与嵌入式 C ABI）、`raana/pal` 与 `raana/clash`（平台抽象与配置方言翻译层）。
- 支持 `SIGTERM` / `SIGINT` 优雅退出；补齐高频热重载下的 FD 与存量连接回收。
- `/memory` 真实 RSS 与 `oslimit`：Linux 走 `/proc/self/status` + cgroup，Windows 走 `K32GetProcessMemoryInfo` / `GlobalMemoryStatusEx`（`memory_windows.cj`）。
- `/version` 返回真实构建元数据与特性开关（含 `components`、`snapshot_schema_version`、`xhttp`）。
- 强化 UDP Relay / NAT / QUIC 内存与并发上限；`third_party/quictls/quic_tls_bridge.c` 增加 4 MiB 缓冲上限防御，并将 `SSL_set1_host` 替换为 `X509_VERIFY_PARAM_set1_host`，在 OpenSSL 4.1.1 下 `-Wall -Wextra -Werror` 0 告警通过。
- 新增线程安全内存 CA 池与第 16 个桥接符号 `qh_tls_new_client_with_ca`，补齐 `raana_clash` 顶层 `tls:` 自定义信任证书解析与热重载 CA 池复位。
- 修复 `mutsumi_proto` 缺少 `quictlsbridge` 链接选项的问题；清理全仓 `cjpm.toml` 硬编码个人绝对路径并同步 `scripts/sync-deps.ps1` 与 `adapter/src/kernel/frozen.cj`（11 模块 / 16 符号）。
- 9 个含单测的 `mutsumi` 模块全部绿灯（合计 **197/197 PASSED**）。

### 全端客户端适配

- **Android**（`platforms/android/`）：版本号升至 `2.0.0`（`versionCode = 2`）；`clashic_jni.c` 对齐 11 个 `mutsumi_cj_*` 符号；交叉编译 16KB 对齐 16 符号 `libquictlsbridge.so` 与 11 符号 `libmutsumi.so`；`/memory` 补齐 `oslimit` 解析与 `/version` `2.0.0` 默认回退。
- **Windows**（`platforms/windows/`）：`build.ps1` 支持 OpenSSL 4/3 DLL 成对自动探测；`ui.html` 补齐 `/memory` `oslimit` 与 `/version` 能力摘要展示。
- **HarmonyOS / ArkUI**（`app/`）：`mutsumi_embed.h` 补齐第 11 符号 `mutsumi_cj_set_dns_servers`；接通设置页 `PATCH /configs` 路由模式热切换与偏好回滚；对齐 `2.0.0` 控制面字段。

### AI / MCP 运维接口

- 新增 `clashic-core mcp` 纯仓颉 stdio MCP 子命令（详见 [docs/MCP.md](docs/MCP.md)）：提供 11 个观测与受控写工具、loopback-only 防 SSRF、28 键递归脱敏与 `--allow-reload` + 本地预检双闸重载。

## 历史里程碑

- `v2.0.0-beta.1`：三大家族强类型化收口、离线 IR 快照 v3、VLESS + XHTTP 传输支持与诊断脱敏 UI。
- `v1.6.0-rc.1`：三大家族物理归位后首个 Android 16KB 对齐预发行包。
- `v1.0.2` – `v1.0.0`：HarmonyOS NEXT 首个正式周期与 `mutsumi` v1.0.0 内核基线（历史详情见 `mutsumi/CHANGELOG.md`）。
