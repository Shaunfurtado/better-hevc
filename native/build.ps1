#requires -Version 5.1
[CmdletBinding()]
param([string]$OutputDirectory, [switch]$IncludeHostedObserver)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (!$OutputDirectory) { $OutputDirectory = Join-Path $root 'dist' }
$destination = [IO.Directory]::CreateDirectory([IO.Path]::GetFullPath($OutputDirectory))
$intermediate = [IO.Directory]::CreateDirectory((Join-Path $root 'build/native-helper'))
$finder = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
if (!(Test-Path -LiteralPath $finder)) { throw 'Install the Visual Studio x64 C++ build tools and Windows SDK.' }
$installation = & $finder -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (!$installation) { throw 'Visual Studio x64 C++ tools could not be located.' }
$vcvars = Join-Path $installation 'VC/Auxiliary/Build/vcvars64.bat'
$target = Join-Path $destination.FullName 'BetterHevc.Check.exe'
& (Join-Path $PSScriptRoot 'compile.cmd') $vcvars $intermediate.FullName $target $(if ($IncludeHostedObserver) { Join-Path $destination.FullName 'RunHostedObserver.exe' })
if ($LASTEXITCODE) { throw "Native helper compilation failed ($LASTEXITCODE)." }
Get-Item -LiteralPath $target | Select-Object FullName,Length
$compiler = Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
$gui = Join-Path $destination.FullName 'BetterHevc.Windows.exe'
& $compiler /nologo /target:winexe /langversion:5 /platform:x64 /optimize+ /warnaserror+ /codepage:65001 "/out:$gui" "/win32icon:$root/src/player.ico" "/win32manifest:$root/src/player.manifest" /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.Web.Extensions.dll (Join-Path $PSScriptRoot 'ui/WindowsSupport.cs')
if ($LASTEXITCODE) { throw "Windows support interface compilation failed ($LASTEXITCODE)." }
Get-Item -LiteralPath $gui | Select-Object FullName,Length
