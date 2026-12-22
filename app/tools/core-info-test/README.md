# 只读核心信息接口主机测试

`core_info_test.c` 直接编译应用的 `clashic_core_info.c`，注入假的 N-API 和核心函数，检查版本字符串成功返回、转换失败时释放、核心返回空指针时抛错、属性定义和模块注册路径。它不加载 Go 共享库、不访问网络，也不证明鸿蒙设备上的 N-API、Go 初始化或 VPN 行为正确。

在项目根目录，用本机 SDK 的 LLVM 运行：

```powershell
$ndkBin = Join-Path $env:DEVECO_CLI_CLT_PATH 'sdk/default/openharmony/native/llvm/bin'
./tools/core-info-test/run-host-test.ps1 -LlvmBin $ndkBin
```

脚本在系统临时目录生成 freestanding Windows 测试程序，输出 `Core info injected host tests passed.` 表示这些注入场景通过。测试接口声明是最小替身，不替代真实 SDK ABI 校验。
