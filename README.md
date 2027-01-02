# CLASHIC

面向 **Android / Windows / HarmonyOS** 的多端轻量代理客户端 — 纯仓颉 1.2.1 三大家族内核 **`mutsumi` / `mortis` / `raana`** + 跨端原生宿主与控制面。

A lightweight multi-platform proxy client for **Android, Windows, and HarmonyOS** — pure Cangjie 1.2.1 kernel (**`mutsumi` / `mortis` / `raana`**) with native hosts and control planes.

[中文](#中文) · [English](#english) · [MCP Guide](docs/MCP.md) · [CHANGELOG](CHANGELOG.md)

---

## 中文

### 核心特性（v2.1.0）

| 维度 | 说明 |
| --- | --- |
| 三大家族内核 | `mutsumi`（纯数据面 8 模块）、`mortis/ctl`（控制面与嵌入式 11 符号 C ABI）、`raana`（`pal` 平台抽象 + `clash` 配置方言翻译层），共 11 个仓颉 1.2.1 模块 |
| 证书与桥接 | 线程安全内存 CA 池 + 16 符号 `quictlsbridge`（含 `qh_tls_new_client_with_ca`），OpenSSL 4.1.1 下 `-Wall -Wextra -Werror` 0 告警 |
| 可观测性与稳定性 | `/memory` 真实 RSS 与 `oslimit`（Linux `/proc` + cgroup、Windows 原生 Win32 API）；`/version` 真实构建元数据与特性开关；优雅退出与热重载零泄漏回收 |
| 配置容错与脱敏 | 单节点解析失败容错跳过与策略组剪枝；`GET /raana/report` 诊断报告与敏感字段自动脱敏；支持顶层 `tls.custom-certificates` |
| 控制面诊断与 Geo | `GET /logs` 即时 Flush、`POST /rules/match` 纯只读规则命中干跑与防环策略链展开、`POST /configs/geo` 原子更新与 GeoDB 内存缓存热刷新 |
| AI / MCP 运维 | 内置 `clashic-core mcp` stdio JSON-RPC 2.0 子命令（14 工具、loopback-only 防 SSRF、28 键脱敏、预检双闸重载），详见 [docs/MCP.md](docs/MCP.md) |
| 自动化 CI | GitHub Actions 4 项并行门禁（`quic-tls-bridge` 16 符号、`ohos-control-client` 20/20 + `tsc --strict`、`windows-ui-syntax`、`repo-hygiene`） |
| 多端客户端 | 覆盖 Android（Kotlin/Compose + JNI）、Windows（Win32 C + WebView/Edge App）、HarmonyOS（ArkUI + N-API） |

### 仓库结构

| 路径 | 职责 |
| --- | --- |
| `mutsumi/` | 内置三大家族 11 模块纯仓颉内核（`modules/mutsumi/*`、`modules/mortis/ctl`、`modules/raana/{pal,clash}`） |
| `core/` | 桌面/服务端可执行宿主 `clashiccore`（IPC / `--standalone` / `mcp` 子命令） |
| `adapter/` | 内核指向与冻结面清单（`adapter/kernel.path`、`adapter/src/kernel/frozen.cj`） |
| `third_party/quictls/` | QuicTLS C 桥源码 `quic_tls_bridge.c`（16 个 `qh_tls_*` 导出符号） |
| `platforms/android/` | Android 端工程（Kotlin/Compose + `clashic_jni.c`） |
| `platforms/windows/` | Windows 端工程（Win32 C `main.c` + `ui.html` + `build.ps1`） |
| `app/` | HarmonyOS 端工程（ArkTS UI、`ClashicVpnAbility`、C/NAPI 桥接） |
| `docs/` | 架构契约与指南（含 [docs/MCP.md](docs/MCP.md)、[docs/CROSS_PLATFORM_UI_CONTRACT.md](docs/CROSS_PLATFORM_UI_CONTRACT.md)） |
| `app-cj/`、`native/` | 冻结的早期 HarmonyOS 仓颉遗留壳目录（默认不参与主线构建） |

### 快速开始

**MCP 运维入口（`clashic-core mcp`）**

```sh
clashic-core mcp --controller http://127.0.0.1:9090
```

完整工具列表、安全护栏与 Claude Desktop / Qoder 配置示例见 [docs/MCP.md](docs/MCP.md)。

**各端构建指引**

- **Linux（`core/` 与 `mutsumi` 单测）**：准备仓颉 1.2.1 SDK 与 OpenSSL 3.5+/4.x，将 `quic_tls_bridge.c` 编译为 `libquictlsbridge.so` 并导出 `CLASHIC_QUICTLS_RPATH=<libquictlsbridge所在目录>` 后执行：
  - `cjpm test`（于 `mutsumi/` 或 `core/` 目录）
  - `cjpm build`（于 `core/` 或 `adapter/` 目录）
- **Android（`platforms/android/`）**：使用 `scripts/build-mutsumi-android-arm64.sh`（支持 `DEPS_LIB_DIR` / `OUT_SO` 环境变量覆盖）交叉编译 16KB 对齐 `libmutsumi.so`，配合 16 符号 `libquictlsbridge.so` 与仓颉 Android 运行时放入 `jniLibs/arm64-v8a/` 后运行 `gradle :app:assembleDebug`。
- **Windows（`platforms/windows/`）**：先编译 `core/` 与 `quictlsbridge.dll`，再运行 `platforms/windows/build.ps1`（自动成对探测 OpenSSL 4/3 DLL）。
- **HarmonyOS（`app/`）**：使用 DevEco Studio 打开 `app/` 并预置 `arm64-v8a` 原生库至 `app/entry/libs/arm64-v8a/`，运行 `hvigorw assembleHap --mode module -p product=default --no-daemon`。未签名 `.hap` 需使用 `hap-sign-tool` 或 DevEco Studio 自签名后通过 `hdc install -r` 安装。

### 开源协议与免责声明

本项目采用 **GPLv3** 协议，详见 [LICENSE](LICENSE)。发布前请查阅 `app/entry/src/main/resources/rawfile/licenses/README.txt` 以核对第三方组件声明。

> 本项目仅限合法的网络调试、协议研究与学习交流使用。请严格遵守所在地区法律法规，勿用于任何未经授权或违法用途。

---

## English

### Key Features (v2.1.0)

| Area | Details |
| --- | --- |
| Three-family Kernel | Pure Cangjie 1.2.1 workspace with 11 modules: `mutsumi` (data plane, 8 modules), `mortis/ctl` (control plane & 11-symbol embed C ABI), and `raana` (`pal` + `clash` translator) |
| TLS & Bridge | Thread-safe in-memory CA pool and 16-symbol `quictlsbridge` (`qh_tls_new_client_with_ca`), building cleanly with `-Wall -Wextra -Werror` on OpenSSL 4.1.1 |
| Observability & Stability | `/memory` real RSS and `oslimit` (Linux `/proc` + cgroup, Windows Win32 APIs); `/version` live build metadata & feature flags; graceful shutdown and leak-free hot reload |
| Lenient Parsing | Skips unsupported outbound nodes and prunes dangling groups; `GET /raana/report` diagnostics with redaction; top-level `tls.custom-certificates` support |
| Diagnostics & Geo | Immediate `GET /logs` header flush, read-only `POST /rules/match` dry-run with cycle-safe chain resolution, and atomic `POST /configs/geo` updates with cache reload |
| AI / MCP Server | Built-in `clashic-core mcp` stdio JSON-RPC 2.0 subcommand (14 tools, loopback-only SSRF guard, 28-key redaction, preflight-gated reload); see [docs/MCP.md](docs/MCP.md) |
| Automated CI | 4 parallel GitHub Actions jobs (`quic-tls-bridge` 16 symbols, `ohos-control-client` 20/20 + `tsc --strict`, `windows-ui-syntax`, `repo-hygiene`) |
| Multi-platform Clients | Android (Kotlin/Compose + JNI), Windows (Win32 C + Edge App UI), and HarmonyOS (ArkUI + N-API) |

### Repository Layout

| Path | Role |
| --- | --- |
| `mutsumi/` | Bundled 11-module Cangjie 1.2.1 kernel (`modules/mutsumi/*`, `modules/mortis/ctl`, `modules/raana/{pal,clash}`) |
| `core/` | Host executable `clashiccore` (IPC / `--standalone` / `mcp` subcommand) |
| `adapter/` | Kernel path pointer and frozen manifest (`adapter/kernel.path`, `adapter/src/kernel/frozen.cj`) |
| `third_party/quictls/` | QuicTLS C bridge source `quic_tls_bridge.c` (16 `qh_tls_*` exports) |
| `platforms/android/` | Android client (Kotlin/Compose + `clashic_jni.c`) |
| `platforms/windows/` | Windows client (Win32 C `main.c` + `ui.html` + `build.ps1`) |
| `app/` | HarmonyOS client (ArkTS UI, `ClashicVpnAbility`, C/NAPI bridge) |
| `docs/` | Architecture contracts and guides ([docs/MCP.md](docs/MCP.md), [docs/CROSS_PLATFORM_UI_CONTRACT.md](docs/CROSS_PLATFORM_UI_CONTRACT.md)) |
| `app-cj/`, `native/` | Frozen legacy HarmonyOS Cangjie wrapper directories (excluded from mainline builds) |

### Build & MCP Quick Start

- **MCP server**: `clashic-core mcp --controller http://127.0.0.1:9090` — see [docs/MCP.md](docs/MCP.md) for all 14 tools and client JSON examples.
- **Linux**: Build `libquictlsbridge.so`, export `CLASHIC_QUICTLS_RPATH=<bridge-dir>`, then run `cjpm test` / `cjpm build` in `mutsumi/`, `core/`, or `adapter/`.
- **Android**: Cross-compile 16KB-aligned `libmutsumi.so` via `scripts/build-mutsumi-android-arm64.sh` (supports `DEPS_LIB_DIR` / `OUT_SO`), place the `.so` set into `platforms/android/app/src/main/jniLibs/arm64-v8a/`, and run `gradle :app:assembleDebug`.
- **Windows**: Build `core/` and `quictlsbridge.dll`, then run `platforms/windows/build.ps1` (auto-detects paired OpenSSL 4/3 DLLs).
- **HarmonyOS**: Open `app/` in DevEco Studio with prebuilt `arm64-v8a` libraries in `app/entry/libs/arm64-v8a/` and run `hvigorw assembleHap --mode module -p product=default --no-daemon`. Unsigned `.hap` packages require self-signing before `hdc install -r`.

### License & Disclaimer

Licensed under **GPLv3**. See [LICENSE](LICENSE) for full terms. Before redistributing binaries, review `app/entry/src/main/resources/rawfile/licenses/README.txt` for third-party notices.

> This project is intended strictly for lawful network debugging, protocol research, and educational purposes. Comply with all applicable local laws and regulations.
