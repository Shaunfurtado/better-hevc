#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Before','After')][string]$Phase,
    [Parameter(Mandatory)][string]$Stage,
    [switch]$Client,
    [string]$Report,
    [string]$ExpectedSid
)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$stagePath = (Resolve-Path -LiteralPath $Stage).Path
$service = Join-Path $stagePath 'arm64/service'
$layout = Join-Path $service 'layout'
$movie = Join-Path $repo 'codec/fixtures/main.mov'
$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$admin = ([Security.Principal.WindowsPrincipal]::new($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$groups = (& whoami.exe /groups /fo csv /nh) -join [Environment]::NewLine
$integrity = [regex]::Match($groups,'S-1-16-(\d+)').Groups[1].Value
$session = (Get-Process -Id $PID).SessionId

if ($Client) {
    $result = [ordered]@{ Phase = $Phase; Integrity = $integrity; Elevated = $admin; DefaultPlayerExit = $null; Error = $null }
    Start-Transcript -Path (Join-Path $Report 'client.log') | Out-Null
    try {
        Write-Host "Interactive client user $($id.Name), session $session, integrity S-1-16-$integrity, elevated=$admin"
        if ($id.User.Value -ne $ExpectedSid -or !$session -or $admin -or !$integrity -or [int]$integrity -lt 8192 -or [int]$integrity -ge 12288) {
            throw 'Windows did not provide a non-elevated, medium-integrity token for the registered interactive user.'
        }
        $p = Get-AppxPackage -Name BetterHEVC.OpenDecoder
        if ($Phase -eq 'After') {
            if (!$p -or $p.InstallLocation -ne $layout) { throw 'Limited client cannot see the intended development layout.' }
            & (Join-Path $service 'ProbeService.exe') $p.PackageFamilyName | Out-Host
            $result.ProbeExit = $LASTEXITCODE
        } elseif ($p) { throw 'Baseline requires the test package to be absent.' }

        & (Join-Path $stagePath 'BetterHevc.Check.exe') $movie | Out-Host
        $result.DefaultReaderExit = $LASTEXITCODE
        & (Join-Path $stagePath 'arm64/CheckDefaultPlayer.exe') $movie | Out-Host
        $result.DefaultPlayerExit = $LASTEXITCODE
        if ($Phase -eq 'After') {
            & (Join-Path $repo 'codec/decoder/Test-Pixels.ps1') -Checker (Join-Path $service 'CheckServiceFrames.exe')
            if ($result.ProbeExit) { throw "Named transform activation failed ($($result.ProbeExit))." }
        }
    } catch { $result.Error = $_.Exception.Message }
    finally {
        Stop-Transcript | Out-Null
        $temp = Join-Path $Report 'result.tmp'
        $result | ConvertTo-Json | Set-Content -LiteralPath $temp
        [IO.File]::Move($temp,(Join-Path $Report 'result.json'))
    }
    if ($result.Error) { exit 1 }
    exit 0
}

if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_WORKFLOW -ne 'Clean Windows media host') {
    throw 'This integration test is scoped to the disposable GitHub-hosted media workflow.'
}
$begin = Get-Date
Write-Host "Runner user $($id.Name), session $session, integrity S-1-16-$integrity, elevated=$admin"
if ($Phase -eq 'After') {
    $p = Get-AppxPackage -Name BetterHEVC.OpenDecoder
    if (!$p -or $p.InstallLocation -ne $layout) { throw 'Unexpected development registration.' }
    Write-Host "Package $($p.PackageFullName), architecture $($p.Architecture), signature $($p.SignatureKind)"
    & icacls.exe $layout
    & icacls.exe (Join-Path $layout 'BetterHevcCodecService.dll')
    Write-Host 'Testing app-service activation with the original runner token'
    & (Join-Path $service 'ProbeService.exe') $p.PackageFamilyName | Out-Host
    Write-Host "Original-token activation probe exit $LASTEXITCODE"
}
$taskName = 'BetterHEVC-Service-' + [Guid]::NewGuid().ToString('N')
$dir = [IO.Directory]::CreateDirectory((Join-Path $env:LOCALAPPDATA "Temp/$taskName")).FullName
$scriptPath = $PSCommandPath
$arguments = "-NoProfile -NonInteractive -File `"$scriptPath`" -Client -Phase $Phase -Stage `"$stagePath`" -Report `"$dir`" -ExpectedSid $($id.User.Value)"
$action = New-ScheduledTaskAction -Execute (Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe') -Argument $arguments -WorkingDirectory $repo
$principal = New-ScheduledTaskPrincipal -UserId $id.Name -LogonType Interactive -RunLevel Limited
$ownedTask = $false
try {
    Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal | Out-Null
    $ownedTask = $true
    Start-ScheduledTask -TaskName $taskName
    $output = Join-Path $dir 'result.json'
    $deadline = [DateTime]::UtcNow.AddSeconds(100)
    while (!(Test-Path -LiteralPath $output) -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 500 }
    if (Test-Path -LiteralPath (Join-Path $dir 'client.log')) { Get-Content -LiteralPath (Join-Path $dir 'client.log') | Out-Host }
    if (!(Test-Path -LiteralPath $output)) {
        $info = Get-ScheduledTaskInfo -TaskName $taskName
        throw ('No verified interactive client result; TaskScheduler LastTaskResult=0x{0:X8}.' -f $info.LastTaskResult)
    }
    $result = Get-Content -LiteralPath $output -Raw | ConvertFrom-Json
    "Default Windows.Media.Playback.MediaPlayer, $Phase registration, integrity $($result.Integrity), exit $($result.DefaultPlayerExit)." >> $env:GITHUB_STEP_SUMMARY
    if ($result.Error) { throw $result.Error }
} catch {
    foreach ($log in 'Microsoft-Windows-AppModel-Runtime/Admin','Microsoft-Windows-TWinUI/Operational','Application') {
        $events = Get-WinEvent -FilterHashtable @{LogName=$log; StartTime=$begin} -MaxEvents 50 -ErrorAction SilentlyContinue
        $events | Where-Object { $_.Message -match 'BetterHEVC|backgroundTaskHost|app service' } |
            Select-Object -First 8 TimeCreated,Id,Message | Format-List | Out-Host
    }
    throw
} finally {
    if ($ownedTask) {
        if ((Get-ScheduledTask -TaskName $taskName).State -eq 'Running') { Stop-ScheduledTask -TaskName $taskName }
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
    }
}
