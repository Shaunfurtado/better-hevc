#requires -Version 5.1
[CmdletBinding()]
param([string]$OutputDirectory, [switch]$BuildTests)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
if (!$OutputDirectory) { $OutputDirectory = Join-Path $repo 'dist' }
$out = [IO.Path]::GetFullPath($OutputDirectory)
$work = Join-Path $repo 'build\thumbnail-tools'
[void][IO.Directory]::CreateDirectory($out)
& cmake -S $PSScriptRoot -B $work -G 'Visual Studio 17 2022' -A x64
if ($LASTEXITCODE) { throw 'Install CMake, Visual Studio 2022 C++ build tools and a Windows SDK to build Explorer support.' }
& cmake --build $work --config Release --target BetterHevcThumbnail
if ($LASTEXITCODE) { throw 'The native thumbnail bridge failed to build.' }
$dll = Join-Path $work 'Release\BetterHevcThumbnail.dll'
$exe = Join-Path $out 'BetterHevcThumbnails.exe'
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$sources = @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.cs' -File | ForEach-Object FullName)
& $csc /nologo /target:winexe /langversion:5 /platform:x64 /optimize+ /warnaserror+ /codepage:65001 "/out:$exe" "/resource:$dll,BetterHevcThumbnail.dll" "/win32manifest:$repo\src\player.manifest" "/win32icon:$repo\src\player.ico" /r:System.Windows.Forms.dll /r:System.Drawing.dll @sources
if ($LASTEXITCODE) { throw 'The thumbnail setup utility failed to build.' }
if ($BuildTests) {
    & cmake --build $work --config Release --target CheckTestPattern RunHostedThumbnails
    if ($LASTEXITCODE) { throw 'The thumbnail test probe failed to build.' }
    $testExe = Join-Path $work 'RegistrationChecks.exe'
    & $csc /nologo /target:exe /langversion:5 /platform:x64 /codepage:65001 /warnaserror+ "/out:$testExe" "/resource:$dll,BetterHevcThumbnail.dll" "$PSScriptRoot\ThumbnailState.cs" "$PSScriptRoot\ThumbnailEngine.cs" "$PSScriptRoot\tests\RegistrationChecks.cs"
    if ($LASTEXITCODE) { throw 'The thumbnail regression checks failed to build.' }
    $hostedExe = Join-Path $work 'HostedChecks.exe'
    & $csc /nologo /target:exe /langversion:5 /platform:x64 /codepage:65001 /warnaserror+ "/out:$hostedExe" "/resource:$dll,BetterHevcThumbnail.dll" "$PSScriptRoot\ThumbnailState.cs" "$PSScriptRoot\ThumbnailEngine.cs" "$PSScriptRoot\tests\HostedChecks.cs"
    if ($LASTEXITCODE) { throw 'The hosted thumbnail checks failed to build.' }
}
Get-Item -LiteralPath $exe | Select-Object FullName,Length
