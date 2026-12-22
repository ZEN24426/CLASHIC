# 内部用途能力实验

这是**隔离的主机模型**，未接入 `socket_policy.go`、应用或 VPN，也不会创建或保护任何 socket。默认构建的 TUN 网段与回环例外没有被这个实验修复；连接必须继续禁用。

目的：对同一个 `172.19.0.2:53`，未知/普通出口要求 `protect`；仅向经过单独审查的 socket 创建现场签发不可由配置反序列化的私有一次性能力，且精确匹配颁发者、操作、网络和 IP:端口时，才返回 `internalException`。回环未知用途返回 `deny`，因为第一跳为本机不能证明另一进程的后续物理出口受保护。模型未改动默认应用，因此没有移除用户的本地代理能力；未来策略需明确提供安全支持而不能默默改变功能。

能力绝不能放进 TUN 输入、DNS relay、用户流量或代理链的可继承 `context`：当前 sing-tun 会将这些 context 向外部拨号继续传递。目标实现需要在经审核的具体内部 socket 构造处将能力保存在闭包内，只对该次操作使用，禁止通过 YAML、控制器、远端数据或地址匹配签发。模型中类型、颁发函数均不导出，一次尝试即消耗能力。即使能力匹配回环，它也不能认证监听进程，实际应用仍必须证明进程和 socket 所有权，防止本地端口争用或进程替换。

源码追踪发现当前 `sing-tun@v0.4.22/stack_system.go` 的 TUN 本地 TCP forwarder 用自己的 `net.ListenConfig` 创建监听，并非显式经过 mihomo `DefaultSocketHook`；DNS hijack 进入 resolver 后的外部上游仍须保护。`SocketControl` 没有用途参数；TCP 的 hook 包装丢弃 context、UDP `ListenConfig.Control` 无上下文、ICMP 路径另有接口。模型没有为这些真实调用链颁发能力。若没有完整身份贯通和故障处理，就不得将实验用于真实流量。

模型只处理 TCP/UDP 的 IP:端口格式，不覆盖 ICMP、FD 传递、第三方原生调用、系统 DNS、代理链、自定义 dialer、真实绑定或设备行为。`protect` 表示应由真实适配器执行可失败的系统保护，不表示保护已经成功。`internalException` 只代表模型中的一个已颁发能力，不代表端点可信或系统路由正确。监听/拨号的超时、生命周期和端口身份需另行设计。

```powershell
cd tools/trusted-intent
$env:GOCACHE = (Resolve-Path '../../research/gocache').Path
$env:GOPROXY = 'off'
& (Resolve-Path '../../research/bootstrap/go/bin/go.exe').Path test -count=50 ./...
```

主机测试覆盖相同 TUN 地址的普通/授权结果、127/8、IPv4-mapped 与 IPv6 回环、未指定地址、伪造配置、不同颁发者/端口/网络/操作、无效输入以及并发单次消费。当前机器未找到 GCC，未执行 Go race detector；并发测试不是形式化竞态证明。
