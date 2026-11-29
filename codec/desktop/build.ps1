#requires -Version 5.1
[CmdletBinding()]
param([string]$CodecDirectory, [string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
if (!$CodecDirectory) { $CodecDirectory = Join-Path $repo 'build/codec-decoder' }
if (!(Test-Path -LiteralPath (Join-Path $CodecDirectory 'BetterHevcDecoder.lib'))) {
    & (Join-Path $repo 'codec/decoder/build.ps1') -OutputDirectory $CodecDirectory
}
$codec = (Resolve-Path -LiteralPath $CodecDirectory).Path
if (!$OutputDirectory) { $OutputDirectory = Join-Path $repo 'build/codec-desktop' }
$out = [IO.Directory]::CreateDirectory([IO.Path]::GetFullPath($OutputDirectory)).FullName
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (!$vs) { throw 'Visual Studio C++ x64 build tools are required.' }
& (Join-Path $PSScriptRoot 'compile.cmd') (Join-Path $vs 'VC/Auxiliary/Build/vcvars64.bat') $out $codec
if ($LASTEXITCODE) { throw 'Could not compile desktop decoder and probe.' }
foreach ($name in 'libde265.dll','LGPL-3.0.txt','GPL-3.0.txt','THIRD-PARTY.txt') {
    Copy-Item -LiteralPath (Join-Path $codec $name) -Destination (Join-Path $out $name)
}
& (Join-Path $out 'DesktopProbe.exe') direct
if ($LASTEXITCODE) { throw 'Registration-free desktop COM smoke test failed.' }
$payload = [IO.Directory]::CreateDirectory((Join-Path $out 'payload')).FullName
$files = @('BetterHevcDesktop.dll','DesktopProbe.exe','libde265.dll','GPL-3.0.txt','LGPL-3.0.txt','THIRD-PARTY.txt','DesktopCodec.ps1','README.md')
$digests = foreach ($name in $files) {
    $source = if ($name -in 'DesktopCodec.ps1','README.md') { $PSScriptRoot } else { $out }
    $dest = Join-Path $payload $name
    Copy-Item -LiteralPath (Join-Path $source $name) -Destination $dest
    (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash + '  ' + $name
}
$digests | Set-Content -LiteralPath (Join-Path $payload 'SHA256SUMS.txt') -Encoding ASCII
