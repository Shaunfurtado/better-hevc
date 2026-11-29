#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$DesktopDirectory,
    [string]$Helper,
    [string]$Ffmpeg = 'ffmpeg.exe',
    [string]$FixtureDirectory,
    [ValidateSet('Main','Main10','444')][string]$Profile = 'Main',
    [switch]$HostedMediumObserver,
    [string]$WithAppServiceLayout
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
$test = @{ RequireNoMicrosoftHevc=$true; Ffmpeg=$Ffmpeg; IsolatedDesktop=$true }
$serviceInstalled = $false
$manage = Join-Path $PSScriptRoot '../codec/package/Manage-DevelopmentPackage.ps1'
if ($WithAppServiceLayout) { $WithAppServiceLayout = (Resolve-Path -LiteralPath $WithAppServiceLayout).Path }
if ($Helper) { $test.Helper = $Helper }
if ($FixtureDirectory) { $test.FixtureDirectory = $FixtureDirectory }

function Assert-NoCompetingPackage {
    if (@(Get-AppxPackage -Name 'Microsoft.HEVCVideoExtension*').Count) { throw 'Microsoft HEVC is registered for this account. Use a clean test host.' }
    if (@(Get-AppxPackage -AllUsers -Name 'Microsoft.HEVCVideoExtension*').Count -or
        @(Get-AppxProvisionedPackage -Online | Where-Object DisplayName -like 'Microsoft.HEVCVideoExtension*').Count) {
        throw 'Microsoft HEVC is staged or provisioned. Use a clean test host.'
    }
    $service = @(Get-AppxPackage -Name BetterHEVC.OpenDecoder)
    if ($serviceInstalled) {
        if ($service.Count -ne 1 -or $service[0].InstallLocation -ne $WithAppServiceLayout -or $service[0].Publisher -ne 'CN=Better HEVC Development') {
            throw 'The expected independent development package identity is unavailable.'
        }
    } elseif ($service.Count) { throw 'Use a clean account without the development decoder app service.' }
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
        if ($HostedMediumObserver) {
            Assert-NoCompetingPackage
            $observer = Join-Path $PSScriptRoot '../.github/scripts/Observe-HostedStockApps.ps1'
            $report = ((& $observer -Profile $format) | Out-String) | ConvertFrom-Json
        } else {
            $report = ((& $harness @test -Profile $format -ObserveOnly) | Out-String) | ConvertFrom-Json
        }
    } catch {
        Write-Host $_.ScriptStackTrace
        throw
    }
    $report | ConvertTo-Json -Depth 7 | Out-Host
    return $report
}
Assert-NoCompetingPackage
Assert-DesktopAbsent
Write-Host 'H.264 playback control before installation'
$control = Observe 'H264'
Write-Host 'HEVC with the desktop decoder absent'
$before = Observe $Profile
try {
    Invoke-Setup Install
    $binding = (Get-Item -LiteralPath (Join-Path $registration 'InprocServer32')).GetValue('')
    if ($binding -ne $expected) { throw 'The registered COM server is outside the canonical test installation.' }
    if ($WithAppServiceLayout) {
        & $manage -Action Install -Layout $WithAppServiceLayout | Out-Host
        $serviceInstalled = $true
        Assert-NoCompetingPackage
        $package = Get-AppxPackage -Name BetterHEVC.OpenDecoder
        Write-Host "Combined test package $($package.PackageFamilyName), $($package.Architecture), $($package.Status)"
        $env:BETTER_HEVC_TEST_COMBINED_ACTIVE = $package.PackageFamilyName
        [void][IO.Directory]::CreateDirectory((Join-Path $env:LOCALAPPDATA ("Packages\"+$package.PackageFamilyName+'\LocalState')))
        $test.TracePackage = $true
    }
    Assert-NoCompetingPackage
    Write-Host "HEVC with the desktop decoder installed (packaged service also registered=$serviceInstalled)"
    $after = Observe $Profile
} finally {
    try {
        Remove-Item Env:\BETTER_HEVC_TEST_COMBINED_ACTIVE -ErrorAction SilentlyContinue
        [void]$test.Remove('TracePackage')
        if ($WithAppServiceLayout) { & $manage -Action Remove | Out-Host }
        $serviceInstalled = $false
    } finally {
        Invoke-Setup Remove
        Assert-DesktopAbsent
    }
}
Assert-NoCompetingPackage
$removed = $null
$changed = @($after.results | Where-Object {
    $name = $_.app
    $_.playback -and @($before.results | Where-Object { $_.app -eq $name -and !$_.playback }).Count
})
if ($changed.Count) {
    Write-Host 'HEVC after desktop decoder removal'
    $removed = Observe $Profile
}
function ResultFor($phase, $name) { $phase.results | Where-Object app -eq $name | Select-Object -First 1 }
function CodecUnavailable($result) {
    $result -and $result.activated -and ($result.matchedWindow -or $result.reportedMissingCodec -or $result.reportedOpenError) -and !$result.playback
}
$verdicts = @(foreach ($name in 'Microsoft.Windows.Photos','Microsoft.ZuneMusic') {
    $positive = ResultFor $control $name
    $base = ResultFor $before $name
    $installed = ResultFor $after $name
    $removedResult = ResultFor $removed $name
    $sameInputs = $base.version -and $base.version -eq $installed.version -and $before.fixtureSha256 -eq $after.fixtureSha256
    $effect = $sameInputs -and $positive.playback -and (CodecUnavailable $base) -and $installed.playback -and $installed.matchedWindow
    $module = $effect -and $installed.moduleListRead -and $installed.desktopModule
    $reversal = $effect -and (CodecUnavailable $removedResult) -and $removedResult.version -eq $base.version -and $removed.fixtureSha256 -eq $before.fixtureSha256
    [pscustomobject]@{ app=$name; h264Control=[bool]$positive.playback; baselineFileOpened=[bool]$base.matchedWindow
        baselineCodecError=[bool]$base.reportedMissingCodec; baselineOpenError=[bool]$base.reportedOpenError; installedRendered=[bool]$installed.playback
        targetProcessModuleLoaded=[bool]$installed.desktopModule; beforeAfterPlaybackChange=[bool]$effect
        playbackReversedOnRemoval=[bool]$reversal; targetProcessAttribution=[bool]$module
        packagePlaybackAttributed=($effect -and $installed.attributedPlayback); packageCorrelatedSessions=$installed.sustainedSessions
        installedMissingCodec=[bool]$installed.reportedMissingCodec; installedOpenError=[bool]$installed.reportedOpenError }
})
$verdicts | ConvertTo-Json -Depth 5 | Out-Host
if (@($verdicts | Where-Object { !$_.targetProcessAttribution -and !$_.packagePlaybackAttributed }).Count) { throw 'Stock-app decoder attribution remains incomplete. See the independent app and removal observations above.' }
'PASS clean desktop A/B, both stock apps, moving pixels, target process module and installation removal.'
