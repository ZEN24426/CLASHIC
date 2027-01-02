# CLASHIC MCP Server (`clashic-core mcp`)

`clashic-core mcp` 是内置于 `core/` 的零外部依赖纯仓颉 stdio MCP（Model Context Protocol）子命令。它通过标准输入/输出（JSON-RPC 2.0）为支持 MCP 的 AI 客户端提供对**本机回环** `external-controller` REST 控制面的受控观测与运维能力，不侵入 `mutsumi` 数据面核心。

- **协议版本**：`2024-11-05`
- **服务标识**：`clashic-core-mcp` `2.2.0`
- **传输方式**：`stdio`（`stdin` 逐行接收 JSON-RPC 2.0 请求，`stdout` 仅输出合法单行 JSON-RPC 帧）

---

## 启动参数与环境变量

```sh
clashic-core mcp [--controller <url>] [--secret <token>] [--allow-reload]
```

| 参数 | 环境变量 | 默认值 | 说明 |
| --- | --- | --- | --- |
| `--controller <url>` / `--controller=<url>` | `CLASHIC_MCP_CONTROLLER` | `http://127.0.0.1:9090` | 仅允许字面回环 IP（`127.0.0.1` / `::1`）或字面 `localhost`，拒绝外网地址与 DNS 解析。 |
| `--secret <token>` / `--secret=<token>` | `CLASHIC_MCP_SECRET` | 空 | 控制面 Bearer Token；不会出现在工具响应中。 |
| `--allow-reload` | — | 关闭 | 显式开启 `clashic_reload_config` 写入闸门。 |

> 命令行参数优先级高于环境变量。

---

## 工具速查表（共 14 个）

| 工具名 | 属性 | 参数 | 说明 |
| --- | --- | --- | --- |
| `clashic_get_status` | 只读 | 无 | 聚合 `GET /version` 与受限窗口 `GET /memory` NDJSON 流；真实 RSS 优先取第 2 行（最新采样，首行现已实时）。 |
| `clashic_list_proxies` | 只读 | `limit`（1–500，默认 `200`） | 调用 `GET /proxies` 并按键名排序做确定性截断。 |
| `clashic_delay_test` | 只读 | `name`（必填）、`url`（默认 `https://www.gstatic.com/generate_204`）、`timeout_ms`（500–30000，默认 `5000`） | 调用 `GET /proxies/{name}/delay?url=&timeout=`，单位为毫秒。 |
| `clashic_list_connections` | 只读 | `limit`（1–500，默认 `100`）、`host_filter`（可选，忽略大小写子串） | 调用 `GET /connections`；出帧前先剥离 `metadata.inboundUser` 与 `metadata.processPath` 再脱敏。 |
| `clashic_tail_logs` | 只读 | `level`（`debug\|info\|warning\|error\|silent`）、`max_lines`（1–200，默认 `50`）、`wait_ms`（200–10000，默认 `3000`） | 仅采样实时窗口内的 `GET /logs?format=structured`（`window_only: true`，无历史回放；空窗返回 `count: 0`、`isError: false`）。 |
| `clashic_get_raana_report` | 只读 | 无 | 调用 `GET /raana/report`，返回订阅翻译与跳过节点报告。 |
| `clashic_validate_config` | 只读（零网络） | `path`（绝对路径，上限 4 MiB）或 `yaml`（内联 YAML） | 进程内预检解析 YAML 并返回翻译报告，不触发网络请求或重载。 |
| `clashic_match_rule` | 只读（零拨号） | `host` / `dst_ip`（至少填其一）、`dst_port`（默认 `443`）、`network`（`tcp\|udp`，默认 `tcp`）、`src_ip`、`process` | 调用 `POST /rules/match` 做纯只读规则干跑诊断，返回 `mode`、`matched`、`rule_type`、`rule_payload`、`adapter` 与展开策略链 `chain`。 |
| `clashic_group_delay_test` | 只读触网 | `name`（必填，策略组名）、`url`（默认 `https://www.gstatic.com/generate_204`）、`timeout_ms`（500–30000，默认 `5000`）、`expected`（可选状态码表达式） | 调用 `GET /group/{name}/delay` 批量测速策略组，按节点名升序返回延迟映射。 |
| `clashic_select_proxy` | 受控写 | `group`（必填）、`node`（必填） | 调用 `PUT /proxies/{group}`（请求体 `{"name": node}`）。 |
| `clashic_set_mode` | 受控写 | `mode`（必填：`rule\|global\|direct`） | 调用 `PATCH /configs`（请求体 `{"mode": mode}`）。 |
| `clashic_close_connections` | 受控写 | `id`（可选） | 传 `id` 时 `DELETE /connections/{id}`；省略时 `DELETE /connections` 关闭全部连接。 |
| `clashic_reload_config` | 双闸受控写 | `path`（上限 4 MiB）或 `yaml`、`force`（可选布尔） | 需同时满足 `--allow-reload` **且** 进程内 `config.Parse` 预检通过，才发送 `PUT /configs[?force=true]`。 |
| `clashic_diagnose` | 只读（规则干跑零拨号） | 可选 `host`（默认 `www.gstatic.com`）/`dst_ip`/`dst_port`（默认 443）/`network`（默认 `tcp`）/`src_ip`/`process` | 单次串行聚合 `GET /version`、`/memory`、`/proxies`（各分组当前节点与最近延迟历史）、`/connections`（活跃连接数与上下行总量）及 `POST /rules/match` 规则干跑，输出结构化健康摘要（高内存 / 空代理 / 连接堆积 / 子项缺失降级由 `health.status` 与 `health.flags` 标出）。 |

