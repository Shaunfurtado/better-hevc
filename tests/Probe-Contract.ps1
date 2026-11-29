#requires -Version 5.1
[CmdletBinding()]
param([string]$PlayerPath)
$ErrorActionPreference = 'Stop'
if (!$PlayerPath) { $PlayerPath = Join-Path $PSScriptRoot '..\dist\BetterHevc.exe' }
$player = (Get-Item -LiteralPath $PlayerPath).FullName
$folder = [IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())))
$result = Join-Path $folder.FullName 'probe.json'
$missing = Join-Path $folder.FullName 'missing.mov'
function Invoke-Probe([string]$arguments) {
    $process = Start-Process -FilePath $player -ArgumentList $arguments -PassThru -WindowStyle Hidden
    try {
        if (!$process.WaitForExit(15000)) { $process.Kill(); throw 'A diagnostic opened a dialog or hung.' }
        return $process.ExitCode
    } finally { $process.Dispose() }
}
try {
    $arguments = '--private-engine --probe "{0}" "{1}"' -f $missing,$result
    if ((Invoke-Probe $arguments) -ne 1) { throw 'Missing runtime or input must return 1.' }
    $first = [IO.File]::ReadAllText($result)
    $report = $first | ConvertFrom-Json
    if ($report.success -ne $false -or $report.exitReason -notin @('runtime-missing','file-missing')) { throw 'Failure report was incorrect.' }
    if ($first.Contains($missing) -or $first.Contains('missing.mov')) { throw 'Report contained a private input name.' }
    if ((Invoke-Probe $arguments) -ne 2 -or $first -cne [IO.File]::ReadAllText($result)) { throw 'An existing report was overwritten.' }
    if ((Invoke-Probe '--probe') -ne 2) { throw 'Invalid syntax must return 2.' }
    'PASS failure reporting, privacy, existing-file protection and argument validation'
} finally {
    if ([IO.File]::Exists($result)) { [IO.File]::Delete($result) }
    [IO.Directory]::Delete($folder.FullName)
}
