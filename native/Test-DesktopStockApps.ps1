#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$DesktopDirectory,
    [string]$Helper,
    [string]$Ffmpeg = 'ffmpeg.exe',
    [string]$FixtureDirectory,
    [ValidateSet('Main','Main10','444')][string]$Profile = 'Main'
)
$ErrorActionPreference = 'Stop'
$kit = (Get-Item -LiteralPath $DesktopDirectory).FullName
$installer = (Get-Item -LiteralPath (Join-Path $kit 'DesktopCodec.ps1')).FullName
$probe = (Get-Item -LiteralPath (Join-Path $kit 'DesktopProbe.exe')).FullName
$harness = Join-Path $PSScriptRoot 'Test-StockApps.ps1'
$directory = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Better HEVC Desktop Codec'
$clsid = '{A2FA982A-9062-4165-A820-A9AF823DD572}'
$registration = "Registry::HKEY_CLASSES_ROOT\CLSID\$clsid"
$expected = Join-Path $directory 'BetterHevcDesktop.dll'
$test = @{ RequireNoMicrosoftHevc=$true; Ffmpeg=$Ffmpeg }
if ($Helper) { $test.Helper = $Helper }
if ($FixtureDirectory) { $test.FixtureDirectory = $FixtureDirectory }

function Assert-NoCompetingPackage {
    if (@(Get-AppxPackage -Name 'Microsoft.HEVCVideoExtension*').Count) { throw 'Microsoft HEVC is registered for this account. Use a clean test host.' }
    if (@(Get-AppxPackage -AllUsers -Name 'Microsoft.HEVCVideoExtension*').Count -or
        @(Get-AppxProvisionedPackage -Online | Where-Object DisplayName -like 'Microsoft.HEVCVideoExtension*').Count) {
        throw 'Microsoft HEVC is staged or provisioned. Use a clean test host.'
    }
    if (@(Get-AppxPackage -Name BetterHEVC.OpenDecoder).Count) { throw 'Use a clean account without the development decoder app service.' }
}
function Assert-DesktopAbsent {
    if ((Test-Path -LiteralPath $directory) -or (Test-Path -LiteralPath $registration)) {
        throw 'The desktop preview or its class is already present. Use a fresh test installation.'
    }
    & $probe absent | Out-Host
    if ($LASTEXITCODE) { throw 'The desktop preview is already discoverable.' }
}
function Invoke-Setup([string]$action) {
    & $installer $action | Out-Host
}
function Observe([string]$format) {
    # ObserveOnly retains negative baseline results. Each invocation generates new
    # filenames, verifies the named app window and closes its own test session.
    try {
        $report = ((& $harness @test -Profile $format -ObserveOnly) | Out-String) | ConvertFrom-Json
    } catch {
        Write-Host $_.ScriptStackTrace
        throw
    }
    $report | ConvertTo-Json -Depth 7 | Out-Host
    return $report
}
Assert-NoCompetingPackage
Assert-DesktopAbsent
$control = Observe 'H264'
if ($control.results.Count -ne 2 -or @($control.results | Where-Object { !$_.playback }).Count) {
    throw 'The H.264 positive control failed. The interactive desktop cannot verify stock-app rendering.'
}
$before = Observe $Profile
$badBaseline = @($before.results | Where-Object { !$_.activated -or !$_.matchedWindow -or !$_.moduleListRead -or $_.desktopModule -or $_.playback })
if ($before.results.Count -ne 2 -or $badBaseline.Count) {
    $before | ConvertTo-Json -Depth 7 | Out-Host
    throw 'Baseline inconclusive. Both stock apps must open the named HEVC file and fail the moving-image test with the preview absent.'
}
$after = $null
try {
    Invoke-Setup Install
    $binding = (Get-Item -LiteralPath (Join-Path $registration 'InprocServer32')).GetValue('')
    if ($binding -ne $expected) { throw 'The registered COM server is outside the canonical test installation.' }
    Assert-NoCompetingPackage
    $after = Observe $Profile
    if ($before.fixtureSha256 -ne $after.fixtureSha256) { throw 'The encoded before and after fixtures differ.' }
    if ($after.results.Count -ne 2 -or @($after.results | Where-Object { !$_.playback -or !$_.matchedWindow -or !$_.moduleListRead -or !$_.desktopModule }).Count) {
        throw 'Desktop A/B did not establish moving HEVC playback with the preview loaded in both target processes.'
    }
    foreach ($saved in $before.results) {
        $sameHost = @($after.results | Where-Object { $_.app -eq $saved.app -and $_.version -eq $saved.version })
        if ($sameHost.Count -ne 1) { throw 'The stock app package changed during the comparison.' }
    }
} finally {
    if ($after) { [pscustomobject]@{ h264Control=$control; absent=$before; installed=$after } | ConvertTo-Json -Depth 8 | Out-Host }
    Invoke-Setup Remove
    Assert-DesktopAbsent
}
Assert-NoCompetingPackage
'PASS clean desktop A/B, both stock apps, moving pixels, target process module and installation removal.'
