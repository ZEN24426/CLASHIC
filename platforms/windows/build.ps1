# build.ps1 - Builds clashic.exe and optionally assembles portable package
param(
    [string]$OutDir = (Join-Path $env:TEMP "CLASHIC-win-mvp"),
    [ValidateSet("auto", "msvc", "clang")]
    [string]$Compiler = "auto",
    [string]$ToolchainRoot = $(if ($env:CLASHIC_TOOLCHAIN_ROOT) { $env:CLASHIC_TOOLCHAIN_ROOT } else { "" }),
    [string]$CangjieRoot = "",
    [string]$OpenSslBinDir = "",
    [switch]$ShellOnly
)
$ErrorActionPreference = "Stop"

$WinDir = $PSScriptRoot
$RepoRoot = (Resolve-Path (Join-Path $WinDir "..\..")).Path
$CoreExe = Join-Path $RepoRoot "core\target\release\bin\main.exe"
$MainC = Join-Path $WinDir "main.c"

function Find-FirstExisting {
    param([string[]]$Candidates)
    foreach ($c in $Candidates) {
        if ($c -and (Test-Path $c)) { return $c }
    }
    return ""
}

# Resolve Cangjie SDK root
if (-not $CangjieRoot) {
    $CangjieRoot = Find-FirstExisting @(
        $env:CANGJIE_HOME,
        "C:\Program Files (x86)\Cangjie",
        "C:\cangjie-1.2.1\cangjie"
    )
}

# Resolve OpenSSL DLL directory
if (-not $OpenSslBinDir) {
    $sslCandidates = @()
    if ($ToolchainRoot) { $sslCandidates += (Join-Path $ToolchainRoot "openssl\bin") }
    $sslCandidates += "C:\Program Files\Git\mingw64\bin"
    $OpenSslBinDir = Find-FirstExisting $sslCandidates
}

# Resolve compiler (clang / msvc)
$ClangExe = ""
$VcVars = ""
if ($Compiler -eq "auto" -or $Compiler -eq "clang") {
    $clangCandidates = @()
    if ($ToolchainRoot) { $clangCandidates += (Join-Path $ToolchainRoot "llvm-mingw\bin\clang.exe") }
    $cmdClang = Get-Command clang.exe -ErrorAction SilentlyContinue
    if ($cmdClang) { $clangCandidates += $cmdClang.Source }
    $ClangExe = Find-FirstExisting $clangCandidates
}
if (($Compiler -eq "msvc") -or ($Compiler -eq "auto" -and -not $ClangExe)) {
    $VcVars = Find-FirstExisting @(
        "C:\Program Files\Microsoft Visual Studio\2022\Community\VC\Auxiliary\Build\vcvars64.bat",
        "C:\Program Files\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat",
        "C:\Program Files\Microsoft Visual Studio\2022\Professional\VC\Auxiliary\Build\vcvars64.bat",
        "C:\Program Files\Microsoft Visual Studio\2022\Enterprise\VC\Auxiliary\Build\vcvars64.bat",
        "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat"
    )
}

$SelectedCompiler = ""
if ($Compiler -eq "clang") {
    if (-not $ClangExe) { throw "clang.exe not found. Pass -ToolchainRoot or use -Compiler msvc." }
    $SelectedCompiler = "clang"
} elseif ($Compiler -eq "msvc") {
    if (-not $VcVars) { throw "VS 2022 vcvars64.bat not found. Pass -Compiler clang with -ToolchainRoot." }
    $SelectedCompiler = "msvc"
} else {
    if ($ClangExe) { $SelectedCompiler = "clang" }
    elseif ($VcVars) { $SelectedCompiler = "msvc" }
    else { throw "No C compiler found (tried clang.exe and VS 2022 vcvars64.bat)." }
}

