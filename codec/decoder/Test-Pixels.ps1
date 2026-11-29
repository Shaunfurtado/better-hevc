#requires -Version 5.1
[CmdletBinding()]
param([string]$Checker)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
if (!$Checker) { $Checker = Join-Path $root 'build/codec-decoder/DecoderCheck.exe' }
$cases = @(
    @{ Name='main';   Format='NV12'; Hash='8eb336683ecc9e97511e59e3fa5278c4e8e2bebd575a95271fb89c18c5465878' },
    @{ Name='main10'; Format='P010'; Hash='cb6da767f57db02d87b50c51574e70a10c8078fe9b049c927195045fc0d8bf1e' },
    @{ Name='rext';   Format='NV12'; Hash='9e70f7f190487ec1a6222579d2761225eac5ec559badce04781455d73f32e7bc' }
)
foreach ($case in $cases) {
    $arguments = @((Join-Path $root ("codec/fixtures/" + $case.Name + '.mov')))
    if ($case.Format -eq 'P010') { $arguments += '--p010' }
    $result = & $Checker @arguments
    $expected = "frames=12 size=96x64 format=$($case.Format) sha256=$($case.Hash)"
    if ($LASTEXITCODE -ne 0 -or $result -cne $expected) { throw "Unexpected decoded frames for $($case.Name): $result" }
    Write-Host "$($case.Name) matched all 12 frames."
}
