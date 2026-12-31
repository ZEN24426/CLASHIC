# build.ps1 - One-click CLASHIC Windows build.
#
# Bare invocation builds everything and assembles a self-contained dist folder:
#   powershell -ExecutionPolicy Bypass -File platforms\windows\build.ps1
#
#   1. locate MSVC (vswhere -> vcvars64), the Cangjie SDK and an OpenSSL 4.x/3.x dev pair
#   2. build third_party\quictls\quic_tls_bridge.c  -> quictlsbridge.dll (+ export gate)
#   3. cjpm build --release in core/                -> clashic-core.exe
#   4. compile platforms\windows\main.c             -> clashic.exe
#   5. copy clashic.exe + clashic-core.exe + quictlsbridge.dll + every non-system runtime DLL
#      discovered by recursively scanning dumpbin /DEPENDENTS
#
# Nothing outside the gitignored build-win\ tree is written, and no machine-wide
# environment variable is touched (LIBRARY_PATH / PATH are injected per child process only).
param(
    [string]$OutDir = "",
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
$BuildRoot = Join-Path $RepoRoot "build-win"
$ObjDir = Join-Path $BuildRoot "obj"
$LibDir = Join-Path $BuildRoot "lib"
$BridgeDir = Join-Path $BuildRoot "bridge"
$LogDir = Join-Path $BuildRoot "logs"
if (-not $OutDir) { $OutDir = Join-Path $BuildRoot "dist" }

$CoreDir = Join-Path $RepoRoot "core"
$CoreExe = Join-Path $CoreDir "target\release\bin\main.exe"
$MainC = Join-Path $WinDir "main.c"
$BridgeC = Join-Path $RepoRoot "third_party\quictls\quic_tls_bridge.c"

# The bridge must export every qh_tls_* the kernel declares (verify-bridge.sh checks the same
# set on Linux). qh_tls_new_client_with_ca is the marker of the CA-injecting build: an older DLL
# loads fine but kills the core at TLS client setup, so it is asserted explicitly.
$BridgeRequiredExports = 16
$BridgeMarkerExport = "qh_tls_new_client_with_ca"

function Die { param([string]$Message) throw $Message }

function Find-FirstExisting {
    param([string[]]$Candidates)
    foreach ($c in $Candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) { return $c }
    }
    return ""
}

function Step { param([string]$Message) Write-Output "==> $Message" }

# ---------------------------------------------------------------- toolchain discovery

$VcVars = ""
$VcEnv = @{}

