# build.ps1 - Builds clashic.exe and assembles portable package into C:\Temp\CLASHIC-win-mvp\
param(
    [string]$OutDir = "C:\Temp\CLASHIC-win-mvp",
    [string]$ToolchainRoot = "C:\dev\toolchain",
    [string]$CangjieRoot = "C:\cangjie-1.2.1\cangjie"
)
$ErrorActionPreference = "Stop"

$WinDir = $PSScriptRoot
$RepoRoot = (Resolve-Path (Join-Path $WinDir "..\..")).Path
$Clang = Join-Path $ToolchainRoot "llvm-mingw\bin\clang.exe"
$CoreExe = Join-Path $RepoRoot "core\target\release\bin\main.exe"

if (-not (Test-Path $Clang)) { throw "clang.exe not found: $Clang" }
if (-not (Test-Path $CoreExe)) { throw "clashic-core binary not found: $CoreExe (build core first)" }

# 1. Embed ui.html -> ui_html_gen.h
& (Join-Path $WinDir "embed_ui.ps1")

# 2. Assemble clean output directory
if (Test-Path $OutDir) { Remove-Item -Recurse -Force $OutDir }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

# 3. Compile pure C Win32 tray + HTTP shell (-mwindows, no console popup)
$OutExe = Join-Path $OutDir "clashic.exe"
& $Clang -O2 -mwindows `
    -I"$WinDir" `
    -o $OutExe `
    (Join-Path $WinDir "main.c") `
    -lws2_32 -lwininet -lwinhttp -lshell32 -luser32 -ladvapi32 -lole32
if ($LASTEXITCODE -ne 0) { throw "clang failed exit=$LASTEXITCODE" }

# 4. Copy core + required runtime DLLs
Copy-Item $CoreExe (Join-Path $OutDir "clashic-core.exe") -Force
Copy-Item (Join-Path $ToolchainRoot "openssl\bin\libssl-3-x64.dll") $OutDir -Force
Copy-Item (Join-Path $ToolchainRoot "openssl\bin\libcrypto-3-x64.dll") $OutDir -Force
Copy-Item (Join-Path $ToolchainRoot "quictls\quictlsbridge.dll") $OutDir -Force

# 5. Copy Cangjie runtime DLLs needed when running outside SDK envsetup
$CjRt = Join-Path $CangjieRoot "runtime\lib\windows_x86_64_cjnative"
if (Test-Path $CjRt) {
    Get-ChildItem -Path $CjRt -Filter "*.dll" | ForEach-Object {
        Copy-Item $_.FullName $OutDir -Force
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
