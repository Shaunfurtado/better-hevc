#requires -Version 5.1
param([Parameter(Mandatory)][ValidateSet('x64','ARM64')][string]$Architecture)

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$component = if ($Architecture -eq 'ARM64') { 'VC.Tools.ARM64' } else { 'VC.Tools.x86.x64' }
$vs = @(& $vswhere -latest -products '*' -requires "Microsoft.VisualStudio.Component.$component" -format json | ConvertFrom-Json)[0]
if (!$vs) { throw "Install Visual Studio C++ tools for $Architecture and the Windows SDK." }
$major = ([Version]$vs.installationVersion).Major
$generator = switch ($major) {
    17 { 'Visual Studio 17 2022' }
    18 { 'Visual Studio 18 2026' }
    default { throw "Unsupported Visual Studio major version $major." }
}
$nativeHost = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
$hostArch = if ($nativeHost -eq 'ARM64') { 'arm64' } else { 'x64' }
[pscustomobject]@{
    Installation = $vs.installationPath
    Environment = (Join-Path $vs.installationPath 'Common7/Tools/VsDevCmd.bat')
    Generator = $generator
    HostArchitecture = $hostArch
}
