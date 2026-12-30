# raana Clash 兼容翻译契约 v1.0

本契约定义 `mutsumi` 内核中「小猫翻译器（`raana`）」双模块的架构边界、Clash YAML 兼容矩阵、结构化诊断报告 Schema 及后续准入规则。所有条目严格对应当前仓内真实实现，不虚标未实现协议。

---

## 1. 模块分层边界与无环 DAG

`raana` 收口于 `modules/raana/` 目录下，拆分为两个独立工作区模块，严格禁止循环依赖：

```text
Layer 0: raana_pal (modules/raana/pal)
         └── 依赖: []（零内部仓库依赖）
             ├── errno_bionic.cj / errno_glibc.cj  (OS errno 隔离)
             ├── host.cj                           (protect_fd / log_hook / system DNS / network epoch)
             └── version.cj                        (RAANA_PAL_VERSION)

Layer 1: mutsumi_base (incl. win_net)
         ├── mutsumi_log
         ├── mutsumi_schema
         └── mutsumi_core / mutsumi_inbound / mutsumi_outbound / mutsumi_proto / mutsumi_contract

Layer 2: raana_clash (modules/raana/clash)
         └── 依赖: [mutsumi_base, mutsumi_log, mutsumi_schema]
             ├── ir.cj         (ClashIR / GeneralIR / ProxyIR / ProxyGroupIR / DnsIR / TunIR / SnifferIR / HostEntryIR)
             ├── ir_parser.cj  (单遍直出强类型解析器，零整文档 Any 树，零 structure.Decoder)
             ├── report.cj     (TranslationReport / SkippedProxyReport / PrunedGroupReport + JSON 序列化)
             ├── compat.cj     (BOM/CRLF 清洗、旧别名映射、策略组裁剪辅助)
             └── version.cj    (RAANA_CLASH_VERSION)

Layer 3: mortis_ctl (modules/mortis_ctl)
         └── 依赖: [..., raana_pal, raana_clash]
             ├── config/rawconfig.cj  (主链直调 raana_clash.parseClashIR，原子缓存最新 TranslationReport)
             ├── hub/route/route.cj   (暴露 GET /raana/report 与扩展 GET /version)
             └── embed/runtime.cj     (mutsumi_cj_status_json 透出 skipped_proxies / pruned_groups 计数)
```

**职责红线：**
- `raana_pal` 严禁依赖任何内部仓库模块（如 `mutsumi_base`、`mutsumi_core`）。
- `raana_clash` 严禁被底层模块反向依赖；所有 Clash YAML 方言兼容逻辑只允许留在 `raana_clash`。
- `mutsumi_core` / `mortis_ctl` 不得再引入整文档 `Map<String, Any>` 或 `structure.Decoder` 解析 Clash 配置。

---

## 2. 兼容策略矩阵

### 表 A：原生支持

| 类别 | 当前真实支持范围 |
|---|---|
| 顶层通用字段 | `port`、`socks-port`、`redir-port`、`tproxy-port`、`mixed-port`、`allow-lan`、`bind-address`、`mode`、`log-level`、`ipv6`、`unified-delay`、`tcp-concurrent`、`find-process-mode`、`external-controller`、`external-controller-tls`、`external-controller-unix`、`secret`、`interface-name`、`routing-mark` |
| 规则与策略组 | `rules`（块序列与行内 `[...]`）、`proxy-groups`（`select` / `url-test` / `fallback` / `load-balance` 等，含 `name` / `type` / `proxies` / `use` / `url` / `interval` / `tolerance` / `lazy` / `strategy` / `hidden`） |
| 节点强类型头 | `name`、`type`、`server`、`port`、`network`、`tls`、`udp`、`sni` / `servername`、`skip-cert-verify`、`uuid`、`password`、`cipher`（其余协议扩展字段按单节点最小局部 `extras` 透传给 `mutsumi_outbound` 工厂） |
| 网络子段 | `dns`（`enable` / `ipv6` / `listen` / `enhanced-mode` / `fake-ip-range` / `fake-ip-range6` / `respect-rules` / `use-hosts` / `use-system-hosts` / `ipv6-timeout` / `default-nameserver` / `nameserver` / `fallback` / `fake-ip-filter`）、`tun`（`enable` / `stack` / `device` / `auto-route` / `auto-redirect` / `auto-detect-interface` / `mtu` / `strict-route` / `dns-hijack`）、`sniffer`（`enable` / `force-dns-mapping` / `parse-pure-ip` / `override-destination` / `force-domain` / `skip-domain`）、`hosts` |
| 代理工厂装配 | 由下游 `mutsumi_outbound` 按现有协议工厂接收单节点字段；`raana_clash` 不硬编码伪造未实现的出站协议 |

