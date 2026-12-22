param([Parameter(Mandatory=$true)][string]$CompilerBin)
$ErrorActionPreference = 'Stop'
$out = Join-Path $env:TEMP 'clashic-config-inspection-tests'
New-Item -ItemType Directory -Force -Path $out | Out-Null
$clang = Join-Path $CompilerBin 'clang.exe'
$tests = @('summary.test', 'completion.test')
foreach ($name in $tests) {
  $source = Join-Path $PSScriptRoot ($name + '.c')
  $binary = Join-Path $out ($name + '.exe')
  & $clang -std=c11 -Wall -Wextra -Werror $source -o $binary
  if ($LASTEXITCODE -ne 0) { throw "$name failed to compile" }
  & $binary
  if ($LASTEXITCODE -ne 0) { throw "$name failed" }
}
Write-Output 'Config inspection C host tests passed.'
