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
        $options = @{ OnlyApp=$env:BETTER_HEVC_TEST_TARGET; ProgressFile=($ResultFile + '.progress') }
        if ($env:BETTER_HEVC_TEST_COMBINED_ACTIVE) {
            $service = Get-AppxPackage -Name BetterHEVC.OpenDecoder
            if (!$service -or $service.PackageFamilyName -ne $env:BETTER_HEVC_TEST_COMBINED_ACTIVE) { throw 'Combined decoder is missing from the normal user context.' }
            $options.TracePackage = $true
        }
        $state.probe = ((& $test -Helper (Join-Path $repo 'build/host-test/BetterHevc.Check.exe') -FixtureDirectory (Join-Path $repo 'native/tests/fixtures') -Profile $Profile -IsolatedDesktop -ObserveOnly -HostedActivationDiagnostics @options) | Out-String) | ConvertFrom-Json
    } catch { $state.error = $_.Exception.Message + ' ' + $_.ScriptStackTrace }
    $state | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $ResultFile -Encoding UTF8
    return
}
$mediumExe = Join-Path $repo 'build/host-test/RunHostedObserver.exe'
$report = [ordered]@{profile=$Profile; fixtureSha256=(Get-FileHash -LiteralPath (Join-Path $repo "native/tests/fixtures/$Profile.mov")).Hash; results=@()}
foreach ($name in 'Microsoft.Windows.Photos','Microsoft.ZuneMusic') {
    $output = Join-Path ([IO.Path]::GetTempPath()) ('better-hevc-normal-' + [guid]::NewGuid().ToString('N') + '.json')
    $progress = $output + '.progress'
    try {
        $env:BETTER_HEVC_TEST_TARGET = $name
        Write-Host "Observing $name under normal user token."
        & $mediumExe $Profile $output | Out-Host
        $code = $LASTEXITCODE
        $record = if (Test-Path -LiteralPath $output) { Get-Content -Raw -LiteralPath $output | ConvertFrom-Json }
        if ($record.probe) {
            $report.desktopEnvironment = $record.probe.desktopEnvironment
            $report.results += @($record.probe.results)
        } else {
            $last = if (Test-Path -LiteralPath $progress) { Get-Content -Raw -LiteralPath $progress | ConvertFrom-Json }
            $report.results += [pscustomobject]@{app=$name; incomplete=$true; observerExit=$code; error=$record.error; lastObservation=$last}
        }
        $report.results[-1] | ConvertTo-Json -Depth 7 | Out-Host
    } finally {
        Remove-Item Env:\BETTER_HEVC_TEST_TARGET -ErrorAction SilentlyContinue
        foreach ($path in $output,$progress) { if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path } }
    }
}
$report | ConvertTo-Json -Depth 9
