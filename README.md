# CLASHIC

面向 HarmonyOS NEXT / 7.0 的轻量代理客户端 — 纯仓颉数据面内核 **`mutsumi`** + ArkTS 响应式控制面 **`mortis`**。

A lightweight proxy client for HarmonyOS NEXT / 7.0 — pure Cangjie data-plane core **`mutsumi`** with an ArkTS reactive control plane **`mortis`**.

[中文](#中文) · [English](#english)

---

## 中文

### 核心特性

| 维度 | 说明 |
| --- | --- |
| 启动与转发 | 实测冷启动约 `70–80 ms`；基于 `VpnExtensionAbility` / `multitun` 的高吞吐用户态 TUN 转发 |
| 配置解析 | 内核原生 `Lenient` 宽容解析，自动跳过暂不支持的传输层节点并修剪悬空策略组，不改动原始配置文件 |
| 证书兜底 | 内置 Mozilla Root CA 兜底，不依赖系统根证书路径 |
| 节点控制 | 动态 `Selector` 策略组切换（含 URL 编码）与实时毫秒级延迟检测 |
| 运行时底座 | 单常驻工作线程（`core_worker.c`）规避 FFRT 线程回收冲突；`c_pal` 跨平台薄 C 抽象层 |
| 多端适配 | 包名 `tgw.clashic.mutsumi`，覆盖 `phone` / `tablet` / `2in1` |

### 仓库结构

| 路径 | 职责 |
| --- | --- |
| `app/` | HarmonyOS 工程：`mortis` ArkTS 控制面、`ClashicVpnAbility`、C/NAPI 桥接（`app/entry/src/main/cpp/`） |
| `app/tools/` | 自动化单测与辅助脚本（含 `*.test.mjs`、`build-hap-linux.sh`） |
| `adapter/` | 唯一指向 [mutsumi](https://github.com/ZEN24426/mutsumi) 内核的薄适配层（`adapter/kernel.path`） |
| `native/` | OHOS 动态库壳，导出 `Clashic*` C ABI 符号供 NAPI 调用 |
| `core/` | Linux 内核宿主可执行文件（Unix socket JSON IPC） |
| `app-cj/` | 仓颉应用侧（订阅解析、`kernel_api` 接口层与测试套件） |
| `scripts/` | `sync-deps.sh`（同步内核依赖）与 `verify-bridge.sh`（校验 TLS 桥符号面） |
| `third_party/` | QuicTLS C 桥源码及宿主/OHOS 桥接库 |

### 安装（未签名包自签名）

GitHub [Releases](https://github.com/ZEN24426/CLASHIC/releases) 仅提供 **`arm64-v8a` 未签名安装包（`*-unsigned.hap`）** 与 `SHA256SUMS.txt`（当前版本 `v1.0.2`）。安装前需校验哈希并使用个人开发者证书自签名。

1. 校验安装包哈希：

   ```sh
   sha256sum -c SHA256SUMS.txt
   ```

   ```powershell
   certutil -hashfile entry-default-unsigned.hap SHA256
   ```

2. 使用 DevEco Studio 或 `hap-sign-tool` 完成签名：

   - **DevEco Studio**：打开 `app/` 工程 → `File > Project Structure > Signing Configs` 登录并自动生成调试签名，或使用命令行工具签入已下载的 `.hap`。
   - **hap-sign-tool**（HarmonyOS SDK 自带）：

     ```sh
     java -jar hap-sign-tool.jar sign-app \
       -mode localSign -signAlg SHA256withECDSA \
       -keyAlias <alias> -keyPwd <keyPwd> \
       -keystoreFile <keystore.p12> -keystorePwd <storePwd> \
       -appCertFile <cert.cer> -profileFile <profile.p7b> \
       -inFile <name>-unsigned.hap -outFile <name>-signed.hap
     ```

3. 安装到已开启开发者模式的设备：

   ```sh
   hdc install -r <name>-signed.hap
   ```

### 从源码构建与测试

**前置条件**

- DevEco Studio（含 HarmonyOS SDK）与 Node.js
- 预置 `arm64-v8a` 动态库放置于 `app/entry/libs/arm64-v8a/`（仓内 `.gitignore` 排除 `*.so`）：
  - `libclashic_core.so`（由 `native/` 交叉编译）
  - `libssl.so.4`、`libcrypto.so.4`、`libquictlsbridge.so`（QuicTLS 及 C 桥）
  - 对应的 Cangjie 运行时与 `libc++.so` / `libboundscheck.so` / `libpcre2-8.so.0`

**运行单测**

```sh
node --test app/tools/**/*.test.mjs
```

**构建 HAP（未签名）**

```sh
cd app
hvigorw assembleHap --mode module -p product=default --no-daemon
```

产物位于 `app/entry/build/default/outputs/default/entry-default-unsigned.hap`。

### 开源协议与免责声明

本项目采用 **GPLv3** 协议，详见 [LICENSE](LICENSE)。发布前请查阅 `app/entry/src/main/resources/rawfile/licenses/README.txt` 以核对第三方组件声明。

> 本项目仅限合法的网络调试、协议研究与学习交流使用。请严格遵守所在地区法律法规，勿用于任何未经授权或违法用途。

---

## English

### Key Features

| Area | Details |
| --- | --- |
| Startup & Forwarding | ~`70–80 ms` cold start; high-throughput userspace TUN forwarding via `VpnExtensionAbility` / `multitun` |
| Config Parsing | Core-native `Lenient` parser that skips unsupported transport nodes and prunes dangling proxy groups without mutating the original config |
| Root CA Fallback | Built-in Mozilla Root CA bundle; independent of system CA file paths |
| Proxy Control | Dynamic `Selector` group switching (with URL encoding) and real-time millisecond delay testing |
| Runtime Base | Dedicated persistent worker thread (`core_worker.c`) to avoid FFRT thread-reclaim conflicts; `c_pal` cross-platform thin C abstraction |
| Form Factors | Bundle `tgw.clashic.mutsumi`, supporting `phone`, `tablet`, and `2in1` |

### Repository Layout

| Path | Role |
| --- | --- |
| `app/` | HarmonyOS project: `mortis` ArkTS control plane, `ClashicVpnAbility`, and C/NAPI bridge (`app/entry/src/main/cpp/`) |
| `app/tools/` | Automated unit tests and build helpers (`*.test.mjs`, `build-hap-linux.sh`) |
| `adapter/` | Single thin adapter pointing to the [mutsumi](https://github.com/ZEN24426/mutsumi) core (`adapter/kernel.path`) |
| `native/` | OHOS shared library wrapper exporting `Clashic*` C ABI symbols for NAPI |
| `core/` | Linux core host executable (Unix socket JSON IPC) |
| `app-cj/` | Cangjie app layer (subscription parsing, `kernel_api` interface, test suite) |
| `scripts/` | `sync-deps.sh` (dependency sync) and `verify-bridge.sh` (TLS bridge symbol check) |
| `third_party/` | QuicTLS C bridge source and host/OHOS bridge libraries |

### Installation (Self-Signing Required)

GitHub [Releases](https://github.com/ZEN24426/CLASHIC/releases) only distribute **`arm64-v8a` unsigned packages (`*-unsigned.hap`)** alongside `SHA256SUMS.txt` (latest: `v1.0.2`). Verify the checksum and sign the package with your own HarmonyOS developer certificate before installing.

1. Verify the checksum:

   ```sh
   sha256sum -c SHA256SUMS.txt
   ```

   ```powershell
   certutil -hashfile entry-default-unsigned.hap SHA256
   ```

2. Sign using DevEco Studio or `hap-sign-tool`:

   - **DevEco Studio**: Open `app/` → `File > Project Structure > Signing Configs` to sign in and generate a debug signature, or sign the downloaded `.hap` via CLI.
   - **hap-sign-tool** (bundled with HarmonyOS SDK):

     ```sh
     java -jar hap-sign-tool.jar sign-app \
       -mode localSign -signAlg SHA256withECDSA \
       -keyAlias <alias> -keyPwd <keyPwd> \
       -keystoreFile <keystore.p12> -keystorePwd <storePwd> \
       -appCertFile <cert.cer> -profileFile <profile.p7b> \
       -inFile <name>-unsigned.hap -outFile <name>-signed.hap
     ```

3. Install onto a device with Developer Mode enabled:

   ```sh
   hdc install -r <name>-signed.hap
   ```

### Build & Test from Source

**Prerequisites**

- DevEco Studio (with HarmonyOS SDK) and Node.js
- Prebuilt `arm64-v8a` shared libraries placed under `app/entry/libs/arm64-v8a/` (`*.so` files are git-ignored):
  - `libclashic_core.so` (cross-compiled from `native/`)
  - `libssl.so.4`, `libcrypto.so.4`, `libquictlsbridge.so` (QuicTLS and C bridge)
  - Matching Cangjie runtime libraries plus `libc++.so`, `libboundscheck.so`, `libpcre2-8.so.0`

**Run unit tests**

```sh
node --test app/tools/**/*.test.mjs
```

**Assemble unsigned HAP**

```sh
cd app
hvigorw assembleHap --mode module -p product=default --no-daemon
```

Output: `app/entry/build/default/outputs/default/entry-default-unsigned.hap`.

### License & Disclaimer

Licensed under **GPLv3**. See [LICENSE](LICENSE) for full terms. Before redistributing binaries, review `app/entry/src/main/resources/rawfile/licenses/README.txt` for third-party notices.

> This project is intended strictly for lawful network debugging, protocol research, and educational purposes. Comply with all applicable local laws and regulations.
