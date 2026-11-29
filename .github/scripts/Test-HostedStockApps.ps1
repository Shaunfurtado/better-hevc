#requires -Version 5.1
[CmdletBinding()]
param([string]$Capture, [switch]$Combined)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$work = [IO.Directory]::CreateDirectory((Join-Path $repo 'build/host-stock-output')).FullName
function Test-StockDesktop {
    $env:BETTER_HEVC_HOSTED_STOCK_APPS = 'disposable'
    $test = Join-Path $repo 'native/Test-DesktopStockApps.ps1'
    $options = @{}
    if ($Combined) { $options.WithAppServiceLayout = Join-Path $repo 'build/host-test/arm64/service/layout' }
    $start = Get-Date
    try {
        & $test -DesktopDirectory (Join-Path $repo 'build/host-test/arm64/desktop') -Helper (Join-Path $repo 'build/host-test/BetterHevc.Check.exe') -FixtureDirectory (Join-Path $repo 'native/tests/fixtures') -HostedMediumObserver @options
    } finally {
        foreach ($channel in 'Microsoft-Windows-AppModel-Runtime/Admin','Microsoft-Windows-TWinUI/Operational','Application') {
            $events = @(Get-WinEvent -FilterHashtable @{LogName=$channel; StartTime=$start} -MaxEvents 300 -ErrorAction SilentlyContinue | Where-Object { $_.Message -match 'Microsoft.Windows.Photos|Microsoft.ZuneMusic|Photos.exe|Microsoft.Media.Player' })
            Write-Host "$channel app events: $($events.Count)"
            $events | Select-Object -First 15 TimeCreated,Id,LevelDisplayName,Message | Format-List | Out-Host
        }
    }
}
if ($Capture) {
    if ($Capture -notmatch '^[0-9a-f]{32}$' -or !(Test-Path -LiteralPath (Join-Path $work "$Capture.request"))) { throw 'Unrecognized capture.' }
    $output = Join-Path $work "$Capture.log"
    $result = Join-Path $work "$Capture.result"
    Start-Transcript -LiteralPath $output | Out-Null
    $code = '1'
    try {
        Write-Host "Interactive task session $((Get-Process -Id $PID).SessionId)."
        Test-StockDesktop
        $code = '0'
    } catch {
        Write-Host "$($_.Exception.Message) $($_.ScriptStackTrace)"
    } finally {
        Stop-Transcript | Out-Null
        [IO.File]::WriteAllText($result,$code)
    }
    return
}
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    $env:GITHUB_WORKFLOW -ne 'Clean Windows media host' -or $env:RUNNER_OS -ne 'Windows') {
    throw 'Use this launcher only on the disposable hosted Windows test job.'
}
$runnerSession = (Get-Process -Id $PID).SessionId
$explorerSessions = @(Get-Process explorer -ErrorAction SilentlyContinue | ForEach-Object SessionId)
Write-Host "Worker session $runnerSession. Explorer sessions [$($explorerSessions -join ',')]."
$id = [guid]::NewGuid().ToString('N')
$taskName = "BetterHevcStockApps-$id"
$request = Join-Path $work "$id.request"
$result = Join-Path $work "$id.result"
$log = Join-Path $work "$id.log"
$created = $false
try {
    [IO.File]::WriteAllText($request,'interactive stock-app test')
    $principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Highest
    $arguments = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" -Capture ' + $id
    if ($Combined) { $arguments += ' -Combined' }
    $action = New-ScheduledTaskAction -Execute (Join-Path $PSHOME 'powershell.exe') -Argument $arguments -WorkingDirectory $repo
    Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal | Out-Null
    $created = $true
    Start-ScheduledTask -TaskName $taskName
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while (!(Test-Path -LiteralPath $result) -and $timer.Elapsed.TotalMinutes -lt 10) {
        $info = Get-ScheduledTaskInfo -TaskName $taskName
        if ($timer.Elapsed.TotalSeconds -gt 12 -and !(Test-Path -LiteralPath $log) -and (Get-ScheduledTask -TaskName $taskName).State -ne 'Running') {
            Write-Host "No interactive task started (scheduler result $($info.LastTaskResult)). Capturing the worker desktop."
            Test-StockDesktop
            return
        }
        Start-Sleep -Seconds 2
    }
    if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log | Out-Host }
    if (!(Test-Path -LiteralPath $result)) { throw 'Interactive desktop test timed out.' }
    if ([IO.File]::ReadAllText($result) -ne '0') { throw 'Interactive desktop test reported incomplete playback or attribution.' }
} finally {
    if ($created) {
        if ((Get-ScheduledTask -TaskName $taskName).State -eq 'Running') { Stop-ScheduledTask -TaskName $taskName }
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
    }
    foreach ($file in $request,$result,$log) { if ([IO.File]::Exists($file)) { Remove-Item -LiteralPath $file } }
}
