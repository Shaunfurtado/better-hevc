#requires -Version 5.1
[CmdletBinding()]
param(
    [string]$DecoderDirectory,
    [string]$OutputDirectory,
    [string]$Publisher = 'CN=Better HEVC Development',
    [version]$PackageVersion = '0.2.0.0'
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
if (!$DecoderDirectory) { $DecoderDirectory = Join-Path $root 'build/codec-decoder' }
if (!$OutputDirectory) { $OutputDirectory = Join-Path $root 'build/codec-package' }
$decoder = (Resolve-Path -LiteralPath $DecoderDirectory).Path
foreach ($name in 'BetterHevcDecoder.lib','de265.lib','libde265.dll') {
    if (!(Test-Path -LiteralPath (Join-Path $decoder $name) -PathType Leaf)) {
        throw "Missing $name. Build codec/decoder before running this script."
    }
}
$finder = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$vs = & $finder -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (!$vs) { throw 'Install Visual Studio C++ x64 Build Tools and a Windows 11 SDK.' }
$vcvars = Join-Path $vs 'VC/Auxiliary/Build/vcvars64.bat'
$output = [IO.Directory]::CreateDirectory([IO.Path]::GetFullPath($OutputDirectory)).FullName
# Use a fresh layout on every build, including after interrupted builds.
$run = [IO.Directory]::CreateDirectory((Join-Path $output ([Guid]::NewGuid().ToString('N')))).FullName
$layout = [IO.Directory]::CreateDirectory((Join-Path $run 'layout')).FullName
$assets = [IO.Directory]::CreateDirectory((Join-Path $layout 'Assets')).FullName
[xml]$manifest = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'AppxManifest.xml'))
$manifest.Package.Identity.Publisher = $Publisher
$manifest.Package.Identity.Version = $PackageVersion.ToString()
$manifest.Save((Join-Path $layout 'AppxManifest.xml'))
foreach ($name in 'libde265.dll','LGPL-3.0.txt','GPL-3.0.txt','THIRD-PARTY.txt') {
    Copy-Item -LiteralPath (Join-Path $decoder $name) -Destination $layout
}
Copy-Item -LiteralPath (Join-Path $root 'LICENSE') -Destination (Join-Path $layout 'LICENSE.txt')
Add-Type -AssemblyName System.Drawing
foreach ($tile in @{ Store = 50; Small = 44; Medium = 150 }.GetEnumerator()) {
    $icon = [Drawing.Icon]::new((Join-Path $root 'src/player.ico'), $tile.Value, $tile.Value)
    try {
        $original = $icon.ToBitmap()
        try {
            $resized = [Drawing.Bitmap]::new($original, $tile.Value, $tile.Value)
            try { $resized.Save((Join-Path $assets ($tile.Key + '.png')), [Drawing.Imaging.ImageFormat]::Png) }
            finally { $resized.Dispose() }
        } finally { $original.Dispose() }
    } finally { $icon.Dispose() }
}
$msix = Join-Path $run 'BetterHevc.OpenDecoder.x64.msix'
& (Join-Path $PSScriptRoot 'compile.cmd') $vcvars $run $decoder $layout $msix | Out-Host
if ($LASTEXITCODE) { throw "Codec compilation or package validation failed ($LASTEXITCODE)." }
[pscustomobject]@{ Package = $msix; Layout = $layout; Probe = (Join-Path $run 'ProbeService.exe'); CheckFrames = (Join-Path $run 'CheckServiceFrames.exe') }
