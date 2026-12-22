param([Parameter(Mandatory=$true)][string]$LlvmBin)
$ErrorActionPreference = 'Stop'
$out = Join-Path $env:TEMP 'clashic-core-info-test'
New-Item -ItemType Directory -Force -Path $out | Out-Null
& (Join-Path $LlvmBin 'clang.exe') --target=x86_64-pc-windows-msvc -ffreestanding -fno-stack-protector -Wno-ignored-attributes -I (Join-Path $PSScriptRoot 'include') -c (Join-Path $PSScriptRoot 'core_info_test.c') -o (Join-Path $out 'test.obj')
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& (Join-Path $LlvmBin 'lld-link.exe') /entry:run_tests /subsystem:console /nodefaultlib (Join-Path $out 'test.obj') "/out:$out\test.exe"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& (Join-Path $out 'test.exe')
if ($LASTEXITCODE -ne 0) { Write-Error "Core info test failed at C line $LASTEXITCODE"; exit $LASTEXITCODE }
Write-Output 'Core info injected host tests passed.'