---

## 安全护栏

1. **Loopback-only 防 SSRF**：`--controller` 必须是字面回环 IP 或字面 `localhost`，绝不执行 DNS 查询，杜绝 DNS rebinding 与外网 SSRF。
2. **28 键递归脱敏 + 值级擦除**：
   - 大小写不敏感匹配 28 个敏感键（`password`、`uuid`、`public-key`、`short-id`、`token`、`private-key`、`psk`、`auth`、`secret`、`obfs-password`、`protocol-param`、`obfs-param`、`private-key-passphrase`、`authorization`、`proxy-authorization`、`cookie`、`set-cookie`、`x-api-key`、`x-auth-token`、`x-token`、`x-access-token`、`api-key`、`x-secret`、`authentication`、`certificate`、`auth-str`、`client-fingerprint`、`fingerprint`），命中即整值替换为 `[REDACTED]`；
   - 普通字符串再经 `raana_clash.redactSensitiveText` 擦除内嵌 UUID 与公网 IP，并抹除配置的 `secret` 字面量；
   - `clashic_list_connections` 先剥离 `metadata.inboundUser` 与 `metadata.processPath`。
3. **`stdout` 纯净守卫**：进入 MCP 子命令即把 `mutsumi_log` 设为 `SILENT`，防止日志污染 JSON-RPC 帧流。
4. **硬资源上限**：
   - REST 响应体上限：**2 MiB**（`mcpMaxBodyBytes`）
   - HTTP 响应头上限：**64 KiB**（`mcpMaxHeadBytes`）
   - 配置文件/预检上限：**4 MiB**（`mcpMaxConfigBytes`）
   - 流式单行上限：**8 KiB**（`mcpMaxLineBytes`）

---

## 客户端配置示例

适用于 Claude Desktop、Qoder 及任何支持 stdio 的通用 MCP 客户端（请将 `<path-to-clashic-core>` 与 `<your-controller-secret>` 替换为本机实际值）：

```json
{
  "mcpServers": {
    "clashic": {
      "command": "<path-to-clashic-core>",
      "args": ["mcp", "--controller", "http://127.0.0.1:9090"],
      "env": {
        "CLASHIC_MCP_SECRET": "<your-controller-secret>"
      }
    }
  }
}
```

如需允许 AI 客户端通过预检后重载配置，可在 `args` 中追加 `"--allow-reload"`。
