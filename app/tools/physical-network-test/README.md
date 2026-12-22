# 物理网络选择器宿主测试

在项目根目录执行 `node app/tools/physical-network-test/run.mjs`。运行器从核心 `socket_ohos.go` 提取实际的 C 选择函数，通过模拟的网络信息 API 测试普通 Wi-Fi、同时声称 NOT_VPN 却含 VPN 和物理 bearer 的矛盾数据、另一物理网络的回退、权限失败及列表长度异常。测试可离线运行，无需设备或鸿蒙运行时。

将 `CC` 设置为宿主 Clang 或 GCC 可执行文件可选择编译器。默认在 Windows x64 或 ARM64 上使用 `DEVECO_SDK_HOME`（也可从 `DEVECO_STUDIO_HOME` 或 `DEVECO_HOME` 推导）中的 DevEco Clang 和 LLD，因此可以在没有 Windows SDK 头文件的开发机上运行。找不到该工具链时，从 `PATH` 依次查找 `cc`、`clang`、`gcc`。失败提示中的编号对应 `selector.test.c` 中的用例顺序，从 1 开始。

修复前两个矛盾数据用例选择了混有 VPN bearer 的网络；修复后均通过。SDK API 26 本机头文件列有 VPN bearer，且 `GetAllNets` / `GetNetCapabilities` 需要 `ohos.permission.GET_NETWORK_INFO`；`BindSocket` 绑定指定网络。此能力筛选及成功返回仍不能证明设备上路由或所有出站行为正确。

核心已移除网络句柄缓存，每次新 socket 都重新选择；选择失败或首次绑定失败会立即向调用方返回错误，不在同一 fd 上重试。`physical_binding.go` 与 `physical_binding_test.go` 的注入式测试分别模拟网络变更、失效候选和绑定失败，不执行鸿蒙接口。选择与绑定之间仍有时序窗口；实际切网、句柄复用、DNS、其他进程和自定义拨号器的路径尚未验证。不要据此开放 VPN 启动门控；此修改必须重新构建核心后才进入应用。
