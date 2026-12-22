# `app-cj` 现状

纯仓颉应用侧：订阅解析、内核接口层、VPN 会话编排，外加一个 DevEco 工程壳
（`build-profile.json5` / `hvigorfile.ts` / `oh-package.json5`）。

## 包与边界

| 包 | 位置 | 与内核的关系 |
| --- | --- | --- |
| `kernel_api` | `kernel_api/` | **唯一边界**：应用只经这里碰内核生命周期与运行时信息，接口文档在 `kernel_api/src/core_info.cj` |
| `clashic` / `clashic.subscription` / `clashic.kernel` / `clashic.vpn` | `src/` | 纯应用逻辑，不 import 内核模块 |

真正 import rc1 内核包的是 `adapter/`（生命周期）与 `core/`、`native/`（宿主/壳）；
`app-cj` 只依赖 `kernel_api` 抽象，这条边界是为了以后换 `perf/wave3` 时不扫全仓。

## 已验（本轮实测，2026-12-23）

```
cd app-cj && cjpm test
TOTAL: 141  PASSED: 141  FAILED: 0  SKIPPED: 0   （clashic.vpn 占大头，约 0.93 s）
```

- 尺子：Cangjie SDK 1.0.6（`cjc --version` = `1.0.6 (cjnative)`，target `x86_64-unknown-linux-gnu`）。
- 未验：HAP 打包与真机安装——需 DevEco（本机缺，见 `docs/MIGRATION.md` §5）。

## 1.0.6 语法的几条实测口径（本轮踩到的）

- 元组**没有** `._0` / `.0` 投影，只能 `let (a, b) = t` 解构；跨分支传结果请用两个显式变量。
- `match` 的分支必须写 `case`，且分支体不能是 `{ ... }` 块（会被当 lambda 解析）；
  单语句直接 `case X => stmt`，多语句换行缩进。
- `for (r in s)` 与 `s[i]` 的元素是 **UInt8**（字节），没有字符字面量 ⇒ 比较写 `== UInt8(32)`。
- `String` 有 `trimAscii()`，**没有** `trim()`。
- `indexOf` 返回 `Option<Int64>` ⇒ 用 `if (let Some(i) <- s.indexOf(":"))`，不要拿 `-1` 判不存在。
- 构造体具名实参要参数声明成 `name!:`；否则按位置传参。
