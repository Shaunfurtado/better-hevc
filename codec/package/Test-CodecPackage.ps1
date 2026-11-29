#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Layout,
    [Parameter(Mandatory)][string]$MainVideo,
    [Parameter(Mandatory)][string]$Main10Video
)

$ErrorActionPreference = 'Stop'
$layoutPath = (Resolve-Path -LiteralPath $Layout).Path
$probe = (Resolve-Path -LiteralPath (Join-Path $layoutPath '../ProbeService.exe')).Path
$frames = (Resolve-Path -LiteralPath (Join-Path $layoutPath '../CheckServiceFrames.exe')).Path
$main = (Resolve-Path -LiteralPath $MainVideo).Path
$main10 = (Resolve-Path -LiteralPath $Main10Video).Path
$manifest = (Resolve-Path -LiteralPath (Join-Path $layoutPath 'AppxManifest.xml')).Path
$identity = ([xml][IO.File]::ReadAllText($manifest)).Package.Identity
if ($identity.Name -ne 'BetterHEVC.OpenDecoder' -or $identity.Publisher -ne 'CN=Better HEVC Development') {
    throw 'This test runs the development package identity only.'
}
if (Get-AppxPackage -Name $identity.Name) {
    throw 'This account already has Better HEVC Decoder. Use a clean test account to preserve its registration and data.'
}
$registered = $false
try {
    Add-AppxPackage -Register $manifest -ErrorAction Stop
    $registered = $true
    $package = Get-AppxPackage -Name $identity.Name
    if (!$package -or $package.InstallLocation -ne $layoutPath) { throw 'Development package registration failed.' }
    & $probe $package.PackageFamilyName
    if ($LASTEXITCODE) { throw 'Windows could not activate the packaged Media Foundation transform.' }
    & $frames $main
    if ($LASTEXITCODE) { throw 'Packaged decoder failed to return valid NV12 frames.' }
    & $frames $main10 --p010
    if ($LASTEXITCODE) { throw 'Packaged decoder failed to return valid P010 frames.' }
} finally {
    if ($registered) {
        $installed = Get-AppxPackage -Name $identity.Name
        if ($installed -and $installed.InstallLocation -eq $layoutPath) {
            Remove-AppxPackage -Package $installed.PackageFullName -ErrorAction Stop
        }
    }
}
