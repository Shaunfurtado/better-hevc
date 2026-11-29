#requires -Version 5.1
[CmdletBinding()]
param([string]$CodecDirectory, [string]$OutputDirectory, [ValidateSet('x64','ARM64')][string]$Architecture = 'x64')
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$tools = & (Join-Path $PSScriptRoot '../Get-BuildTools.ps1') -Architecture $Architecture
$suffix = if ($Architecture -eq 'ARM64') { '-arm64' } else { '' }
if (!$CodecDirectory) { $CodecDirectory = Join-Path $repo "build/codec-decoder$suffix" }
if (!(Test-Path -LiteralPath (Join-Path $CodecDirectory 'BetterHevcDecoder.lib'))) {
    & (Join-Path $repo 'codec/decoder/build.ps1') -OutputDirectory $CodecDirectory -Architecture $Architecture
}
$codec = (Resolve-Path -LiteralPath $CodecDirectory).Path
if (!$OutputDirectory) { $OutputDirectory = Join-Path $repo "build/codec-desktop$suffix" }
$out = [IO.Directory]::CreateDirectory([IO.Path]::GetFullPath($OutputDirectory)).FullName
& (Join-Path $PSScriptRoot 'compile.cmd') $tools.Environment $out $codec ($Architecture.ToLowerInvariant()) $tools.HostArchitecture
if ($LASTEXITCODE) { throw 'Could not compile desktop decoder and probe.' }
foreach ($name in 'libde265.dll','LGPL-3.0.txt','GPL-3.0.txt','THIRD-PARTY.txt') {
    Copy-Item -LiteralPath (Join-Path $codec $name) -Destination (Join-Path $out $name)
}
if ($Architecture -eq $tools.HostArchitecture) {
    & (Join-Path $out 'DesktopProbe.exe') direct
    if ($LASTEXITCODE) { throw 'Registration-free desktop COM smoke test failed.' }
}
$payload = [IO.Directory]::CreateDirectory((Join-Path $out 'payload')).FullName
$files = @('BetterHevcDesktop.dll','DesktopProbe.exe','libde265.dll','GPL-3.0.txt','LGPL-3.0.txt','THIRD-PARTY.txt','LICENSE.txt','DesktopCodec.ps1','README.md')
$digests = foreach ($name in $files) {
    $source = if ($name -in 'DesktopCodec.ps1','README.md') { $PSScriptRoot } else { $out }
    $file = if ($name -eq 'LICENSE.txt') { Join-Path $repo 'LICENSE' } else { Join-Path $source $name }
    $dest = Join-Path $payload $name
    Copy-Item -LiteralPath $file -Destination $dest
    (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash + '  ' + $name
}
$digests | Set-Content -LiteralPath (Join-Path $payload 'SHA256SUMS.txt') -Encoding ASCII
if ($Architecture -eq 'ARM64') { return } # Native ARM64 CI payload is CLI-only.
$csc = Join-Path ([Environment]::GetFolderPath('Windows')) 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
$setup = Join-Path $payload 'BetterHevcDesktopSetup.exe'
& $csc /nologo /optimize+ /platform:x64 /target:winexe "/out:$setup" /reference:System.Windows.Forms.dll /reference:System.Drawing.dll "/resource:$(Join-Path $payload 'SHA256SUMS.txt'),SHA256SUMS.txt" "/resource:$(Join-Path $payload 'DesktopCodec.ps1'),DesktopCodec.ps1" (Join-Path $PSScriptRoot 'DesktopSetup.cs')
if ($LASTEXITCODE) { throw 'Could not build desktop setup launcher.' }
$selfTest = Start-Process -FilePath $setup -ArgumentList '--self-test' -WindowStyle Hidden -Wait -PassThru
if ($selfTest.ExitCode) { throw 'Desktop setup launcher could not validate its controls and payload.' }
