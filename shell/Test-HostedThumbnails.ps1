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
# The runner's logged-on administrator remains an admin identity even when its
# token is filtered. Give the shell broker an actual non-administrator profile.
$nonce = [guid]::NewGuid().ToString('N')
$name = 'bhthumb' + $nonce.Substring(0,10)
$task = 'BetterHEVC-thumbnails-' + $nonce
$work = [IO.Directory]::CreateDirectory((Join-Path $env:ProgramData $task)).FullName
$result = [IO.Directory]::CreateDirectory((Join-Path $work 'results')).FullName
$secret = [guid]::NewGuid().ToString('N') + 'aA1!'
$ephemeral = $null
$process = $null
try {
    $ephemeral=New-LocalUser -Name $name -Password (ConvertTo-SecureString $secret -AsPlainText -Force) -Description 'Ephemeral thumbnail acceptance account'
    $users=Get-LocalGroup -SID 'S-1-5-32-545'
    if (!(Get-LocalGroupMember -Group $users | Where-Object SID -eq $ephemeral.SID)) { Add-LocalGroupMember -Group $users -Member $name }
    foreach ($permission in @(@($work,'ReadAndExecute'),@($result,'Modify'))) {
        $acl=Get-Acl -LiteralPath $permission[0]
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($ephemeral.SID,$permission[1],'ContainerInherit,ObjectInherit','None','Allow'))
        Set-Acl -LiteralPath $permission[0] -AclObject $acl
    }
    foreach ($file in @((Join-Path $tools 'HostedChecks.exe'),(Join-Path $tools 'Release/CheckTestPattern.exe'),
        (Join-Path $repo 'native/tests/fixtures/Main.mov'),(Join-Path $PSScriptRoot 'tests/fixtures/Main10.mp4'),(Join-Path $PSScriptRoot 'tests/fixtures/H264.mp4'))) {
        Copy-Item -LiteralPath $file -Destination $work
    }
    $worker=Join-Path $work 'check.ps1'
    @'
$ErrorActionPreference='Stop'
$env:GITHUB_ACTIONS='true'
$env:BETTER_HEVC_HOSTED_THUMBNAILS='disposable'
$env:BETTER_HEVC_RUNNER_ENVIRONMENT='github-hosted'
$log=Join-Path $PSScriptRoot 'results/output.txt'
$status=1
try {
    Set-Location -LiteralPath $PSScriptRoot
    "Dedicated standard profile: $env:USERNAME. Session: $([Diagnostics.Process]::GetCurrentProcess().SessionId)." | Set-Content -LiteralPath $log
    & .\HostedChecks.exe (Join-Path $PSScriptRoot 'CheckTestPattern.exe') (Join-Path $PSScriptRoot 'Main.mov') (Join-Path $PSScriptRoot 'Main10.mp4') (Join-Path $PSScriptRoot 'H264.mp4') 2>&1 | ForEach-Object { $_.ToString() } | Add-Content -LiteralPath $log
    $status=$LASTEXITCODE
} catch { $_ | Out-String | Add-Content -LiteralPath $log }
finally { [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'results/exit.txt'),[string]$status) }
exit $status
'@ | Set-Content -LiteralPath $worker -Encoding UTF8
    $exe=Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell/v1.0/powershell.exe'
    $credential=[Management.Automation.PSCredential]::new("$env:COMPUTERNAME\$name",(ConvertTo-SecureString $secret -AsPlainText -Force))
    if ((Get-Service seclogon).Status -ne 'Running') { Start-Service seclogon }
    $process=Start-Process -FilePath $exe -ArgumentList ('-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "'+$worker+'"') -WorkingDirectory $work -Credential $credential -LoadUserProfile -WindowStyle Hidden -PassThru
    Write-Host "Started the dedicated standard-account worker in session $($process.SessionId)."
    $finished=$process.WaitForExit(180000)
    $output=Join-Path $result 'exit.txt'
    $log=Join-Path $result 'output.txt'
    if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log }
    if (!$finished) { throw 'Dedicated standard-account worker exceeded three minutes.' }
    if (!(Test-Path -LiteralPath $output)) { throw "Standard-account PowerShell did not return a result (exit $($process.ExitCode))." }
    if ([IO.File]::ReadAllText($output) -ne '0') { throw 'Dedicated standard-account thumbnail acceptance failed.' }
} finally {
    if ($process) { if (!$process.HasExited) { $process.Kill() }; $process.Dispose() }
    if ($ephemeral) { Remove-LocalUser -SID $ephemeral.SID }
}
