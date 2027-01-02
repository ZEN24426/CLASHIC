# mutsumi_runtime_har

开箱即用的鸿蒙 HAR 封装：只读复用 `mutsumi_embed.h` 的 11 个 `mutsumi_cj_*` C ABI，
通过 `dlopen`/`dlsym` 动态加载 `libclashic_core.so`，零硬编码路径。

## 目录

- `Index.ets`：导出 `MutsumiRuntime`、`RuntimeMode`、`MutsumiErrorCode` 与类型。
- `src/main/ets/MutsumiRuntime.ets`：ArkTS 严格模式封装，三档模式 `embedded` / `external_proxy` / `direct`。
- `src/main/cpp/mutsumi_runtime_napi.cpp`：精简 NAPI 桥（动态加载 + 11 符号解析）。
- `src/main/cpp/types/libmutsumi_runtime/index.d.ts`：NAPI 类型声明。
- `src/main/cpp/include/mutsumi_embed.h`：只读 ABI 契约（与主仓同源）。

## 接入步骤

1. 将本目录作为本地 HAR 依赖接入宿主工程（`oh-package.json5` 使用本地路径）。
2. 宿主负责把 `libclashic_core.so`、`libcangjie-runtime.so` 与 NAPI 库 `libmutsumi_runtime.so`
   打进应用（HAR 不提交任何 `.so`）。
3. 宿主在初始化阶段调用 `create()`，随后可直接用扁平 JSON 单节点直启：

```ts
import { MutsumiRuntime, RuntimeMode } from 'mutsumi_runtime_har';

const rt = new MutsumiRuntime(RuntimeMode.EMBEDDED);
rt.create({ homeDir: '' });
const rc = rt.startFlat(JSON.stringify({
  protocol: 'hysteria2',
  server: 'example.com',
  port: 443,
  password: '***',
  mixedPort: 7890
}), 1);
```

4. 生命周期：`STOPPED -> STARTING -> RUNNING -> RELOADING -> STOPPING -> FAILED`；
   重复 start、非 RUNNING 时 reload、STOPPING 期间 reload 均会被拒绝并返回
   `E_INVALID_STATE=1001`。`status()` 返回包含 `state` / `lifecycle` / `code` / `message` 的对象。
5. 字符串配置已在 C ABI/嵌入层内同时支持扁平 JSON 与完整 YAML；扁平字段支持
   `hysteria2` / `vless` / `trojan` / `vmess` / `shadowsocks` / `tuic`，可选
   `mixedPort` / `socksPort` / `logLevel` / `dns` / `routingMode` / `sni` / `tls` /
   `skipCertVerify` / `network` / `flow` / `path` / `host` / `alpn`。
6. 退后台：在 Ability 的 `onBackground()` 中调用 `rt.onBackground()` 触发内存收缩。

## 结构化错误码

`E_OK=0`、`E_INVALID_STATE=1001`、`E_INVALID_CONFIG=1002`、`E_PORT_IN_USE=1003`、
`E_LOOP_DETECTED=1004`、`E_START_FAILED=1005`、`E_INTERNAL=1099`。

## 说明

- 本模块不修改 `harmonyos/entry/`，也不在仓内提交 `.so`/`.har` 二进制。
- `onBackground()` 优先尝试核心可选收缩符号，缺失时回退到平台可用的内存整理调用，
  不增删 11 符号 ABI。
