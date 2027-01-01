# Changelog

本文件记录 CLASHIC 的主要版本变更，格式参考 [Keep a Changelog](https://keepachangelog.com/)。

## [2.2.0] - 2027-01-01

### mutsumi 内核增强（3 项移植）

- 内置 Mozilla CA 信任根并合并 QUIC 相关增强，减少外部 CA 依赖与握手开销。
- TUN 支持 MTU 分段，修复大数据包在 TUN 下的传输问题；RST 处理中的 `closeFlow` 移至锁外执行，消除锁内阻塞与潜在死锁。
- 修复 embed 模式 `reload` 与默认配置（`defaults`）处理逻辑，保证热重载与嵌入式启动行为一致。

### Windows 构建与 CLI 体验

- Windows `platforms/windows/build.ps1` 支持零参数一键构建自包含独立包（自动探测 MSVC / Cangjie SDK / OpenSSL 并收拢运行库 DLL）。
- `clashic-core` 新增 `--help` / `--version` CLI 标志，便于脚本与部署自检。
- 全端统一封装最新 `mutsumi` 内核（Android arm64、HarmonyOS arm64、Windows x64 与 Linux x86_64）。

## [2.1.1] - 2026-12-31

### Fixed (Windows / MSVC)

- 修复 `third_party/quictls/quic_tls_bridge.c` 中 GCC 专属 `__thread` 在 MSVC `/WX` 下报错（`C4431` / `C2143`）的问题，引入跨平台 `QH_TLS_THREAD_LOCAL` 宏（MSVC 使用 `__declspec(thread)`，GCC/Clang 保持 `__thread`）。

### Verified (Windows x64)

- 在 Windows 11 x64（MSVC 17.14.47 + OpenSSL 4.1.1 Dev + Cangjie 1.2.1）完成 `quictlsbridge.dll`（0 告警、16 符号 ABI）、`clashic-core.exe`（`memory_windows.cj` 0 告警）与 `clashic.exe`（0 告警）全链路编译及活体冒烟（`/version`、流式 `/memory` 原生 Win32 内存遥测、`/rules/match` 与 `mcp initialize` 全通）。

## [2.1.0] - 2026-12-31

### 控制面与内核（`mortis/ctl` / `mutsumi`）

- 修复 `GET /logs` 响应头即时 Flush，消除空窗口阻塞超时。
- 新增 `POST /rules/match` 纯只读规则命中干跑诊断（零拨号、零统计污染），支持策略组链展开与环路/深度 16 防护。
- 打通 `POST /configs/geo` 原子更新：复用 `resource/http_client.cj`（30s 超时、64 MiB 上限、仅允许 `http://`/`https://`），先写 `.tmp` 再原子重命名覆盖并触发 GeoIP / GeoSite / MMDB / ASN 内存缓存热刷新，失败保底旧文件且零 `.tmp` 残留。
- 补齐 `configs_geo_test.cj`、`rules_match_test.cj` 单测及 10,000 条规则 × 1,000 次干跑基准（Arch 实测 276 ms / 276 μs/次）。

### MCP Server（`clashic-core mcp`）

- 纯仓颉 stdio MCP 工具数扩展至 **13 个**，新增 `clashic_match_rule` 与 `clashic_group_delay_test`，并补齐负例校验与中文组名 URL 编码单测。

### 多端客户端体验深化

- **HarmonyOS / ArkUI**（`app/`）：补齐 `GET /group/{name}/delay` 批量测速（旧核 404/501 自动回退）与三档延迟色标、`/connections` 连接管理（关键词过滤、单条断开、一键全清）、`/logs` 实时日志与级别筛选、`/memory` `oslimit` 与 `/version` `host_version` 遥测展示、`POST /rules/match` 干跑诊断及 `POST /configs/geo` 更新触发。
- **Android**（`platforms/android/`）：`versionCode` 升至 `3`、`versionName` 升至 `2.1.0`；同步补齐 `GET /group/{name}/delay` 批量测速、连接管理、实时日志、完整遥测、规则干跑诊断与 Geo 更新触发。
- **Windows**（`platforms/windows/`）：`ui.html` 默认回退版本号对齐 `2.1.0`。

### 工程化与 CI 门禁

- 新增 `.github/workflows/ci.yml`（4 个并行 `ubuntu-latest` Job）：`quic-tls-bridge`（`-Werror` / 16 符号）、`ohos-control-client`（Node 单测 + `tsc --strict`）、`windows-ui-syntax`（内嵌 JS 语法校验）、`repo-hygiene`（零跟踪二进制与新增行零个人绝对路径）。
- 修复 `app/tools/control-client/clashic-control-client.test.mjs` 中 9 处 Windows 硬编码路径并同步 11 符号 `dlsym` 断言，Linux/CI 达成 **20/20 PASS**。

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
