# 内核更新验证参考原型

Schema 1 的签名输入采用受限的规范 JSON：UTF-8 无 BOM，顶层字段严格按 `verify.mjs` 中 `FIELDS` 顺序排列，序列化字节必须与 JavaScript `JSON.stringify` 的输出完全一致。它拒绝重复字段、额外空白和其他等价写法，避免各解析器对同一份签名内容作不同解释。签名方必须对最终字节签名；这是此实验协议的约束，并非通用 JSON 规范或已部署的更新服务。新增的测试包括对重复键、空白、BOM、数值写法的有效签名样本，确保即便签名有效也拒绝非规范输入。

本轮扩展：签名元数据包含兼容的 API 最低/最高版本与严格递增序号；验证调用方必须提供可信的 API 和序号高水位。`transaction-model.mjs` 仅用纯内存状态演示暂存、健康检查通过后切换、失败或未确认时回到原版本，且不降低序号高水位。当前 10 组测试通过。它不写文件、不实现持久化或实际中断恢复，也不提供受保护高水位；生产实现必须在尝试前将暂存记录和高水位作为原子事务持久化，并处理损坏、并发、断电、卸载重装和密钥轮换。仅凭此模型不能声称实际安装或恢复功能已完成。

## 官方分发路径核查

API 26 的 [`pluginBundleManager.installLocalPlugin`](https://developer.huawei.com/consumer/en/doc/harmonyos-references/js-apis-pluginbundlemanager/) 确实提供自分发插件安装，但要求 `ohos.permission.kernel.SUPPORT_LOCAL_PLUGIN`；[受限权限表](https://developer.huawei.com/consumer/en/doc/doccenter-capabilities/restricted-permissions/)将该权限限定于 PC/二合一设备及 system_basic。其[插件开发指南](https://developer.huawei.com/consumer/en/doc/harmonyos-guides/plugin-package)亦面向 PC/二合一。不能据此承诺普通手机应用可安装内核插件。

[应用内 HSP](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides-V13/in-app-hsp-V13/) 可包含原生库，但与宿主版本绑定、随应用发布；[按需模块 FAQ](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides-V5/store-faq-28-V5/)明确不支持单独上架或单独更新。[bm 工具](https://developer.huawei.com/consumer/en/doc/harmonyos-guides/bm-tool/)中的 quickfix 覆盖和插件安装属于 hdc shell 流程，不能证明手机应用能自行执行相同部署。可行的应用随版本签名分发是与原目标不同的替代方案；目前尚无经过验证的手机端独立内核更新方案。

本目录是 **Node.js 主机端参考代码和测试**，不属于应用运行时：它不下载、写入、安装或加载代码，也不证明 HarmonyOS 允许动态加载下载的可执行代码。没有生产公钥、可信发布地址或已验证的鸿蒙内核包；因此应用不能据此开启更新或启动内核。

运行：`node --test tools/update-verifier/verify.test.mjs`（从项目根目录）。测试使用临时生成的测试密钥与虚构地址。

验证器对原始 manifest 字节验证 Ed25519 签名，随后检查固定字段、系统目标、ABI、桥接协议版本、严格递增的稳定版本、HTTPS 可信来源与最终 URL 一致、包长度、SHA-256、签发及过期时间。信任锚和来源列表由受保护的应用配置提供，不得来自同一份未经认证的 manifest；签名覆盖包摘要及 URL。大小限制只适用于已传入的 Buffer，生产下载层还必须限制流量和响应大小，并在每次重定向前检查目标，避免先请求不可信地址。签名与摘要不能证明该包实际上可运行或符合平台政策。

要成为真实更新器，还需要至少：

1. 确认系统允许目标分发和加载方式，产出真正针对 HarmonyOS 的内核及 ABI/桥接合同，制定可信签名和密钥轮换方案。
2. 使用平台密码学接口实现和审查验证，流式下载至应用私有暂存区；处理取消、大小上限、磁盘不足和网络失败；避免软链接和路径穿越。
3. 完成签名、摘要、版本与兼容性验证及可加载性检查后，以可恢复事务切换活动版本，保留已知可用版本；持久化防回退高水位。异常退出后恢复到已知可用状态。每次使用前防止文件被替换；不让测试失败损坏旧版本。
4. 处理可信时间、密钥撤销、密钥轮换、签名元数据重放/冻结与应用卸载重装后的回退问题。示例的本地时钟和传入的 `installedVersion` 不提供安全持久化或可信时间。
5. 在真实设备上验证中断恢复、损坏文件、版本回退、应用升级和平台许可。原型最后一个测试仅证明纯函数失败不修改传入字节，**不是**安装事务或崩溃恢复测试。

此代码仅作为可复核的协议草图：目前既没有完整的更新协议，也没有真实下载、安装、回滚或应用侧接入。
