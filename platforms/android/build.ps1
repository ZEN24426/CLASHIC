param(
    [string]$OutDir = "C:\Temp\CLASHIC-android-mvp"
)
$ErrorActionPreference = "Stop"

$projDir = $PSScriptRoot
$tcRoot = "C:\dev\toolchain\android"
$env:JAVA_HOME = "$tcRoot\jdk17"
$env:ANDROID_HOME = "$tcRoot\sdk"
$env:ANDROID_SDK_ROOT = "$tcRoot\sdk"
$env:GRADLE_USER_HOME = "$tcRoot\gradle-home"
$env:PATH = "$env:JAVA_HOME\bin;$tcRoot\gradle\bin;$env:ANDROID_HOME\platform-tools;$env:PATH"

$ndkDir = "$tcRoot\sdk\ndk\27.3.13750724"
$cjRtLib = "$tcRoot\cangjie-android\cangjie\runtime\lib\linux_android_aarch64_cjnative"
$mutsumiDir = "$tcRoot\mutsumi-arm64"
$bridgeDir = "$tcRoot\quictls"
$cppSo = "$ndkDir\toolchains\llvm\prebuilt\windows-x86_64\sysroot\usr\lib\aarch64-linux-android\libc++_shared.so"

# Ensure cmake is installed in SDK (headless)
$cmakeDir = "$tcRoot\sdk\cmake\3.22.1"
if (-not (Test-Path $cmakeDir)) {
    & "$tcRoot\sdk\cmdline-tools\latest\bin\sdkmanager.bat" --sdk_root="$env:ANDROID_HOME" "cmake;3.22.1" | Out-Null
}

# Copy recursive NEEDED closure (.so) into jniLibs/arm64-v8a/
$jniLibs = Join-Path $projDir "app\src\main\jniLibs\arm64-v8a"
New-Item -ItemType Directory -Force -Path $jniLibs | Out-Null

$soList = @(
    "libmutsumi.so",
    "libquictlsbridge.so",
    "libboundscheck.so",
    "libcangjie-runtime.so",
    "libcangjie-std-binary.so",
    "libcangjie-std-collection.concurrent.so",
    "libcangjie-std-collection.so",
    "libcangjie-std-convert.so",
    "libcangjie-std-core.so",
    "libcangjie-std-crypto.digest.so",
    "libcangjie-std-env.so",
    "libcangjie-std-fs.so",
    "libcangjie-std-io.so",
    "libcangjie-std-math.so",
    "libcangjie-std-net.so",
    "libcangjie-std-overflow.so",
    "libcangjie-std-process.so",
    "libcangjie-std-random.so",
    "libcangjie-std-reflect.so",
    "libcangjie-std-regex.so",
    "libcangjie-std-sort.so",
    "libcangjie-std-sync.so",
    "libcangjie-std-time.so",
    "libcangjie-std-unicode.so",
    "libpcre2-8.so"
)

foreach ($name in $soList) {
    $src = $null
    foreach ($d in @($mutsumiDir, $bridgeDir, $cjRtLib)) {
        $cand = Join-Path $d $name
        if (Test-Path $cand) { $src = $cand; break }
    }
    if (-not $src) { throw "Missing required arm64-v8a .so: $name" }
    Copy-Item -Force $src (Join-Path $jniLibs $name)
}
# Note: libc++_shared.so is packaged automatically by Gradle via -DANDROID_STL=c++_shared

Push-Location $projDir
try {
    & "$tcRoot\gradle\bin\gradle.bat" --no-daemon assembleDebug
    if ($LASTEXITCODE -ne 0) { throw "Gradle assembleDebug failed: $LASTEXITCODE" }
} finally {
    Pop-Location
}

$apkSrc = Join-Path $projDir "app\build\outputs\apk\debug\app-debug.apk"
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$apkDst = Join-Path $OutDir "CLASHIC-android-arm64-debug.apk"
Copy-Item -Force $apkSrc $apkDst
Write-Output "BUILD_APK: OK -> $apkDst ($((Get-Item $apkDst).Length) bytes)"
