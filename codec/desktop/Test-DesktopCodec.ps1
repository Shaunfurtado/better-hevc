#requires -Version 5.1
[CmdletBinding()]
param([string]$CodecDirectory, [string]$Fixture, [string]$CheckDefaultPlayer)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
if (!$Fixture) { $Fixture = Join-Path $repo 'codec/fixtures/main.mov' }
$movie = (Resolve-Path -LiteralPath $Fixture).Path
& (Join-Path $PSScriptRoot 'build.ps1') -CodecDirectory $CodecDirectory
$files = Join-Path $repo 'build/codec-desktop/payload'
$setup = Join-Path $files 'DesktopCodec.ps1'
$launcher = Join-Path $files 'BetterHevcDesktopSetup.exe'
$probe = Join-Path $files 'DesktopProbe.exe'
$programDir = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Better HEVC Desktop Codec'
$class = 'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Classes\CLSID\{A2FA982A-9062-4165-A820-A9AF823DD572}'
if ((Test-Path -LiteralPath $programDir) -or (Test-Path -LiteralPath $class)) { throw 'This test requires an initially absent desktop preview.' }
& $probe absent
if ($LASTEXITCODE) { throw 'Expected an initially absent transform.' }
function Measure-DefaultPlayer([string]$phase) {
    if (!$CheckDefaultPlayer) { return }
    Write-Host "Default Windows.Media.Playback.MediaPlayer $phase"
    & $CheckDefaultPlayer $movie
    $code = $LASTEXITCODE
    if ($env:GITHUB_STEP_SUMMARY) {
        "Windows.Media.Playback.MediaPlayer $phase, exit code $code" | Out-File -Append -Encoding utf8 $env:GITHUB_STEP_SUMMARY
    }
    # A runner without a working graphics or audio subsystem can still
    # demonstrate Source Reader selection, which is verified independently.
}
function Invoke-SetupLauncher([string]$Action) {
    $p = Start-Process -FilePath $launcher -ArgumentList '--apply-quiet',$Action -WindowStyle Hidden -Wait -PassThru
    if ($p.ExitCode) { throw "Desktop setup could not $Action (exit $($p.ExitCode))." }
}
Measure-DefaultPlayer 'before installation'
# Each call to the probe starts a fresh Source Reader process.
try {
    Invoke-SetupLauncher Install
    & $setup Install
    & $probe enumerate
    if ($LASTEXITCODE) { throw 'The registered decoder was not discovered and activated.' }
    & $probe auto $movie
    if ($LASTEXITCODE) { throw 'Could not verify automatic Source Reader decoding through the desktop server.' }
    Measure-DefaultPlayer 'with the desktop decoder'
} finally {
    Invoke-SetupLauncher Remove
    & $setup Remove
    & $probe absent
    if ($LASTEXITCODE -or (Test-Path -LiteralPath $programDir) -or (Test-Path -LiteralPath $class)) { throw 'The test installation was not fully removed.' }
}