function Find-VcVars64 {
    $vswhere = Find-FirstExisting @(
        "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe",
        "${env:ProgramFiles}\Microsoft Visual Studio\Installer\vswhere.exe"
    )
    if ($vswhere) {
        $installed = @(& $vswhere -latest -prerelease -products * `
            -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 `
            -property installationPath 2>$null | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
        foreach ($root in $installed) {
            $bat = Join-Path $root "VC\Auxiliary\Build\vcvars64.bat"
            if (Test-Path -LiteralPath $bat) { return $bat }
        }
        $found = @(& $vswhere -latest -prerelease -products * -find "VC\Auxiliary\Build\vcvars64.bat" 2>$null |
            ForEach-Object { "$_".Trim() } | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
        if ($found.Count -gt 0) { return $found[0] }
    }
    return Find-FirstExisting @(
        "C:\Program Files\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat",
        "C:\Program Files\Microsoft Visual Studio\2022\Community\VC\Auxiliary\Build\vcvars64.bat",
        "C:\Program Files\Microsoft Visual Studio\2022\Professional\VC\Auxiliary\Build\vcvars64.bat",
        "C:\Program Files\Microsoft Visual Studio\2022\Enterprise\VC\Auxiliary\Build\vcvars64.bat",
        "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat"
    )
}

# Run one command line through cmd.exe with both streams captured to a log file. Windows PowerShell
# turns a native command's stderr into error records under 2>&1 (and aborts with ErrorActionPreference
# Stop), so redirection happens inside cmd.exe instead. By default the x64 dev environment is sourced
# for that one child process (pass -NoVcVars for tools that carry their own environment); the machine
# and the parent process stay untouched.
function Invoke-Vc {
    param([string]$CmdLine, [string]$LogName, [switch]$NoVcVars)
    $logPath = Join-Path $LogDir $LogName
    $prefix = if (-not $NoVcVars -and $VcVars) { "call `"$VcVars`" >nul 2>&1 && " } else { "" }
    $full = "${prefix}$CmdLine > `"$logPath`" 2>&1"
    & cmd.exe /c $full | Out-Null
    $rc = $LASTEXITCODE
    $text = @()
    if (Test-Path -LiteralPath $logPath) { $text = @(Get-Content -LiteralPath $logPath | ForEach-Object { "$_" }) }
    return [pscustomobject]@{ Rc = $rc; Text = $text; Log = $logPath }
}

function Get-VcVarsEnv {
    param([string]$Bat)
    $map = @{}
    $raw = @(& cmd.exe /c "call `"$Bat`" >nul 2>&1 && set" | ForEach-Object { "$_" })
    foreach ($line in $raw) {
        $i = $line.IndexOf("=")
        if ($i -gt 0) { $map[$line.Substring(0, $i)] = $line.Substring($i + 1) }
    }
    return $map
}

$ClangExe = ""
if ($Compiler -eq "auto" -or $Compiler -eq "clang") {
    $clangCandidates = @()
    if ($ToolchainRoot) { $clangCandidates += (Join-Path $ToolchainRoot "llvm-mingw\bin\clang.exe") }
    $cmdClang = Get-Command clang.exe -ErrorAction SilentlyContinue
    if ($cmdClang) { $clangCandidates += $cmdClang.Source }
    $ClangExe = Find-FirstExisting $clangCandidates
}
if (($Compiler -eq "msvc") -or ($Compiler -eq "auto" -and -not $ClangExe) -or (-not $ShellOnly)) {
    $VcVars = Find-VcVars64
}

if ($Compiler -eq "clang") {
    if ($ShellOnly) {
        if (-not $ClangExe) { Die "clang.exe not found. Pass -ToolchainRoot or use -Compiler msvc." }
    } elseif (-not $VcVars) {
        Die "-Compiler clang cannot produce the full package: the QUIC-TLS bridge, the export gate and the dependency scan all need MSVC (cl.exe / dumpbin.exe). Install VS 2022 Build Tools with the VC++ workload."
    }
} elseif ($Compiler -eq "msvc") {
    if (-not $VcVars) { Die "VS 2022 vcvars64.bat not found (vswhere reported no VC.Tools.x86.x64 install). Install VS 2022 Build Tools or pass -Compiler clang with -ShellOnly." }
} else {
    if (-not $VcVars -and -not $ClangExe) { Die "No C compiler found (tried vswhere/vcvars64.bat and clang.exe)." }
}

# MSVC is the default now: cjpm links with lld-coff against MSVC import libraries, and the
# export/dependency gates read MSVC's own dumpbin output.
$SelectedCompiler = "msvc"
if ($Compiler -eq "clang") {
    $SelectedCompiler = "clang"
} elseif ($Compiler -eq "auto" -and -not $VcVars -and $ClangExe) {
    $SelectedCompiler = "clang"
}

# Resolve the Cangjie SDK: PATH first, then CANGJIE_HOME, then the standard install roots.
# cjpm.exe lives in <root>\bin on some layouts but in <root>\tools\bin on the 1.2.1 Windows SDK
# (cjc.exe stays in <root>\bin there), so both are probed and the root is derived from the hit.
function Resolve-CangjieSdk {
    param([string[]]$Roots)
    foreach ($r in $Roots) {
        if (-not $r -or -not (Test-Path -LiteralPath $r)) { continue }
        foreach ($sub in @("bin", "tools\bin")) {
            $exe = Join-Path (Join-Path $r $sub) "cjpm.exe"
            if (Test-Path -LiteralPath $exe) {
                return [pscustomobject]@{ Root = $r; CjpmDir = (Join-Path $r $sub); CjpmExe = $exe }
            }
        }
    }
    $cmd = Get-Command cjpm.exe -ErrorAction SilentlyContinue
    if ($cmd) {
        $dir = Split-Path -Parent $cmd.Source
        $root = Split-Path -Parent $dir
        if ((Split-Path -Leaf $dir) -eq "bin" -and (Split-Path -Leaf $root) -eq "tools") {
            $root = Split-Path -Parent $root
        }
        return [pscustomobject]@{ Root = $root; CjpmDir = $dir; CjpmExe = $cmd.Source }
    }
    return $null
}

$CangjieSdk = Resolve-CangjieSdk @(
    $CangjieRoot,
    $env:CANGJIE_HOME,
    "C:\Program Files (x86)\Cangjie",
    "C:\Program Files\Cangjie",
    "C:\cangjie-1.2.1\cangjie"
)
$CjBin = ""
$CjToolsBin = ""
if ($CangjieSdk) {
    $CangjieRoot = $CangjieSdk.Root
    $CjBin = Join-Path $CangjieRoot "bin"
    $CjToolsBin = Join-Path $CangjieRoot "tools\bin"
} else {
    $CangjieRoot = ""
}

$CjRuntimeDirs = @()
$CjSearchDirs = @()
if ($CangjieRoot) {
    $CjRuntimeDirs = @(Get-ChildItem -Path (Join-Path $CangjieRoot "runtime\lib") -Directory -Filter "windows_x86_64_*" -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    $CjSearchDirs = @($CjRuntimeDirs)
    $CjSearchDirs += @(Get-ChildItem -Path $CangjieRoot -Directory -Filter "runtime*" -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    foreach ($c in @((Join-Path $CangjieRoot "third_party\bin"), (Join-Path (Split-Path -Parent $CangjieRoot) "third_party\bin"))) {
        if (Test-Path -LiteralPath $c) { $CjSearchDirs += $c }
    }
}

# ---------------------------------------------------------------- OpenSSL resolution

# OpenSSL 3.x and 4.x ship differently named runtime DLLs (libssl-3-x64.dll vs libssl-4-x64.dll)
# and the two majors must never be mixed, so probe for a same-major DLL + import-library set.
$OpenSslMajors = @(4, 3)

function Find-OpenSslDev {
    $roots = @()
    foreach ($r in @($env:OPENSSL_ROOT_DIR, $OpenSslBinDir, "C:\Program Files\OpenSSL-Win64", "C:\OpenSSL-Win64", "C:\vcpkg\installed\x64-windows")) {
        if ($r -and (Test-Path -LiteralPath $r) -and -not ($roots -contains $r)) { $roots += $r }
    }
    if ($ToolchainRoot) {
        foreach ($r in @((Join-Path $ToolchainRoot "openssl"), $ToolchainRoot)) {
            if (Test-Path -LiteralPath $r) { $roots += $r }
        }
    }
    $libNames = @{ 4 = @("libssl-4-x64.lib", "libssl.lib"); 3 = @("libssl-3-x64.lib", "libssl.lib") }
    $cryptoNames = @{ 4 = @("libcrypto-4-x64.lib", "libcrypto.lib"); 3 = @("libcrypto-3-x64.lib", "libcrypto.lib") }
    foreach ($major in $OpenSslMajors) {
        $sslName = "libssl-$($major)-x64.dll"
        $cryptoName = "libcrypto-$($major)-x64.dll"
        foreach ($root in $roots) {
            foreach ($bin in @((Join-Path $root "bin"), $root)) {
                if (-not (Test-Path -LiteralPath $bin)) { continue }
                $sslPath = Join-Path $bin $sslName
                $cryptoPath = Join-Path $bin $cryptoName
                if (-not ((Test-Path -LiteralPath $sslPath) -and (Test-Path -LiteralPath $cryptoPath))) { continue }
                $sslLib = Find-OpenSslImportLib -Root $root -Names $libNames[$major]
                $cryptoLib = Find-OpenSslImportLib -Root $root -Names $cryptoNames[$major]
                if (-not $sslLib -or -not $cryptoLib) { continue }
                $inc = ""
                foreach ($c in @((Join-Path $root "include"), (Join-Path $root "inc32\openssl"))) {
                    if (Test-Path -LiteralPath (Join-Path $c "openssl")) { $inc = $c; break }
                }
                return [pscustomobject]@{
                    Major      = $major
                    Root       = $root
                    BinDir     = $bin
                    IncludeDir = $inc
                    SslName    = $sslName
                    CryptoName = $cryptoName
                    SslPath    = $sslPath
                    CryptoPath = $cryptoPath
                    SslLib     = $sslLib
                    CryptoLib  = $cryptoLib
                }
            }
        }
    }
    return $null
}

function Find-OpenSslImportLib {
    param([string]$Root, [string[]]$Names)
    $libRoot = Join-Path $Root "lib"
    if (-not (Test-Path -LiteralPath $libRoot)) { return "" }
    foreach ($n in $Names) {
        foreach ($sub in @("VC\x64\MD", "VC\x64", "VC", "")) {
            $p = if ($sub) { Join-Path $libRoot (Join-Path $sub $n) } else { Join-Path $libRoot $n }
            if (Test-Path -LiteralPath $p) { return $p }
        }
        $hit = Get-ChildItem -Path $libRoot -Filter $n -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    return ""
}

$OpenSslDev = $null
if ($OpenSslBinDir -or $env:OPENSSL_ROOT_DIR -or -not $ShellOnly) { $OpenSslDev = Find-OpenSslDev }
if ($OpenSslDev) { $OpenSslBinDir = $OpenSslDev.BinDir }

# ---------------------------------------------------------------- preflight

if (-not $ShellOnly) {
    $missing = @()
    if (-not $CangjieRoot) {
        $missing += "Cangjie SDK: no bin\cjpm.exe or tools\bin\cjpm.exe under PATH, CANGJIE_HOME, 'C:\Program Files (x86)\Cangjie' or 'C:\Program Files\Cangjie'. Pass -CangjieRoot."
    }
    if ($SelectedCompiler -ne "msvc") {
        $missing += "MSVC build tools (vcvars64.bat): required for the full package. Pass -Compiler clang with -ShellOnly to build the tray shell only."
    }
    if (-not (Test-Path -LiteralPath $BridgeC)) { $missing += "bridge source: $BridgeC" }
    if (-not $OpenSslDev) {
        $wantNames = ($OpenSslMajors | ForEach-Object { "libssl-$($_)-x64.dll + libcrypto-$($_)-x64.dll with matching import libs (same major)" }) -join ", "
        $missing += "OpenSSL dev pair: no same-major DLL + import-library set found. Looked for: $wantNames under `$env:OPENSSL_ROOT_DIR, -OpenSslBinDir, 'C:\Program Files\OpenSSL-Win64', 'C:\OpenSSL-Win64', 'C:\vcpkg\installed\x64-windows'. Pass -OpenSslBinDir pointing at such a bin\ folder."
    }
    if ($CjRuntimeDirs.Count -eq 0 -and $CangjieRoot) {
        $missing += "Cangjie runtime: no runtime\lib\windows_x86_64_* directory under $CangjieRoot (dist would not run outside the SDK)."
    }
    if ($missing.Count -gt 0) {
        Die ("Missing required inputs for the full package:`n  - " + ($missing -join "`n  - ") + "`nTip: -ShellOnly builds clashic.exe alone.")
    }
}

# Fresh, gitignored scratch tree. Guarded so a mistyped -OutDir can never delete outside the repo.
foreach ($d in @($BuildRoot)) {
    $full = (Resolve-Path -LiteralPath $d -ErrorAction SilentlyContinue)
    if ($full) {
        if (-not $full.Path.StartsWith($RepoRoot, [StringComparison]::OrdinalIgnoreCase)) {
            Die "refusing to wipe $($full.Path): not inside $RepoRoot"
        }
        Remove-Item -Recurse -Force $full.Path
    }
}
New-Item -ItemType Directory -Force -Path $ObjDir, $LibDir, $BridgeDir, $LogDir | Out-Null
if (Test-Path -LiteralPath $OutDir) { Remove-Item -Recurse -Force $OutDir }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

# ui.html -> ui_html_gen.h (gitignored generated header)
& (Join-Path $WinDir "embed_ui.ps1")

$Dumpbin = ""
$DumpbinCmd = "dumpbin"
if ($VcVars) {
    $VcEnv = Get-VcVarsEnv -Bat $VcVars
    Step "toolchain: MSVC via $VcVars"
    $vcInstallDir = if ($VcEnv.ContainsKey("VCINSTALLDIR")) { $VcEnv["VCINSTALLDIR"].TrimEnd('\') } else { "" }
    if ($vcInstallDir) {
        $hit = @(Get-ChildItem -Path (Join-Path $vcInstallDir "Tools\MSVC") -Filter "dumpbin.exe" -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -match "\\Hostx64\\x64\\" })
        if ($hit.Count -gt 0) { $Dumpbin = $hit[0].FullName }
    }
    if (-not $Dumpbin) {
        $probe = Invoke-Vc -CmdLine "where dumpbin.exe" -LogName "where-dumpbin.log"
        if ($probe.Rc -eq 0 -and $probe.Text.Count -gt 0) { $Dumpbin = $probe.Text[0].Trim() }
    }
    if (-not $Dumpbin) { $DumpbinCmd = "dumpbin.exe" } else { $DumpbinCmd = "`"$Dumpbin`"" }
    if (-not $Dumpbin -and -not $ShellOnly) { Die "dumpbin.exe not resolvable from the vcvars64 environment (needed for the export gate and the dependency scan)." }
    Write-Output "    dumpbin:    $(if ($Dumpbin) { $Dumpbin } else { 'not found (only -ShellOnly can continue)' })"
    if (-not $ShellOnly) {
        $ClExe = Invoke-Vc -CmdLine "where cl.exe" -LogName "where-cl.log"
        if ($ClExe.Rc -ne 0) { Die "cl.exe not resolvable from the vcvars64 environment." }
        Write-Output "    cl.exe:     $($ClExe.Text[0].Trim())"
    }
} else {
    Step "toolchain: clang $ClangExe"
}

# ---------------------------------------------------------------- 1. quictlsbridge.dll
#
# The Windows core links through the Cangjie SDK's own ld.lld, which resolves the link-option list in
# core/cjpm.toml (-lssl -lcrypto -lquictlsbridge -lws2_32 -liphlpapi) GNU-style as lib<name>.a.
# ws2_32 already ships as libws2_32.a under <SDK>\third_party\mingw\lib; the rest only exist in
# MSVC import-library form, so drop renamed copies in the gitignored build-win\lib and put that one
# directory on the child's LIBRARY_PATH (lld reads COFF import libraries regardless of the suffix).

$BridgeDll = Join-Path $BridgeDir "quictlsbridge.dll"
$BridgeLib = Join-Path $BridgeDir "quictlsbridge.lib"

if (-not $ShellOnly) {
    Step "target 1/3: quictlsbridge.dll (/O2 /W3 /WX /LD)"
    $incArg = if ($OpenSslDev.IncludeDir) { "/I`"$($OpenSslDev.IncludeDir)`"" } else { "" }
    $bridgeCmd = "cl.exe /nologo /O2 /W3 /WX /utf-8 /D_CRT_SECURE_NO_WARNINGS /D_WINSOCK_DEPRECATED_NO_WARNINGS " +
        "/I`"$WinDir`" $incArg /Fo`"$ObjDir\quic_tls_bridge.obj`" " +
        "/Fe`"$BridgeDll`" `"$BridgeC`" " +
        "/link /DLL /IMPLIB:`"$BridgeLib`" `"$($OpenSslDev.SslLib)`" `"$($OpenSslDev.CryptoLib)`" ws2_32.lib"
    $bridge = Invoke-Vc -CmdLine $bridgeCmd -LogName "bridge.log"
    foreach ($l in $bridge.Text) { Write-Output "    $l" }
    if ($bridge.Rc -ne 0 -or -not (Test-Path -LiteralPath $BridgeDll)) {
        Die "quictlsbridge.dll build failed (rc=$($bridge.Rc)), see $($bridge.Log)"
    }
    $bridgeWarn = @($bridge.Text | Where-Object { $_ -match "warning" })
    Write-Output "    bridge: 0 error / $($bridgeWarn.Count) warning -> $BridgeDll"

    $exp = Invoke-Vc -CmdLine "$DumpbinCmd /EXPORTS `"$BridgeDll`"" -LogName "bridge-exports.log"
    if ($exp.Rc -ne 0) { Die "dumpbin /EXPORTS failed (rc=$($exp.Rc)), see $($exp.Log)" }
    $qhExports = @($exp.Text | ForEach-Object { ($_.Trim() -split "\s+")[-1] } |
        Where-Object { $_ -like "qh_tls_*" } | Sort-Object -Unique)
    if ($qhExports.Count -lt $BridgeRequiredExports) {
        Die "quictlsbridge.dll exports only $($qhExports.Count) qh_tls_* symbols (need >= $BridgeRequiredExports): this is not the CA-injecting bridge build."
    }
    if (-not ($qhExports -contains $BridgeMarkerExport)) {
        Die "quictlsbridge.dll lacks ${BridgeMarkerExport}: an older bridge would load fine and then fail every TLS client handshake."
    }
    Write-Output "    exports: $($qhExports.Count) qh_tls_* (gate >= $BridgeRequiredExports, $BridgeMarkerExport present)"

    # ---------------------------------------------------------------- 2. import library shims
    Step "link shims: lld-coff import library copies -> $LibDir"
    $shims = @(
        @{ Name = "libssl.a";           From = $OpenSslDev.SslLib },
        @{ Name = "libcrypto.a";        From = $OpenSslDev.CryptoLib },
        @{ Name = "libquictlsbridge.a"; From = $BridgeLib }
    )
    if (-not (Test-Path -LiteralPath $BridgeLib)) { Die "quictlsbridge.lib (import library) was not produced at $BridgeLib" }
    $sdkLib = ""
    foreach ($d in (@($VcEnv["LIB"]) -split ";")) {
        if (-not $d) { continue }
        $p = Join-Path $d.Trim() "iphlpapi.lib"
        if (Test-Path -LiteralPath $p) { $sdkLib = $p; break }
    }
    if (-not $sdkLib) { Die "iphlpapi.lib not found on the vcvars LIB path (Windows SDK 10 not installed?)." }
    $shims += @{ Name = "libiphlpapi.a"; From = $sdkLib }
    foreach ($s in $shims) {
        Copy-Item -LiteralPath $s.From -Destination (Join-Path $LibDir $s.Name) -Force
        Write-Output "    shim: $($s.Name) <- $($s.From)"
    }
    Write-Output "    LIBRARY_PATH (child process only) = $LibDir"

    Step "target 2/3: clashic-core.exe (cjpm build --release)"
    $CjpmExe = $CangjieSdk.CjpmExe
    $prevPath = $env:PATH
    $prevLibraryPath = $env:LIBRARY_PATH
    try {
        $env:LIBRARY_PATH = if ($prevLibraryPath) { "$LibDir;$prevLibraryPath" } else { $LibDir }
        $pathParts = @(@($CjBin, $CjToolsBin) + $CjRuntimeDirs + @($OpenSslDev.BinDir) + @($prevPath)) |
            Where-Object { $_ }
        $env:PATH = $pathParts -join ";"
        $core = Invoke-Vc -NoVcVars -CmdLine "cd /d `"$CoreDir`" && `"$CjpmExe`" build --release" -LogName "cjpm-build-release.log"
        foreach ($l in $core.Text) { Write-Output "    $l" }
        $coreRc = $core.Rc
        $coreLog = $core.Log
    } finally {
        if ($null -eq $prevPath) { Remove-Item Env:\PATH -ErrorAction SilentlyContinue } else { $env:PATH = $prevPath }
        if ($null -eq $prevLibraryPath) { Remove-Item Env:\LIBRARY_PATH -ErrorAction SilentlyContinue } else { $env:LIBRARY_PATH = $prevLibraryPath }
    }
    if ($coreRc -ne 0 -or -not (Test-Path -LiteralPath $CoreExe)) {
        Die "cjpm build --release failed (rc=$coreRc), see $coreLog"
    }
    # cjpm prints a diagnostic across two lines ("warning: ..." then " ==> path:line:col:"), so the
    # path line is the only thing that identifies the offending file; filtering on the word "warning"
    # would never see a path and the gate would sit at zero whatever the compiler emitted.
    $coreLogLines = @(Get-Content -LiteralPath $coreLog -ErrorAction SilentlyContinue)
    $coreSrcWin = (Join-Path $CoreDir "src") + "\"
    $coreSrcPos = ((Join-Path $CoreDir "src") -replace "\\", "/") + "/"
    $coreDiag = @($coreLogLines | Where-Object { $_.Contains($coreSrcWin) -or $_.Contains($coreSrcPos) })
    $warnLines = @($coreLogLines | Where-Object { $_ -match "warning" }).Count
    if ($coreDiag.Count -gt 0) {
        foreach ($l in $coreDiag | Select-Object -First 8) { Write-Output "      $l" }
        Die "core/src emitted $($coreDiag.Count) diagnostic line(s) on the Windows target (gate: 0)."
    }
    Write-Output "    clashic-core.exe built: core/src diagnostics $($coreDiag.Count) of $warnLines warning lines in log (gate: 0)"
}

# ---------------------------------------------------------------- 3. clashic.exe

Step "target 3/3: clashic.exe ($SelectedCompiler)"
$OutExe = Join-Path $OutDir "clashic.exe"
if ($SelectedCompiler -eq "clang") {
    & $ClangExe -O2 -mwindows `
        -I"$WinDir" `
        -o $OutExe `
        $MainC `
        -lws2_32 -lwininet -lwinhttp -lshell32 -luser32 -ladvapi32 -lole32 -lcrypt32
    if ($LASTEXITCODE -ne 0) { Die "clang failed exit=$LASTEXITCODE" }
} else {
    $shell = Invoke-Vc -CmdLine ("cl.exe /nologo /O2 /utf-8 /W3 /D_CRT_SECURE_NO_WARNINGS /D_WINSOCK_DEPRECATED_NO_WARNINGS " +
        "/I`"$WinDir`" /Fo`"$ObjDir\main.obj`" /Fe`"$OutExe`" `"$MainC`" " +
        "/link /SUBSYSTEM:WINDOWS ws2_32.lib wininet.lib winhttp.lib shell32.lib user32.lib advapi32.lib ole32.lib crypt32.lib") -LogName "shell.log"
    foreach ($l in $shell.Text) { Write-Output "    $l" }
    if ($shell.Rc -ne 0 -or -not (Test-Path -LiteralPath $OutExe)) { Die "clashic.exe build failed (rc=$($shell.Rc)), see $($shell.Log)" }
    $shellWarn = @($shell.Text | Where-Object { $_ -match "warning" })
    Write-Output "    clashic.exe: 0 error / $($shellWarn.Count) warning"
}

if ($ShellOnly) {
    Write-Output "BUILD_SHELL_ONLY: OK -> $OutExe"
    Get-Item $OutExe | Select-Object Name, Length | Format-Table -AutoSize
    exit 0
}

# ---------------------------------------------------------------- 4. self-contained dist

Step "dist: collecting every non-system runtime DLL into $OutDir"
Copy-Item -LiteralPath $CoreExe (Join-Path $OutDir "clashic-core.exe") -Force
Copy-Item -LiteralPath $BridgeDll (Join-Path $OutDir "quictlsbridge.dll") -Force
Write-Output "    OpenSSL: v$($OpenSslDev.Major).x pair -> $($OpenSslDev.SslName) + $($OpenSslDev.CryptoName) from $($OpenSslDev.BinDir)"
Copy-Item -LiteralPath $OpenSslDev.SslPath $OutDir -Force
Copy-Item -LiteralPath $OpenSslDev.CryptoPath $OutDir -Force

$SystemRoot32 = Join-Path $env:SystemRoot "System32"
$RuntimeSearchDirs = @(@($OutDir) + $CjSearchDirs + @($OpenSslDev.BinDir))
# VCRUNTIME140.dll / MSVCP140.dll are not in System32 unless the VC++ redistributable was installed,
# so the redist folder of the same toolchain that built the bridge is a legitimate source. The SDK's
# mingw / llvm bins cover whatever else an import table asks for.
if ($vcInstallDir) {
    foreach ($r in @(Get-ChildItem -Path (Join-Path $vcInstallDir "Redist\MSVC") -Directory -ErrorAction SilentlyContinue)) {
        foreach ($c in @(Get-ChildItem -Path (Join-Path $r.FullName "x64") -Directory -ErrorAction SilentlyContinue)) {
            if ($c.Name -like "Microsoft.VC*CRT*") { $RuntimeSearchDirs += $c.FullName }
        }
    }
}
if ($CangjieRoot) {
    foreach ($c in @(
        (Join-Path $CangjieRoot "third_party\mingw\bin"),
        (Join-Path $CangjieRoot "third_party\llvm\bin"),
        (Join-Path (Split-Path -Parent $CangjieRoot) "third_party\mingw\bin")
    )) {
        if (Test-Path -LiteralPath $c) { $RuntimeSearchDirs += $c }
    }
}
if ($ToolchainRoot) {
    foreach ($c in @((Join-Path $ToolchainRoot "openssl\bin"), (Join-Path $ToolchainRoot "llvm-mingw\bin"))) {
        if (Test-Path -LiteralPath $c) { $RuntimeSearchDirs += $c }
    }
}
foreach ($d in (@($env:PATH) -split ";")) { if ($d -and (Test-Path -LiteralPath $d)) { $RuntimeSearchDirs += $d } }
$RuntimeSearchDirs = @($RuntimeSearchDirs | Where-Object { $_ } | Select-Object -Unique)

# DLLs this package ships itself must never be written off as "already on the machine" just because
# a copy happens to sit in System32 (a stray global OpenSSL install does exactly that and would let
# a broken dist pass the gate silently).
$ShippedDllNames = @("quictlsbridge.dll")
if ($OpenSslDev) { $ShippedDllNames += @($OpenSslDev.SslName, $OpenSslDev.CryptoName) }
foreach ($d in $CjRuntimeDirs) {
    $ShippedDllNames += @(Get-ChildItem -Path $d -Filter "*.dll" -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
}
$ShippedDllNames = @($ShippedDllNames | ForEach-Object { $_.ToLower() } | Select-Object -Unique)

function Test-SystemDll {
    param([string]$Name)
    if ($ShippedDllNames -contains $Name.ToLower()) { return $false }
    if ($Name -match "^(api-ms-win-|ext-ms-win-)") { return $true }
    return (Test-Path -LiteralPath (Join-Path $SystemRoot32 $Name))
}

function Get-DllDependencies {
    param([string]$Path)
    $dep = Invoke-Vc -CmdLine "$DumpbinCmd /DEPENDENTS `"$Path`"" -LogName ("deps-" + (Split-Path -Leaf $Path) + ".log")
    if ($dep.Rc -ne 0) { Die "dumpbin /DEPENDENTS failed for $Path (rc=$($dep.Rc)), see $($dep.Log)" }
    $names = @()
    foreach ($l in $dep.Text) {
        $t = $l.Trim()
        if ($t -match "^[A-Za-z0-9_.\-]+\.dll$") { $names += $t }
    }
    return , $names
}

$copied = @{}
$missing = @()
$queue = New-Object System.Collections.Queue
foreach ($seed in @($OutExe, (Join-Path $OutDir "clashic-core.exe"), $BridgeDll)) {
    foreach ($n in (Get-DllDependencies -Path $seed)) { $queue.Enqueue($n) }
}
$seen = @{}
while ($queue.Count -gt 0) {
    $name = $queue.Dequeue()
    $key = $name.ToLowerInvariant()
    if ($seen.ContainsKey($key)) { continue }
    $seen[$key] = $true
    if (Test-SystemDll -Name $name) { continue }
    if (Test-Path -LiteralPath (Join-Path $OutDir $name)) { continue }
    $src = ""
    foreach ($d in $RuntimeSearchDirs) {
        $p = Join-Path $d $name
        if (Test-Path -LiteralPath $p) { $src = $p; break }
    }
    if (-not $src) {
        # Case-insensitive fallback: the import table may spell a file differently than on disk.
        foreach ($d in $RuntimeSearchDirs) {
            $hit = Get-ChildItem -Path $d -Filter $name -File -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($hit) { $src = $hit.FullName; break }
        }
    }
    if (-not $src) { $missing += $name; continue }
    Copy-Item -LiteralPath $src -Destination (Join-Path $OutDir $name) -Force
    $copied[$name] = $src
    foreach ($n in (Get-DllDependencies -Path $src)) { $queue.Enqueue($n) }
}
if ($missing.Count -gt 0) {
    Die ("dist is not self-contained: no source found for " + ($missing -join ", ") + ". Install the matching runtime or pass -CangjieRoot / -OpenSslBinDir.")
}
foreach ($n in ($copied.Keys | Sort-Object)) { Write-Output "    runtime: $n <- $($copied[$n])" }

$readme = @(
    "1. Double-click clashic.exe to start CLASHIC in the system tray (no console window).",
    "2. Open Control Panel to paste a subscription URL (http/https) or raw Clash YAML, then switch nodes or toggle System Proxy.",
    "3. Choose 'Exit' from the tray menu to stop the core and automatically restore System Proxy."
) -join "`r`n"
[System.IO.File]::WriteAllText((Join-Path $OutDir "README.txt"), $readme, (New-Object System.Text.UTF8Encoding($false)))

Write-Output "OPENSSL: v$($OpenSslDev.Major).x pair -> $($OpenSslDev.SslName) + $($OpenSslDev.CryptoName)"
Write-Output "CANGJIE: $CangjieRoot"
Write-Output "BUILD_MVP: OK -> $OutDir"
Get-ChildItem -Path $OutDir -File | Sort-Object Name | Select-Object Name, Length | Format-Table -AutoSize
