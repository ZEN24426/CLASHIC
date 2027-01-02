# mutsumi-runtime (Android AAR 骨架)

轻量化 Android AAR 封装骨架：不执行 Gradle/交叉编译，不提交 `.so`/`.aar` 二进制。
与鸿蒙 HAR 共用同一套 11 符号 `mutsumi_cj_*` C ABI 与扁平 JSON 直启契约。

## 目录

- `build.gradle.kts`：Android Library 最小配置（namespace `com.clashic.mutsumi.runtime`）。
- `src/main/AndroidManifest.xml`：最小清单（仅 INTERNET 权限）。
- `src/main/java/com/clashic/mutsumi/runtime/MutsumiRuntime.kt`：Kotlin 封装，三档模式
  `embedded` / `external_proxy` / `direct`，支持扁平 JSON 与 YAML、状态/错误查询、退后台收缩。
- `src/main/cpp/include/mutsumi_embed.h`：只读 11 符号 ABI 契约。
- `src/main/cpp/include/mutsumi_runtime_jni.h`：JNI 头文件，函数表与本机库 dlopen/dlsym
  解析的 11 个 `mutsumi_cj_*` 符号一一对齐。
- `consumer-rules.pro`：保留 JNI 桥类与 native 方法名。
- `package-aar.sh`：本地已构建产物打包 AAR 的轻量脚本（不触发构建）。

## 接入步骤

1. 用宿主工程编译生成 `classes.jar` 与各 ABI 的 `libmutsumi_runtime.so`
   （由 JNI 桥按 `mutsumi_runtime_jni.h` 实现，运行时 `dlopen("libclashic_core.so")`
   并用 `dlsym` 解析 11 个符号，不新增/删除 ABI 符号）。
2. 把核心动态库与 JNI 库放入 `src/main/jniLibs/<abi>/` 或打包阶段传入 `package-aar.sh`。
3. 在应用代码中：

```kotlin
val rt = MutsumiRuntime(RuntimeMode.EMBEDDED)
rt.create()
val rc = rt.startFlat("""{"protocol":"vless","server":"example.com","port":443,"uuid":"***","mixedPort":7890}""", 1)
val statusJson = rt.statusJson()
```

4. 生命周期状态机与错误码与 HAR 一致：
   `STOPPED -> STARTING -> RUNNING -> RELOADING -> STOPPING -> FAILED`；
   `E_OK=0`、`E_INVALID_STATE=1001`、`E_INVALID_CONFIG=1002`、`E_PORT_IN_USE=1003`、
   `E_LOOP_DETECTED=1004`、`E_START_FAILED=1005`、`E_INTERNAL=1099`。
5. `onBackground()` 调用 `shrinkMemory()` 触发退后台内存收缩。
6. 打包示例（仅组装已有产物）：

```sh
./package-aar.sh /path/to/classes.jar /path/to/jniLibs mutsumi-runtime.aar
```
