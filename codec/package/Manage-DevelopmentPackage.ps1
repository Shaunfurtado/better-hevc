#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Install','Status','Remove')][string]$Action,
    [string]$Layout = (Join-Path $PSScriptRoot 'layout')
)

$ErrorActionPreference = 'Stop'
$name = 'BetterHEVC.OpenDecoder'
$publisher = 'CN=Better HEVC Development'
$recordDir = Join-Path $env:LOCALAPPDATA 'Better HEVC/Development'
$recordPath = Join-Path $recordDir 'package-registration.json'
function Read-Package { Get-AppxPackage -Name $name -ErrorAction Stop }
function Test-Match($Package, $Record) {
    # The first release recorded layout and version and accepted x64 exclusively.
    $arch = if ($Record.PSObject.Properties['Architecture']) { $Record.Architecture } else { 'x64' }
    return ($arch -in 'x64','arm64' -and $Package.Name -eq $name -and $Package.Publisher -eq $publisher -and
        $Package.IsDevelopmentMode -and $Package.InstallLocation -eq $Record.Layout -and
        [string]$Package.Version -eq $Record.Version -and
        [string]$Package.Architecture -eq $arch)
}
$mutex = [Threading.Mutex]::new($false, 'Local\BetterHEVC.DevelopmentRegistration')
$held = $false
try {
    try { $held = $mutex.WaitOne(10000) } catch [Threading.AbandonedMutexException] { $held = $true }
    if (!$held) { throw 'Another package operation is in progress.' }
    $existing = @(Read-Package)
    $record = if (Test-Path -LiteralPath $recordPath) {
        Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json
    }
    if ($Action -eq 'Status') {
        if (!$existing) { Write-Output 'Better HEVC development decoder is not registered.' }
        else { $existing | Select-Object Name,Version,Publisher,InstallLocation,IsDevelopmentMode,Status }
        return
    }
    if ($existing.Count -gt 1) { throw 'Multiple matching packages exist. Their registrations have been preserved.' }
    if ($Action -eq 'Remove') {
        if (!$existing) {
            if ($record) { Remove-Item -LiteralPath $recordPath }
            Write-Output 'Better HEVC development decoder is not registered.'
            return
        }
        if (!$record -or !(Test-Match $existing[0] $record)) {
            throw 'This helper does not own the installed version, publisher or layout. Its registration has been preserved.'
        }
        Remove-AppxPackage -Package $existing[0].PackageFullName -ErrorAction Stop
        if (Read-Package) { throw 'Windows still reports a matching package.' }
        Remove-Item -LiteralPath $recordPath
        Write-Output 'Removed Better HEVC development decoder for this account.'
        return
    }
    $layoutPath = (Resolve-Path -LiteralPath $Layout).Path
    $manifest = (Resolve-Path -LiteralPath (Join-Path $layoutPath 'AppxManifest.xml')).Path
    $identity = ([xml][IO.File]::ReadAllText($manifest)).Package.Identity
    if ($identity.Name -ne $name -or $identity.Publisher -ne $publisher -or $identity.ProcessorArchitecture -notin 'x64','arm64') {
        throw 'The selected layout is not a Better HEVC x64 or ARM64 development package.'
    }
    if ($existing) {
        if ($record -and (Test-Match $existing[0] $record) -and $record.Layout -eq $layoutPath -and $record.Version -eq $identity.Version -and [string]$existing[0].Architecture -eq [string]$identity.ProcessorArchitecture) {
            Write-Output 'This Better HEVC development layout is already registered.'
            return
        }
        throw 'A matching package is already registered. Its version and files have been preserved.'
    }
    $dev = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock' -ErrorAction SilentlyContinue
    if (!$dev.AllowDevelopmentWithoutDevLicense) { throw 'This unsigned layout requires a Windows test PC with Developer Mode already enabled.' }
    [void][IO.Directory]::CreateDirectory($recordDir)
    $record = [pscustomobject]@{ Layout = $layoutPath; Version = [string]$identity.Version; Architecture = [string]$identity.ProcessorArchitecture }
    # Save ownership before deployment so an interrupted install can be recovered.
    $temp = Join-Path $recordDir ([Guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllText($temp, ($record | ConvertTo-Json))
        if (Test-Path -LiteralPath $recordPath) { Remove-Item -LiteralPath $recordPath }
        [IO.File]::Move($temp, $recordPath)
    } finally { if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp } }
    Add-AppxPackage -Register $manifest -ErrorAction Stop
    $installed = @(Read-Package)
    if ($installed.Count -ne 1 -or !(Test-Match $installed[0] $record)) { throw 'Windows did not return the expected registration.' }
    Write-Output 'Registered Better HEVC development decoder for this account. Keep its layout folder in place until removal.'
} finally {
    if ($held) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
