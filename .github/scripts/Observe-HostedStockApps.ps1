#requires -Version 5.1
[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet('H264','Main','Main10','444')][string]$Profile, [string]$ResultFile)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
if ($ResultFile) {
    $state = [ordered]@{ probe=$null; error=$null }
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $admin = ([Security.Principal.WindowsPrincipal]::new($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        $medium = ((whoami.exe /groups /fo csv /nh) -join ' ') -match 'S-1-16-8192'
        if ($admin -or !$medium) { throw 'A verified non-elevated, medium-integrity UI client is required.' }
        $test = Join-Path $repo 'native/Test-StockApps.ps1'
        $options = @{}
        if ($env:BETTER_HEVC_TEST_COMBINED_ACTIVE) {
            $service = Get-AppxPackage -Name BetterHEVC.OpenDecoder
            if (!$service -or $service.PackageFamilyName -ne $env:BETTER_HEVC_TEST_COMBINED_ACTIVE) { throw 'Combined decoder is missing from the normal user context.' }
            $options.TracePackage = $true
        }
        $state.probe = ((& $test -Helper (Join-Path $repo 'build/host-test/BetterHevc.Check.exe') -FixtureDirectory (Join-Path $repo 'native/tests/fixtures') -Profile $Profile -IsolatedDesktop -ObserveOnly -HostedActivationDiagnostics @options) | Out-String) | ConvertFrom-Json
        if ($options.TracePackage) {
            # Inventory runs after all stock-app trace windows close. Its deliberate
            # transform activations cannot contribute to a reported stock app session.
            $catalog = & (Join-Path $repo 'build/host-test/arm64/service/ProbeService.exe') $service.PackageFamilyName
            $state.probe | Add-Member NoteProperty mediumUserCodecCatalog @($catalog)
            $state.probe | Add-Member NoteProperty catalogProbeExitCode $LASTEXITCODE
        }
    } catch { $state.error = $_.Exception.Message + ' ' + $_.ScriptStackTrace }
    $state | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $ResultFile -Encoding UTF8
    return
}
$mediumExe = Join-Path $repo 'build/host-test/RunHostedObserver.exe'
$output = Join-Path ([IO.Path]::GetTempPath()) ('better-hevc-normal-' + [guid]::NewGuid().ToString('N') + '.json')
try {
    & $mediumExe $Profile $output | Out-Host
    if ($LASTEXITCODE -or !(Test-Path -LiteralPath $output)) { throw "Could not run the medium-integrity observer ($LASTEXITCODE)." }
    $record = Get-Content -Raw -LiteralPath $output | ConvertFrom-Json
    if ($record.error) { throw $record.error }
    $record.probe | ConvertTo-Json -Depth 9
} finally {
    if (Test-Path -LiteralPath $output) { Remove-Item -LiteralPath $output }
}
