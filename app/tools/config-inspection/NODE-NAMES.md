# 本地节点名称提取

`libclashic_config_inspection.so` 提供 `getNodeNames(ArrayBuffer): Promise<string[]>`。它只适用于用户选定的 Clash YAML 文件，不下载、不保存，也不创建代理对象或 VPN。通过有界预检及实际 内核 raw decoder 后，接口只返回显示名，错误统一为固定文字。输入最多 256 KiB、1000 个节点、每名 512 UTF-8 字节、总名称 128 KiB；空名称、空白名称、重复名称、控制字符、非字符串、无节点或损坏文件均拒绝。不同名称对应不同原始节点；本接口不按地区分类，也不判定配置可连接。支持文件中节点的显式列表，不从 provider 获取节点。

N-API 与现有 `check` 使用同一并发门。节点名通过长度界定的二进制传递，原生复制的输入和临时编码会尽力清零；回调在环境已销毁时只释放自有资源。Go 字符串、垃圾回收器、ArkTS 字符串、系统和崩溃转储仍可能保留副本，不应声称彻底擦除。节点名本身可能包含个人信息，用户界面仅在本机显示，不应写日志或保存。页面退出后应放弃显示引用，不能保证擦除所有副本。Go 核心按需加载，依赖包初始化及后台任务的全部副作用仍未证明；和检查功能一样，不把解析结果用于开放连接门。

验证：`go test -race -tags no_tailscale,no_zerotier,no_fake_tcp ./clashic/configimport -run '^TestNodeNames'`，包含 82 个合成节点、重复/空/控制字符/长度/数量错误；`tools/config-inspection/node-names-napi.test.c` 覆盖二进制界限、格式异常和正常/空环境回调释放；SDK 26 NDK 对 N-API 源做了 OHOS arm64 `-fsyntax-only`。这些是主机和编译证据，不证明设备、真实文件或网络行为。
