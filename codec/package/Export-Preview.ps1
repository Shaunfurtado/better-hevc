#requires -Version 5.1
[CmdletBinding()]
param([string]$DecoderDirectory)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
if (!$DecoderDirectory) {
    & (Join-Path $root 'codec/decoder/build.ps1') | Out-Host
    $DecoderDirectory = Join-Path $root 'build/codec-decoder'
}
$built = & (Join-Path $PSScriptRoot 'build.ps1') -DecoderDirectory $DecoderDirectory
$stage = [IO.Directory]::CreateDirectory((Join-Path $root ('build/service-preview-' + [guid]::NewGuid().ToString('N')))).FullName
Copy-Item -LiteralPath $built.Layout -Destination (Join-Path $stage 'layout') -Recurse
Copy-Item -LiteralPath $built.Probe,$built.CheckFrames,$built.CheckDefaultPlayer -Destination $stage
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Manage-DevelopmentPackage.ps1') -Destination $stage
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Developer preview.txt') -Destination $stage
$dist = [IO.Directory]::CreateDirectory((Join-Path $root 'dist')).FullName
$zip = Join-Path $dist 'BetterHEVC-AppService-Developer-x64.zip'
Compress-Archive -LiteralPath (Get-ChildItem -LiteralPath $stage).FullName -DestinationPath $zip -Force
Get-FileHash -LiteralPath $zip
