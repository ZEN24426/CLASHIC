param([Parameter(Mandatory=$true)][string]$LlvmBin)
$ErrorActionPreference = 'Stop'
$source = $PSScriptRoot
$out = Join-Path $env:TEMP 'clashic-fd-lease-test'
New-Item -ItemType Directory -Force -Path $out | Out-Null
& (Join-Path $LlvmBin 'clang.exe') --target=x86_64-pc-windows-msvc -ffreestanding -fno-stack-protector -c (Join-Path $source 'fd_lease.c') -o (Join-Path $out 'fd.obj')
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& (Join-Path $LlvmBin 'clang.exe') --target=x86_64-pc-windows-msvc -ffreestanding -fno-stack-protector -c (Join-Path $source 'fd_lease_test.c') -o (Join-Path $out 'test.obj')
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& (Join-Path $LlvmBin 'lld-link.exe') /entry:run_tests /subsystem:console /nodefaultlib (Join-Path $out 'fd.obj') (Join-Path $out 'test.obj') "/out:$out\test.exe"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
& (Join-Path $out 'test.exe')
if ($LASTEXITCODE -ne 0) { Write-Error "FD lease test failed at C line $LASTEXITCODE"; exit $LASTEXITCODE }
Write-Output 'FD lease injected host tests passed.'