if (-not $ShellOnly) {
    $missing = @()
    if (-not (Test-Path $CoreExe)) { $missing += "core binary: $CoreExe (run cjpm build in core/)" }
    $QuicDll = if ($ToolchainRoot) { Join-Path $ToolchainRoot "quictls\quictlsbridge.dll" } else { "" }
    if (-not $QuicDll -or -not (Test-Path $QuicDll)) { $missing += "quictlsbridge.dll (pass -ToolchainRoot pointing to dir containing quictls\quictlsbridge.dll)" }
    if (-not $OpenSslBinDir -or -not (Test-Path (Join-Path $OpenSslBinDir "libssl-3-x64.dll"))) { $missing += "libssl-3-x64.dll (pass -OpenSslBinDir)" }
    if (-not $OpenSslBinDir -or -not (Test-Path (Join-Path $OpenSslBinDir "libcrypto-3-x64.dll"))) { $missing += "libcrypto-3-x64.dll (pass -OpenSslBinDir)" }
    if ($missing.Count -gt 0) {
        Write-Error ("Missing required artifacts for full package:`n  - " + ($missing -join "`n  - ") + "`nTip: use -ShellOnly to build clashic.exe shell without core/DLLs.")
        exit 1
    }
}

# 1. Embed ui.html -> ui_html_gen.h
& (Join-Path $WinDir "embed_ui.ps1")

# 2. Prepare clean output directory
if (Test-Path $OutDir) { Remove-Item -Recurse -Force $OutDir }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

# 3. Compile pure C Win32 tray + HTTP shell
$OutExe = Join-Path $OutDir "clashic.exe"
Write-Output "COMPILER: $SelectedCompiler"
if ($SelectedCompiler -eq "clang") {
    & $ClangExe -O2 -mwindows `
        -I"$WinDir" `
        -o $OutExe `
        $MainC `
        -lws2_32 -lwininet -lwinhttp -lshell32 -luser32 -ladvapi32 -lole32 -lcrypt32
    if ($LASTEXITCODE -ne 0) { throw "clang failed exit=$LASTEXITCODE" }
} else {
    $ObjFile = Join-Path $OutDir "main.obj"
    $batCmd = "call `"$VcVars`" >nul && cl.exe /nologo /O2 /utf-8 /W3 /D_CRT_SECURE_NO_WARNINGS /D_WINSOCK_DEPRECATED_NO_WARNINGS /I`"$WinDir`" /Fo`"$ObjFile`" /Fe`"$OutExe`" `"$MainC`" /link /SUBSYSTEM:WINDOWS ws2_32.lib wininet.lib winhttp.lib shell32.lib user32.lib advapi32.lib ole32.lib crypt32.lib"
    cmd.exe /c $batCmd
    $rc = $LASTEXITCODE
    if (Test-Path $ObjFile) { Remove-Item -Force $ObjFile -ErrorAction SilentlyContinue }
    if ($rc -ne 0) { throw "msvc cl.exe failed exit=$rc" }
}

if ($ShellOnly) {
    Write-Output "BUILD_SHELL_ONLY: OK -> $OutExe"
    Get-Item $OutExe | Select-Object Name, Length | Format-Table -AutoSize
    exit 0
}

# 4. Copy core + required runtime DLLs
Copy-Item $CoreExe (Join-Path $OutDir "clashic-core.exe") -Force
Copy-Item (Join-Path $OpenSslBinDir "libssl-3-x64.dll") $OutDir -Force
Copy-Item (Join-Path $OpenSslBinDir "libcrypto-3-x64.dll") $OutDir -Force
Copy-Item (Join-Path $ToolchainRoot "quictls\quictlsbridge.dll") $OutDir -Force

# 5. Copy Cangjie runtime DLLs needed when running outside SDK envsetup
if ($CangjieRoot) {
    $CjRt = Join-Path $CangjieRoot "runtime\lib\windows_x86_64_cjnative"
    if (Test-Path $CjRt) {
        Get-ChildItem -Path $CjRt -Filter "*.dll" | ForEach-Object {
            Copy-Item $_.FullName $OutDir -Force
        }
    }
}

# 6. Minimal 3-line README
$readme = @(
    "1. Double-click clashic.exe to start CLASHIC in the system tray (no console window).",
    "2. Open Control Panel to paste a subscription URL (http/https) or raw Clash YAML, then switch nodes or toggle System Proxy.",
    "3. Choose 'Exit' from the tray menu to stop the core and automatically restore System Proxy."
) -join "`r`n"
[System.IO.File]::WriteAllText((Join-Path $OutDir "README.txt"), $readme, (New-Object System.Text.UTF8Encoding($false)))

Write-Output "BUILD_MVP: OK -> $OutDir"
Get-ChildItem -Path $OutDir -File | Select-Object Name, Length | Format-Table -AutoSize
