param([Parameter(Mandatory = $true)][string]$LlvmBin)
$ErrorActionPreference = 'Stop'
$out = Join-Path $env:TEMP 'clashic-node-runtime-napi-test'
New-Item -ItemType Directory -Force -Path $out | Out-Null
$clang = Join-Path $LlvmBin 'clang.exe'
$options = @('--target=x86_64-pc-windows-msvc', '-ffreestanding', '-fno-stack-protector')
& $clang @options -I (Join-Path $PSScriptRoot 'include') -c (Join-Path $PSScriptRoot 'core_node_runtime_napi_test.c') -o (Join-Path $out 'test.obj')
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& $clang @options -c (Join-Path $PSScriptRoot '../../entry/src/main/cpp/core_stop_epoch.c') -o (Join-Path $out 'epoch.obj')
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& (Join-Path $LlvmBin 'lld-link.exe') /entry:run_tests /subsystem:console /nodefaultlib (Join-Path $out 'test.obj') (Join-Path $out 'epoch.obj') "/out:$out\test.exe"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& (Join-Path $out 'test.exe')
if ($LASTEXITCODE -ne 0) { throw "Node runtime N-API test failed at C line $LASTEXITCODE" }
Write-Output 'Node runtime injected N-API tests passed.'
