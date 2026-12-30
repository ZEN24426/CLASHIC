# sync-deps.ps1 - Windows mirror of scripts/sync-deps.sh
# Updates the # <<<CLASHIC-KERNEL-BEGIN>>> blocks in adapter/cjpm.toml and core/cjpm.toml
# from $env:CLASHIC_KERNEL_ROOT (or adapter/kernel.path).
# Does NOT touch native/cjpm.toml, app/, app-cj/, or sync-deps.sh.
param(
    [switch]$Check
)
$ErrorActionPreference = "Stop"

$Root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$Kernel = $env:CLASHIC_KERNEL_ROOT
if (-not $Kernel) {
    $lines = Get-Content -Encoding UTF8 (Join-Path $Root "adapter\kernel.path")
    foreach ($l in $lines) {
        $t = $l.Trim()
        if ($t -and -not $t.StartsWith("#")) {
            $Kernel = $t
            break
        }
    }
}
$Kernel = $Kernel.Trim().Replace('\', '/').TrimEnd('/')

if (-not (Test-Path (Join-Path $Kernel "modules\mutsumi_core"))) {
    throw "mutsumi kernel root invalid or missing modules/mutsumi_core: $Kernel"
}
if ($Kernel -match '/miaomeng($|/)') {
    throw "Refusing to point CLASHIC at legacy miaomeng repo: $Kernel"
}

$Mods = @(
    "mortis_ctl", "mutsumi_base", "mutsumi_contract", "mutsumi_core",
    "mutsumi_inbound", "mutsumi_log", "mutsumi_outbound", "mutsumi_proto", "mutsumi_schema"
)
$Begin = "# <<<CLASHIC-KERNEL-BEGIN>>>"
$End = "# <<<CLASHIC-KERNEL-END>>>"

$blockLines = New-Object System.Collections.Generic.List[string]
$blockLines.Add("$Begin 本块由 scripts/sync-deps.ps1 按 CLASHIC_KERNEL_ROOT 生成，勿手改")
foreach ($m in $Mods) {
    $blockLines.Add("$m = { path = `"$Kernel/modules/$m`" }")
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
Write-Output "SYNCDEPS: OK kernel=$Kernel modules=$($Mods.Count) changed=$Changed"
