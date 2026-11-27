param(
  [int]$Port = 8765,
  [switch]$NoOpen
)
$ErrorActionPreference = 'Stop'
$output = Join-Path $PSScriptRoot 'build/peel-viewer'
$source = Join-Path $PSScriptRoot '../native/PeelDrag.cpp'
$fixtures = Join-Path $output 'fixtures'
New-Item -ItemType Directory -Path $fixtures -Force | Out-Null
Copy-Item (Join-Path $PSScriptRoot 'peel-viewer/index.html'), (Join-Path $PSScriptRoot 'peel-viewer/viewer.js') $output
Copy-Item (Join-Path $PSScriptRoot 'test/fixtures/peel/*.peel') $fixtures

& em++ -std=c++20 -O2 -fexceptions $source -sMODULARIZE=1 -sEXPORT_ES6=1 -sALLOW_MEMORY_GROWTH=1 '-sEXPORTED_RUNTIME_METHODS=HEAPF32,HEAPU32' '-sEXPORTED_FUNCTIONS=_malloc,_free,_peelDragStart,_peelDragStep,_peelDragDestroy,_peelReleaseOutputBytes,_peelReleaseStart,_peelReleaseStep,_peelReleaseDestroy' -o (Join-Path $output 'peel.js')
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$url = "http://127.0.0.1:$Port/"
Write-Output "Flexible cord viewer at $url"
if (!$NoOpen) { Start-Process $url }
& python -m http.server $Port --bind 127.0.0.1 --directory $output
exit $LASTEXITCODE
