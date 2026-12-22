param([Parameter(Mandatory=$true)][string]$CompilerBin)
$ErrorActionPreference = 'Stop'
$out = Join-Path $env:TEMP 'clashic-launch-napi-test'
New-Item -ItemType Directory -Force -Path $out | Out-Null
& (Join-Path $CompilerBin 'clang.exe') -std=c11 -Wall -Wextra -Werror -I (Join-Path $PSScriptRoot 'include') (Join-Path $PSScriptRoot 'core_launch_napi_test.c') (Join-Path $PSScriptRoot '../../entry/src/main/cpp/core_stop_epoch.c') -o (Join-Path $out 'test.exe')
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& (Join-Path $out 'test.exe')
if ($LASTEXITCODE -ne 0) { throw 'Launch N-API host test failed' }
Write-Output 'Launch injected N-API tests passed.'
