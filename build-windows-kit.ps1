#requires -Version 5.1
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$dist = [IO.Directory]::CreateDirectory((Join-Path $root 'dist')).FullName
$stage = [IO.Directory]::CreateDirectory((Join-Path $root ('build/kit-' + [guid]::NewGuid().ToString('N')))).FullName
& (Join-Path $root 'native/build.ps1') -OutputDirectory $stage
& (Join-Path $root 'shell/build.ps1') -OutputDirectory $stage
Copy-Item -LiteralPath (Join-Path $root 'docs/windows-quickstart.txt') -Destination (Join-Path $stage 'Start here.txt')
Copy-Item -LiteralPath (Join-Path $root 'LICENSE') -Destination (Join-Path $stage 'LICENSE.txt')
$zip = Join-Path $dist 'BetterHEVC-Windows-x64.zip'
Compress-Archive -LiteralPath (Get-ChildItem -LiteralPath $stage -File).FullName -DestinationPath $zip -Force
Get-FileHash -LiteralPath $zip -Algorithm SHA256
