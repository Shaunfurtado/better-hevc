#requires -Version 5.1
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:BETTER_HEVC_RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    $env:BETTER_HEVC_HOSTED_THUMBNAILS -ne 'disposable' -or $env:RUNNER_ARCH -ne 'X64') {
    throw 'This test changes real thumbnail registrations. Use the opted-in GitHub-hosted x64 CI job.'
}
$repo = Split-Path $PSScriptRoot -Parent
& (Join-Path $PSScriptRoot 'build.ps1') -BuildTests
$tools = Join-Path $repo 'build/thumbnail-tools'
& (Join-Path $tools 'Release/RunHostedThumbnails.exe') (Join-Path $tools 'Release/CheckTestPattern.exe') (Join-Path $repo 'native/tests/fixtures/Main.mov') (Join-Path $PSScriptRoot 'tests/fixtures/Main10.mp4') (Join-Path $PSScriptRoot 'tests/fixtures/H264.mp4')
if ($LASTEXITCODE) { throw 'Hosted Explorer thumbnail acceptance failed. See the previous diagnostic and restoration output.' }
