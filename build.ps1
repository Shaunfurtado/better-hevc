#requires -Version 5.1
[CmdletBinding()]
param([string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
if (!$OutputDirectory) { $OutputDirectory = Join-Path $PSScriptRoot 'dist' }
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (!(Test-Path -LiteralPath $compiler)) { throw 'The 64-bit .NET Framework 4.x C# compiler is required.' }
$out = [IO.Path]::GetFullPath($OutputDirectory)
[void][IO.Directory]::CreateDirectory($out)
$sources = @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'src') -Filter '*.cs' | Sort-Object Name | ForEach-Object FullName)
$exe = Join-Path $out 'BetterHevc.exe'
& $compiler /nologo /target:winexe /langversion:5 /platform:x64 /optimize+ /warnaserror+ /codepage:65001 "/out:$exe" "/win32manifest:$PSScriptRoot\src\player.manifest" "/win32icon:$PSScriptRoot\src\player.ico" /r:Microsoft.CSharp.dll /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.IO.Compression.dll /r:System.Web.Extensions.dll @sources
if ($LASTEXITCODE) { throw "Compilation failed with exit code $LASTEXITCODE." }
Get-Item -LiteralPath $exe | Select-Object FullName,Length
