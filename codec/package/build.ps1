#requires -Version 5.1
[CmdletBinding()]
param(
    [string]$DecoderDirectory,
    [string]$OutputDirectory,
    [string]$Publisher = 'CN=Better HEVC Development',
    [version]$PackageVersion = '0.2.0.0',
    [ValidateSet('x64','ARM64')][string]$Architecture = 'x64'
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$target = $Architecture.ToLowerInvariant()
$suffix = if ($Architecture -eq 'ARM64') { '-arm64' } else { '' }
if (!$DecoderDirectory) { $DecoderDirectory = Join-Path $root "build/codec-decoder$suffix" }
if (!$OutputDirectory) { $OutputDirectory = Join-Path $root "build/codec-package$suffix" }
$decoder = (Resolve-Path -LiteralPath $DecoderDirectory).Path
foreach ($name in 'BetterHevcDecoder.lib','de265.lib','libde265.dll') {
    if (!(Test-Path -LiteralPath (Join-Path $decoder $name) -PathType Leaf)) {
        throw "Missing $name. Build codec/decoder before running this script."
    }
}
$tools = & (Join-Path $PSScriptRoot '../Get-BuildTools.ps1') -Architecture $Architecture
$output = [IO.Directory]::CreateDirectory([IO.Path]::GetFullPath($OutputDirectory)).FullName
# Use a fresh layout on every build, including after interrupted builds.
$run = [IO.Directory]::CreateDirectory((Join-Path $output ([Guid]::NewGuid().ToString('N')))).FullName
$layout = [IO.Directory]::CreateDirectory((Join-Path $run 'layout')).FullName
$assets = [IO.Directory]::CreateDirectory((Join-Path $layout 'Assets')).FullName
[xml]$manifest = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'AppxManifest.xml'))
$manifest.Package.Identity.ProcessorArchitecture = $target
$manifest.Package.Identity.Publisher = $Publisher
$manifest.Package.Identity.Version = $PackageVersion.ToString()
$manifest.Save((Join-Path $layout 'AppxManifest.xml'))
foreach ($name in 'libde265.dll','LGPL-3.0.txt','GPL-3.0.txt','THIRD-PARTY.txt') {
    Copy-Item -LiteralPath (Join-Path $decoder $name) -Destination $layout
}
Copy-Item -LiteralPath (Join-Path $root 'LICENSE') -Destination (Join-Path $layout 'LICENSE.txt')
foreach ($name in 'Small.png','Medium.png','Store.png') {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot "Assets/$name") -Destination $assets
}
$msix = Join-Path $run "BetterHevc.OpenDecoder.$target.msix"
& (Join-Path $PSScriptRoot 'compile.cmd') $tools.Environment $run $decoder $layout $msix $target $tools.HostArchitecture | Out-Host
if ($LASTEXITCODE) { throw "Codec compilation or package validation failed ($LASTEXITCODE)." }
[pscustomobject]@{ Package = $msix; Layout = $layout; Probe = (Join-Path $run 'ProbeService.exe'); CheckFrames = (Join-Path $run 'CheckServiceFrames.exe'); CheckDefaultPlayer = (Join-Path $run 'CheckDefaultPlayer.exe') }
