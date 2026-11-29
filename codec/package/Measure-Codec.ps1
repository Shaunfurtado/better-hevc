#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Layout,
    [Parameter(Mandatory)][string]$Video,
    [switch]$P010,
    [ValidateRange(3,51)][int]$Runs = 5
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$layoutPath = (Resolve-Path -LiteralPath $Layout).Path
$videoPath = (Resolve-Path -LiteralPath $Video).Path
$direct = (Resolve-Path (Join-Path $root 'build/codec-decoder/DecoderCheck.exe')).Path
$service = (Resolve-Path (Join-Path $layoutPath '../CheckServiceFrames.exe')).Path
$pkg = Get-AppxPackage -Name 'BetterHEVC.OpenDecoder'
if (!$pkg -or $pkg.InstallLocation -ne $layoutPath) { throw 'Register the matching development layout in a test account first.' }

$arguments = @($videoPath)
if ($P010) { $arguments += '--p010' }
$results = @()
$expected = $null
for ($i = 0; $i -le $Runs; $i++) {
    $order = @($direct,$service)
    if ($i % 2) { [Array]::Reverse($order) }
    foreach ($tool in $order) {
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $line = & $tool @arguments
        $watch.Stop()
        if ($LASTEXITCODE -or $line -notmatch '^frames=\d+ size=\d+x\d+ format=(NV12|P010) sha256=[0-9a-f]{64}$') {
            throw "Frame verification failed for $tool"
        }
        if (!$expected) { $expected = $line }
        if ($expected -ne $line) { throw 'Frame count, dimensions, format or SHA-256 differed between runs.' }
        if ($i) {
            $results += [pscustomobject]@{
                Route = if ($tool -eq $direct) { 'In-process decoder' } else { 'Packaged app service' }
                Run = $i
                Milliseconds = [Math]::Round($watch.Elapsed.TotalMilliseconds,1)
            }
        }
    }
}
$results | Group-Object Route | ForEach-Object {
    $t = @($_.Group.Milliseconds | Sort-Object)
    $lo = [int][Math]::Floor(($Runs - 1) / 2)
    $hi = [int][Math]::Ceiling(($Runs - 1) / 2)
    [pscustomobject]@{
        Route = $_.Name; Runs = $Runs; MedianMs = ($t[$lo] + $t[$hi]) / 2
        MinMs = $t[0]; MaxMs = $t[-1]; AllMs = @($_.Group.Milliseconds); Decoded = $expected
    }
}
