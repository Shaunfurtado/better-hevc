#requires -Version 5.1
[CmdletBinding()]
param([string]$DecoderDirectory)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$dist = [IO.Directory]::CreateDirectory((Join-Path $root 'dist')).FullName
$stage = [IO.Directory]::CreateDirectory((Join-Path $root ('build/kit-' + [guid]::NewGuid().ToString('N')))).FullName
& (Join-Path $root 'native/build.ps1') -OutputDirectory $stage
& (Join-Path $root 'shell/build.ps1') -OutputDirectory $stage
if (!$DecoderDirectory) {
    & (Join-Path $root 'codec/decoder/build.ps1')
    $DecoderDirectory = Join-Path $root 'build/codec-decoder'
}
$desktopOutput = Join-Path $stage 'desktop-build'
& (Join-Path $root 'codec/desktop/build.ps1') -CodecDirectory $DecoderDirectory -OutputDirectory $desktopOutput
$preview = Join-Path $stage 'Desktop decoder preview'
Copy-Item -LiteralPath (Join-Path $desktopOutput 'payload') -Destination $preview -Recurse
Copy-Item -LiteralPath (Join-Path $root 'docs/windows-quickstart.txt') -Destination (Join-Path $stage 'Start here.txt')
Copy-Item -LiteralPath (Join-Path $root 'LICENSE') -Destination (Join-Path $stage 'LICENSE.txt')
$zip = Join-Path $dist 'BetterHEVC-Windows-x64.zip'
$entries = @((Get-ChildItem -LiteralPath $stage -File).FullName) + @($preview)
Compress-Archive -LiteralPath $entries -DestinationPath $zip -Force
Get-FileHash -LiteralPath $zip -Algorithm SHA256
