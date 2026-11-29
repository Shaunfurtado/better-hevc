#requires -Version 5.1
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
& (Join-Path $PSScriptRoot 'build.ps1') -BuildTests
$buildRoot = Join-Path $repo 'build\thumbnail-tools'
$scratch = Join-Path $buildRoot 'test-data'
[void][IO.Directory]::CreateDirectory($scratch)
$card = Join-Path $scratch 'range-extensions-test-pattern.mov'
& ffmpeg -hide_banner -loglevel error -y -f lavfi -i 'color=blue:size=320x180:rate=5,drawbox=x=0:y=0:w=160:h=180:color=red:t=fill,format=yuv444p' -t 1 -c:v libx265 -x265-params 'log-level=error:pools=2:frame-threads=1' -tag:v hvc1 $card
if ($LASTEXITCODE) { throw 'Unable to generate the synthetic HEVC 4:4:4 test pattern.' }
& (Join-Path $buildRoot 'RegistrationChecks.exe') $scratch (Join-Path $buildRoot 'Release\CheckTestPattern.exe') $card
if ($LASTEXITCODE) { throw 'Explorer integration check failed.' }
