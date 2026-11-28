param([string[]]$Replay)
$ErrorActionPreference = 'Stop'
$output = Join-Path $PSScriptRoot 'build/cpp-tests'
New-Item -ItemType Directory -Path $output -Force | Out-Null
foreach ($test in Get-ChildItem (Join-Path $PSScriptRoot 'test') -Filter '*.cpp') {
  $executable = Join-Path $output ($test.BaseName + '.exe')
  $sources = @($test.FullName)
  $testArguments = @()
  if ($test.BaseName -eq 'PeelDrag') {
    $sources += Join-Path $PSScriptRoot '../core/PeelDrag.cpp'
    $testArguments = @(Get-ChildItem (Join-Path $PSScriptRoot 'test/fixtures/peel') -Filter '*.peel' |
      ForEach-Object FullName) + $Replay
  }
  & clang++ -std=c++20 -Wall -Wextra -Werror @sources -o $executable
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
  & $executable @testArguments
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
  if ($test.BaseName -eq 'PeelDrag') {
    $releaseSmoke = Join-Path $PSScriptRoot 'test/fixtures/peel/s-release.peel'
    & $executable --dump $releaseSmoke | Set-Content (Join-Path $output 'peel-release-frames.txt') -Encoding utf8
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
  }
  Write-Output "$($test.BaseName) passed"
}
