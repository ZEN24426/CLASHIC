# 订阅地址迁移：离线策略与事务实验

代码位于 `entry/src/main/ets/subscription/SubscriptionMigration.ts`。它未接入界面、未包含生产订阅存储、网络传输或鸿蒙 URL 解析适配器，不能下载订阅或宣称已完成持久化。没有真实订阅数据参与测试。

策略仅允许 HTTPS 和校验过的公共域名形式；禁止 userinfo、IP 字面量、单标签、本地域名、降级、片段及含歧义的 URL。每跳均使用手动重定向；对跨源或目标包含 query 的跳转，要求事先批准**规范化完整目标 URL**。批准列表本身可能包含令牌，生产实现必须保密；展示提示只能显示规范化的来源和目标域名及端口，不能显示完整 URL、路径、query 或凭据。这里尚无授权界面。

最终 HTTP 200 且内容验证成功时才提交内容。只有整条重定向链均为 301/308 才将地址迁移到最终地址；链中出现 302/303/307 时保留原地址。失败不改原地址或内容。不会读取或相信任何自定义迁移 header；对固定版本上游没有确认支持该行为。来源与目标 URL 不写进错误信息。

`ProfileStore.begin` 和 `commit` 是强约束接口，生产实现必须使用所有写者共用的原子事务：开始更新时持久推进同 profile 的版本，提交时将版本校验、地址和内容更新合为一个持久事务；手工修改、删除及授权变更也要推进版本。否则旧响应可能覆盖新数据。本目录的 Node 文件存储仅为单进程合成测试工具，不提供跨进程锁、断电持久性或敏感数据加密。

`SafeTransport` 是尚未实现的可信边界。它必须每跳在连接前验证全部 DNS 结果为全球可路由地址并绑定验证后的地址，保持原始主机名的 TLS 验证与 SNI；不得自动重定向、使用代理、cookie、环境凭据或额外 header，并须流式限制响应大小。普通 DNS 预查后再按域名连接不能防 DNS 重绑定。适配器做不到这些条件时必须在联网前拒绝。策略层不能凭适配器自报的布尔值证明上述保证。SDK `maxRedirects=0` 接口是否能读取每跳状态和 Location 尚需设备验证。

`UrlParser` 必须有 WHATWG 兼容且经过安全测试的实现；Node 测试显式注入 WHATWG URL，本机 SDK 的 `@ohos.url` / `@kit.ArkTS` 适配尚未实现或验证。应用构建、平台运行、跨进程事务、真实网络、DNS 重绑定和设备持久性未验证；无生产安全适配器时不得运行迁移。

`idna-corpus.json` 是一组不含真实订阅的离线兼容样例，覆盖 Unicode、A-label、百分号编码主机、全角字符、拒绝不合法标签及 IP；`idna-corpus.test.mjs` 只用 Node WHATWG URL 检查参考预期。未来 HarmonyOS 适配器应独立运行完整语料并对比 `hostname`、`origin`、`href` 及拒绝结果，另须补充标准一致性、路径和查询、控制字符、双向文本及版本差异测试。这组样例不证明 IDNA 完整合规。

本机 API 26 SDK 声明 `connection.getDnsAscii(host, USE_STD3_ASCII_RULES)`（API 23）可转码并检查 STD3，但未明确保证与 WHATWG URL 所用 IDNA 映射、版本和错误处理一致。不能仅凭转换成功把结果当作同一来源，也不能在未经验证时将平台 `URL.parseURL` 的百分号编码主机直接交给这一策略。尤其必须确认 `faß.example` 与 `fass.example` 不会被误合并，且无效 A-label 不被悄然接受；在缺少证据时拒绝相关输入，不能尝试靠反复转码修复。另有本机 FAQ 提醒 `URL.parseURL` 查询参数的 `+` 语义可能发生变化；订阅 token 需保留原始 URL 表示并验证重定向、精确授权及运输层的一致性，不应使用查询参数解码再重编码。

测试（Node 24，从项目根目录执行）：

```powershell
node --test tools/subscription-migration/*.test.mjs
```
