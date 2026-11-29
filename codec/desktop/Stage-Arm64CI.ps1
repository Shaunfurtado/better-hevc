#requires -Version 5.1
[CmdletBinding()]
param([string]$OutputDirectory, [string]$SourceArchive)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
if (!$OutputDirectory) { $OutputDirectory = Join-Path $repo 'build/arm64-host-test' }
$stage = [IO.Directory]::CreateDirectory([IO.Path]::GetFullPath($OutputDirectory)).FullName
$desktop = [IO.Directory]::CreateDirectory((Join-Path $stage 'desktop')).FullName
$decoder = Join-Path $repo 'build/codec-decoder-arm64'
$build = Join-Path $repo 'build/codec-desktop-arm64'

& (Join-Path $repo 'codec/decoder/build.ps1') -Architecture ARM64 -OutputDirectory $decoder -SourceArchive $SourceArchive
& (Join-Path $PSScriptRoot 'build.ps1') -Architecture ARM64 -OutputDirectory $build -CodecDirectory $decoder
$payload = Join-Path $build 'payload'
foreach ($entry in Get-Content -LiteralPath (Join-Path $payload 'SHA256SUMS.txt')) {
    if ($entry -notmatch '^[0-9A-Fa-f]{64}  ([\w.-]+)$') { throw "Unexpected ARM64 payload entry: $entry" }
    Copy-Item -LiteralPath (Join-Path $payload $Matches[1]) -Destination $desktop
}
Copy-Item -LiteralPath (Join-Path $payload 'SHA256SUMS.txt') -Destination $desktop
$package = & (Join-Path $repo 'codec/package/build.ps1') -Architecture ARM64 -DecoderDirectory $decoder
$service = [IO.Directory]::CreateDirectory((Join-Path $stage 'service')).FullName
$serviceLayout = [IO.Directory]::CreateDirectory((Join-Path $service 'layout')).FullName
Get-ChildItem -LiteralPath $package.Layout | Copy-Item -Destination $serviceLayout -Recurse -Force
Copy-Item -LiteralPath $package.CheckFrames, $package.Probe -Destination $service
Copy-Item -LiteralPath $package.CheckDefaultPlayer -Destination $stage
foreach ($name in 'DecoderCheck.exe','libde265.dll') {
    Copy-Item -LiteralPath (Join-Path $decoder $name) -Destination $stage
}
foreach ($relative in 'CheckDefaultPlayer.exe','DecoderCheck.exe','libde265.dll','desktop/DesktopProbe.exe','desktop/BetterHevcDesktop.dll','desktop/libde265.dll','service/CheckServiceFrames.exe','service/ProbeService.exe','service/layout/BetterHevcCodecService.dll','service/layout/libde265.dll') {
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead((Join-Path $stage $relative)))
    try {
        $reader.BaseStream.Position = 0x3c
        $reader.BaseStream.Position = $reader.ReadInt32()
        if ($reader.ReadUInt32() -ne 0x4550 -or $reader.ReadUInt16() -ne 0xaa64) { throw "$relative is not an ARM64 PE image." }
    } finally { $reader.Dispose() }
}
Write-Output "ARM64 CI payload ready at $stage."
