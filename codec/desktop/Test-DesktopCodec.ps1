#requires -Version 5.1
[CmdletBinding()]
param([string]$CodecDirectory, [string]$Fixture)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
if (!$Fixture) { $Fixture = Join-Path $repo 'codec/fixtures/main.mov' }
$movie = (Resolve-Path -LiteralPath $Fixture).Path
& (Join-Path $PSScriptRoot 'build.ps1') -CodecDirectory $CodecDirectory
$files = Join-Path $repo 'build/codec-desktop/payload'
$setup = Join-Path $files 'DesktopCodec.ps1'
$probe = Join-Path $files 'DesktopProbe.exe'
$programDir = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Better HEVC Desktop Codec'
$class = 'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Classes\CLSID\{A2FA982A-9062-4165-A820-A9AF823DD572}'
if ((Test-Path -LiteralPath $programDir) -or (Test-Path -LiteralPath $class)) { throw 'This test requires an initially absent desktop preview.' }
& $probe absent
if ($LASTEXITCODE) { throw 'Expected an initially absent transform.' }
# Each call to the probe starts a fresh Source Reader process.
try {
    & $setup Install
    & $setup Install
    & $probe enumerate
    if ($LASTEXITCODE) { throw 'The registered decoder was not discovered and activated.' }
    & $probe auto $movie
    if ($LASTEXITCODE) { throw 'Could not verify automatic Source Reader decoding through the desktop server.' }
} finally {
    & $setup Remove
    & $setup Remove
    & $probe absent
    if ($LASTEXITCODE -or (Test-Path -LiteralPath $programDir) -or (Test-Path -LiteralPath $class)) { throw 'The test installation was not fully removed.' }
}
