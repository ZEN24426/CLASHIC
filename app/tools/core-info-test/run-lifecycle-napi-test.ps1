param([Parameter(Mandatory=$true)][string]$LlvmBin)
$ErrorActionPreference = 'Stop'
$out = Join-Path $env:TEMP 'clashic-lifecycle-napi-test'
New-Item -ItemType Directory -Force -Path $out | Out-Null
& (Join-Path $LlvmBin 'clang.exe') --target=x86_64-pc-windows-msvc -ffreestanding -fno-stack-protector -I (Join-Path $PSScriptRoot 'include') -c (Join-Path $PSScriptRoot 'core_lifecycle_napi_test.c') -o (Join-Path $out 'test.obj')
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& (Join-Path $LlvmBin 'clang.exe') --target=x86_64-pc-windows-msvc -ffreestanding -fno-stack-protector -c (Join-Path $PSScriptRoot '../../entry/src/main/cpp/core_stop_epoch.c') -o (Join-Path $out 'epoch.obj')
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& (Join-Path $LlvmBin 'lld-link.exe') /entry:run_tests /subsystem:console /nodefaultlib (Join-Path $out 'test.obj') (Join-Path $out 'epoch.obj') "/out:$out\test.exe"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& (Join-Path $out 'test.exe')
if ($LASTEXITCODE -ne 0) { Write-Error "Lifecycle N-API test failed at C line $LASTEXITCODE"; exit $LASTEXITCODE }
Write-Output 'Lifecycle injected N-API tests passed.'