### 表 B：自动归一化 / 降级

| 输入特征 | 归一化行为 |
|---|---|
| UTF-8 BOM（`0xEF 0xBB 0xBF`） | 自动剥离后再解析 |
| Windows CRLF（`\r\n`） | 统一归一化为 LF（`\n`） |
| 旧版顶层别名 | `Proxy` → `proxies`；`Proxy Group` / `proxy_groups` → `proxy-groups`；`Rule` → `rules` |
| 下划线风格字段 | `mixed_port` → `mixed-port`；`external_controller` → `external-controller`；`allow_lan` → `allow-lan`；`log_level` → `log-level` |
| 大小写与引号 | 顶层别名、协议 `type`、`network`、`mode`、`log-level`、策略组 `type` 统一转小写；标量首尾成对单/双引号自动剥离 |
| 弱类型标量 | 字符串形式端口号（如 `"443"`）自动解析为整数；布尔值支持 `true/false/yes/no/on/off/1/0`（大小写不敏感） |
| 注释与空行 | 忽略 `#` 行内注释、空行、`---`、`...` 文档分隔符 |

### 表 C：容错跳过与清洗

| 场景 | 处置规则 |
|---|---|
| `vless` + `network: xhttp` 或 `splithttp` | 在 `raana_clash` 阶段直接跳过，记入 `report.skipped_proxies` 与 `warnings`，绝不熔断整份订阅 |
| 其他下游 `ParseProxy` 不支持的协议或残缺节点（未知 `type`、缺 `server`、非法 `port` 等） | 在 `mortis_ctl/src/config/config.cj` 捕获 `ParseProxy` 错误后跳过该节点并记 warn 日志，继续加载其余合法节点 |
| 策略组引用了被跳过节点 | 自动从该组 `proxies` 中剔除对应节点名，并记入 `report.pruned_groups`（`removed_proxies`） |
| 策略组剔除后变为空组 | 自动回退写入 `["DIRECT"]`，并在报告中置 `fallback_direct: true` |
| 空配置 / age 加密配置 / 语法错误（空键或未闭合 `[`） | 直接返回明确错误（fail-closed），不破坏当前正在运行的会话 |

---

## 3. 控制面输出契约

### `GET /raana/report`（`TranslationReport` JSON）

```json
{
  "total_proxies": 2,
  "accepted_proxies": 1,
  "skipped_proxies": [
    {
      "index": 1,
      "name": "bad-xhttp",
      "type": "vless",
      "reason": "vless outbound network xhttp is not supported"
    }
  ],
  "pruned_groups": [
    {
      "group_name": "ONLY-DIRTY",
      "removed_proxies": 1,
      "fallback_direct": true
    }
  ],
  "warnings": [
    "[raana_clash] skip unsupported proxy 1 (bad-xhttp): vless outbound network xhttp is not supported"
  ],
  "parse_duration_us": 120
}
```

- 未加载配置时返回全零空报告（`total_proxies: 0`, `accepted_proxies: 0`, `skipped_proxies: []`, `pruned_groups: []`, `warnings: []`, `parse_duration_us: 0`）。
- 所有字符串字段均经过严格 JSON 转义（`"`、`\`、`\n`、`\r`、`\t` 及 `< 0x20` 控制字符）。
- `mutsumi_cj_status_json` 同步附加向后兼容摘要字段 `"skipped_proxies": N`、`"pruned_groups": M`。

### `GET /version`（向后兼容扩展）

```json
{
  "meta": true,
  "version": "<core-version>",
  "raana": "1.0.0",
  "components": {
    "mutsumi": "1.0.0",
    "mortis": "1.0.0",
    "raana_pal": "1.0.0",
    "raana_clash": "1.0.0"
  }
}
```

既有顶层字段 `meta`、`version` 名称与类型保持不变。

---

## 4. 后续脏订阅兼容规则准入准则

1. **单一改动面**：新的 Clash YAML 方言归一化、别名映射与已知不支持节点跳过规则**只能**添加在 `modules/raana/clash/` 中，严禁污染 `mutsumi_core`、`mutsumi_outbound` 或 `mortis_ctl`。
2. **必须配回归单测**：每新增一条兼容或跳过规则，必须在 `modules/raana/clash/src/dirty_subscription_regression_test.cj` 补充对应测试用例并全绿通过。
3. **报告可观测**：任何节点跳过或策略组裁剪动作都必须同步写入 `TranslationReport`，禁止静默吞错。
4. **零破坏红线**：不得破坏 `raana_pal` 的零内部依赖约束、11 个 `mutsumi_cj_*` C ABI 签名或 `GET /version` 既有字段。
