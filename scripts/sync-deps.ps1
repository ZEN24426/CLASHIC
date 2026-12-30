# sync-deps.ps1 - Windows mirror of scripts/sync-deps.sh
# Updates the # <<<CLASHIC-KERNEL-BEGIN>>> blocks in adapter/cjpm.toml and core/cjpm.toml
# from $env:CLASHIC_KERNEL_ROOT (or adapter/kernel.path).
# Supports v2 nested module layout (mutsumi/modules/{mortis/ctl,mutsumi/*,raana/*})
# as well as legacy flat layout (modules/mutsumi_core).
# Does NOT touch native/cjpm.toml, app/, app-cj/, or sync-deps.sh.
param(
    [switch]$Check
)
$ErrorActionPreference = "Stop"

$Root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$RawKernel = $env:CLASHIC_KERNEL_ROOT
$KernelIsRelative = $false
if (-not $RawKernel) {
    $lines = Get-Content -Encoding UTF8 (Join-Path $Root "adapter\kernel.path")
    foreach ($l in $lines) {
        $t = $l.Trim()
        if ($t -and -not $t.StartsWith("#")) {
            $RawKernel = $t
            break
        }
    }
}
$RawKernel = $RawKernel.Trim().Replace('\', '/').TrimEnd('/')
if ([System.IO.Path]::IsPathRooted($RawKernel)) {
    $Kernel = $RawKernel
} else {
    $Kernel = (Join-Path $Root $RawKernel).Replace('\', '/').TrimEnd('/')
    if (-not $env:CLASHIC_KERNEL_ROOT) {
        $KernelIsRelative = $true
    }
}

if (Test-Path (Join-Path $Kernel "modules\mutsumi\core")) {
    $Layout = "v2"
    $Mods = @(
        "mortis_ctl", "mutsumi_base", "mutsumi_contract", "mutsumi_core",
        "mutsumi_inbound", "mutsumi_log", "mutsumi_outbound", "mutsumi_proto",
        "mutsumi_schema", "raana_clash", "raana_pal"
    )
} elseif (Test-Path (Join-Path $Kernel "modules\mutsumi_core")) {
    $Layout = "legacy"
    $Mods = @(
        "mortis_ctl", "mutsumi_base", "mutsumi_contract", "mutsumi_core",
        "mutsumi_inbound", "mutsumi_log", "mutsumi_outbound", "mutsumi_proto", "mutsumi_schema"
    )
} else {
    throw "mutsumi kernel root invalid or missing modules: $Kernel"
}
if ($Kernel -match '/miaomeng($|/)') {
    throw "Refusing to point CLASHIC at legacy miaomeng repo: $Kernel"
}

$DepRef = if ($KernelIsRelative) { "../$RawKernel" } else { $Kernel }

function Get-ModPath([string]$m) {
    if ($Layout -eq "v2") {
        switch -Wildcard ($m) {
            "mortis_ctl"  { return "$DepRef/modules/mortis/ctl" }
            "raana_clash" { return "$DepRef/modules/raana/clash" }
            "raana_pal"   { return "$DepRef/modules/raana/pal" }
            "mutsumi_*"   { return "$DepRef/modules/mutsumi/$($m.Substring(8))" }
        }
    }
    return "$DepRef/modules/$m"
}

$Begin = "# <<<CLASHIC-KERNEL-BEGIN>>>"
$End = "# <<<CLASHIC-KERNEL-END>>>"

$blockLines = New-Object System.Collections.Generic.List[string]
$blockLines.Add("$Begin 本块由 scripts/sync-deps.sh 按 adapter/kernel.path 生成，勿手改")
foreach ($m in $Mods) {
    $mp = Get-ModPath $m
    $blockLines.Add("$m = { path = `"$mp`" }")
}
$blockLines.Add($End)
$NewBlock = ($blockLines -join "`n")

$Targets = @(
    (Join-Path $Root "adapter\cjpm.toml"),
    (Join-Path $Root "core\cjpm.toml")
)
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$Changed = 0

foreach ($toml in $Targets) {
    $raw = Get-Content -Raw -Encoding UTF8 $toml
    if (-not $raw.Contains($Begin) -or -not $raw.Contains($End)) {
        throw "Missing kernel marker block in $toml"
    }
    $pattern = [regex]::Escape($Begin) + '[\s\S]*?' + [regex]::Escape($End)
    $updated = [regex]::Replace($raw, $pattern, $NewBlock)
    if ($Check) {
        if ($updated -ne $raw) {
            throw "CHECK failed: $toml is out of sync with $Kernel"
        }
        Write-Output "CHECK OK: $toml"
    } else {
        if ($updated -ne $raw) {
            [System.IO.File]::WriteAllText($toml, $updated, $Utf8NoBom)
            $Changed += 1
            Write-Output "UPDATED: $toml"
        } else {
            Write-Output "UNCHANGED: $toml"
        }
    }
}
Write-Output "SYNCDEPS: OK layout=$Layout kernel=$Kernel modules=$($Mods.Count) changed=$Changed"
