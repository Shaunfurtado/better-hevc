#requires -Version 5.1
# Only for a disposable GitHub-hosted Windows 11 VM in this workflow.
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    $env:GITHUB_WORKFLOW -ne 'Clean Windows media host' -or $env:RUNNER_OS -ne 'Windows') {
    throw 'This fixture may only run inside the dedicated GitHub-hosted clean Windows workflow.'
}
$names = @('Microsoft.HEVCVideoExtension','Microsoft.HEVCVideoExtensions')
Write-Host "Windows $([Environment]::OSVersion.Version), runner architecture $env:RUNNER_ARCH; interactive $([Environment]::UserInteractive)"
Get-AppxPackage | Where-Object { $_.Name -in ($names + @('Microsoft.Windows.Photos','Microsoft.ZuneMusic')) } |
    ForEach-Object { Write-Host "$($_.Name) $($_.Version) $($_.Architecture)" }
# The standard hosted desktop image provisions an OEM codec. Remove only these
# two exact SKU identities from this throwaway VM, before testing either route.
foreach ($p in @(Get-AppxProvisionedPackage -Online | Where-Object DisplayName -in $names)) {
    Remove-AppxProvisionedPackage -Online -PackageName $p.PackageName -ErrorAction Stop | Out-Null
}
foreach ($p in @(Get-AppxPackage -AllUsers | Where-Object Name -in $names)) {
    Remove-AppxPackage -AllUsers -Package $p.PackageFullName -ErrorAction Stop
}
if (@(Get-AppxPackage -AllUsers | Where-Object Name -in $names).Count -or
    @(Get-AppxProvisionedPackage -Online | Where-Object DisplayName -in $names).Count) {
    throw 'A Microsoft HEVC package is still registered or provisioned on the runner.'
}
Write-Host 'Verified absence of the two Microsoft HEVC extensions on the disposable runner.'
