#requires -Version 5.1
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Stage, [switch]$Client, [string]$Report, [string]$ExpectedSid)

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
    $result = [ordered]@{ Integrity=$integrity; Elevated=$admin; Before=$null; After=$null; TracedFrames=$null; NamedPixels=$false; Retail='Untested'; Error=$null }
    Start-Transcript -Path (Join-Path $Report 'client.log') | Out-Null
    $installed = $false
    try {
        Write-Host "Interactive client user $($id.Name), session $session, integrity S-1-16-$integrity, elevated=$admin"
        if ($id.User.Value -ne $ExpectedSid -or !$session -or $admin -or !$integrity -or [int]$integrity -lt 8192 -or [int]$integrity -ge 12288) {
            throw 'Windows did not provide a medium-integrity session for the standard test account.'
        }
        $env:LOCALAPPDATA = [Environment]::GetFolderPath('LocalApplicationData')
        $env:TEMP = [IO.Directory]::CreateDirectory((Join-Path $env:LOCALAPPDATA 'Temp')).FullName
        $env:TMP = $env:TEMP
        if (Get-AppxPackage BetterHEVC.OpenDecoder) { throw 'Standard account already has the test decoder.' }
        if (Get-AppxPackage 'Microsoft.HEVCVideoExtension*') { throw 'Standard account has a Microsoft HEVC decoder.' }
        Write-Host 'Default reader and default MediaPlayer before registration'
        & (Join-Path $stagePath 'BetterHevc.Check.exe') $movie | Out-Host
        & (Join-Path $stagePath 'arm64/CheckDefaultPlayer.exe') $movie | Out-Host
        $result.Before = $LASTEXITCODE

        & (Join-Path $repo 'codec/package/Manage-DevelopmentPackage.ps1') -Action Install -Layout $layout
        $installed = $true
        $p = Get-AppxPackage -Name BetterHEVC.OpenDecoder
        if (!$p -or $p.InstallLocation -ne $layout) { throw 'Standard account registration was not confirmed.' }
        $state = [IO.Directory]::CreateDirectory((Join-Path $env:LOCALAPPDATA "Packages/$($p.PackageFamilyName)/LocalState")).FullName
        $trace = Join-Path $state 'codec-trace.txt'
        [IO.File]::WriteAllText((Join-Path $state 'trace.enable'),'CI')
        Write-Host 'Default MediaPlayer after registration, before deliberate named activation'
        & (Join-Path $stagePath 'arm64/CheckDefaultPlayer.exe') $movie | Out-Host
        $result.After = $LASTEXITCODE
        $lines = if (Test-Path -LiteralPath $trace) { @(Get-Content -LiteralPath $trace) } else { @() }
        $lines | Out-Host
        $result.TracedFrames = @($lines | Where-Object { $_ -match 'frame count=(3|24|48|72)\b' }).Count
        & (Join-Path $stagePath 'BetterHevc.Check.exe') $movie | Out-Host

        & (Join-Path $service 'ProbeService.exe') $p.PackageFamilyName | Out-Host
        $probeExit = $LASTEXITCODE
        & (Join-Path $repo 'codec/decoder/Test-Pixels.ps1') -Checker (Join-Path $service 'CheckServiceFrames.exe')
        if ($probeExit) { throw "Service activation probe returned exit $probeExit." }
        $result.NamedPixels = $true
        if ((Get-AppxPackage Microsoft.Windows.Photos) -and (Get-AppxPackage Microsoft.ZuneMusic)) {
            try {
                & (Join-Path $repo 'native/Test-StockApps.ps1') -Helper (Join-Path $stagePath 'BetterHevc.Check.exe') -FixtureDirectory (Join-Path $repo 'native/tests/fixtures') -TracePackage -RequirePackagePlayback
                $result.Retail = 'Both stock apps passed moving-image, timeline and attributed service-frame checks.'
            } catch { $result.Retail = 'Stock-app playback unverified: ' + $_.Exception.Message }
        } else {
            $result.Retail = 'Stock-app playback untested: one or both apps were absent from the standard account profile.'
        }
        if (Get-AppxPackage 'Microsoft.HEVCVideoExtension*') { throw 'Microsoft HEVC appeared in the standard account during testing.' }
    } catch { $result.Error = $_.Exception.Message }
    finally {
        if ($installed) {
            try { & (Join-Path $repo 'codec/package/Manage-DevelopmentPackage.ps1') -Action Remove }
            catch { $result.Error = 'Cleanup failed: ' + $_.Exception.Message }
        }
        Stop-Transcript | Out-Null
        $result | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $Report 'result.json')
    }
    if ($result.Error) { exit 1 }
    exit 0
}

if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_WORKFLOW -ne 'Clean Windows media host' -or !$admin) {
    throw 'This account lifecycle test runs only in the disposable hosted Windows media workflow.'
}
$start = Get-Date
$nonce = [Guid]::NewGuid().ToString('N')
$account = 'bh' + $nonce.Substring(0,10)
$secure = ConvertTo-SecureString ('Bh!9'+[Guid]::NewGuid().ToString('N')) -AsPlainText -Force
$channel = 'Microsoft-Windows-BackgroundTaskInfrastructure/Diagnostic'
$enabledHere = $false
$user = New-LocalUser -Name $account -Password $secure -AccountExpires (Get-Date).AddHours(2) -Description 'Temporary service CI test'
try {
    $channelConfig = [Diagnostics.Eventing.Reader.EventLogConfiguration]::new($channel)
    try {
        if (!$channelConfig.IsEnabled) {
            & wevtutil.exe sl $channel /e:true /q:true
            if ($LASTEXITCODE) { throw "Could not enable the background-task diagnostic channel ($LASTEXITCODE)." }
            $enabledHere = $true
        }
    } finally { $channelConfig.Dispose() }
    $userGroup = [Security.Principal.SecurityIdentifier]::new('S-1-5-32-545')
    if (!((Get-LocalGroupMember -SID $userGroup).SID.Value -contains $user.SID.Value)) { Add-LocalGroupMember -SID $userGroup -Member $user.Name }
    $sandbox = [IO.Directory]::CreateDirectory((Join-Path $env:ProgramData "BetterHEVC-CI-$nonce")).FullName
    $reportDir = [IO.Directory]::CreateDirectory((Join-Path $sandbox 'report')).FullName
    $files = @('.github/scripts/Test-HostedCodecService.ps1','codec/package/Manage-DevelopmentPackage.ps1','codec/decoder/Test-Pixels.ps1','native/Test-StockApps.ps1','native/tests/FixtureBars.cs')
    foreach ($rel in $files) {
        $dest = Join-Path $sandbox $rel
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest))
        Copy-Item -LiteralPath (Join-Path $repo $rel) -Destination $dest
    }
    foreach ($rel in 'codec/fixtures','native/tests/fixtures') { Copy-Item -LiteralPath (Join-Path $repo $rel) -Destination (Join-Path $sandbox $rel) -Recurse }
    $arm = [IO.Directory]::CreateDirectory((Join-Path $sandbox 'payload/arm64')).FullName
    Copy-Item -LiteralPath $service -Destination (Join-Path $arm 'service') -Recurse
    Copy-Item -LiteralPath (Join-Path $stagePath 'arm64/CheckDefaultPlayer.exe') -Destination $arm
    Copy-Item -LiteralPath (Join-Path $stagePath 'BetterHevc.Check.exe') -Destination (Join-Path $sandbox 'payload')

    # Only the test account may write its report. The package host receives read/execute
    # access only to the copied service layout, never to the source checkout or job secrets.
    & icacls.exe $sandbox /grant ("*"+$user.SID.Value+':(OI)(CI)(RX)') | Out-Host
    if ($LASTEXITCODE) { throw 'Cannot grant test account read access.' }
    & icacls.exe $reportDir /grant ("*"+$user.SID.Value+':(OI)(CI)(M)') | Out-Host
    if ($LASTEXITCODE) { throw 'Cannot grant test account report access.' }
    Add-Type -Name PackageSid -Namespace HostedMedia -MemberDefinition @"
[System.Runtime.InteropServices.DllImport("userenv.dll", CharSet=System.Runtime.InteropServices.CharSet.Unicode)]
public static extern int DeriveAppContainerSidFromAppContainerName(string name, out System.IntPtr sid);
[System.Runtime.InteropServices.DllImport("advapi32.dll")]
public static extern System.IntPtr FreeSid(System.IntPtr sid);
"@
    $ptr = [IntPtr]::Zero
    $hr = [HostedMedia.PackageSid]::DeriveAppContainerSidFromAppContainerName('BetterHEVC.OpenDecoder_8wjcppe2hdg8e',[ref]$ptr)
    if ($hr -ne 0) { throw "Could not derive the test package SID ($hr)." }
    try { $packageSid = [Security.Principal.SecurityIdentifier]::new($ptr).Value } finally { [void][HostedMedia.PackageSid]::FreeSid($ptr) }
    $testLayout = Join-Path $arm 'service/layout'
    & icacls.exe $testLayout /grant ("*"+$packageSid+':(OI)(CI)(RX)') | Out-Host
    if ($LASTEXITCODE) { throw 'Cannot grant the test package read access to its own layout.' }
    Write-Host "Runner user $($id.Name), session $session, S-1-16-$integrity, elevated=$admin. Starting standard test account."
    $credential = [PSCredential]::new("$env:COMPUTERNAME\$account",$secure)
    $script = Join-Path $sandbox '.github/scripts/Test-HostedCodecService.ps1'
    $payload = Join-Path $sandbox 'payload'
    $argsLine = "-NoProfile -NonInteractive -File `"$script`" -Client -Stage `"$payload`" -Report `"$reportDir`" -ExpectedSid $($user.SID.Value)"
    $clientProcess = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe') -ArgumentList $argsLine -Credential $credential -LoadUserProfile -WindowStyle Hidden -WorkingDirectory $sandbox -PassThru
    if (!$clientProcess.WaitForExit(360000)) { $clientProcess.Kill(); throw 'Standard-user test timed out.' }
    $transcript = Join-Path $reportDir 'client.log'
    if (Test-Path -LiteralPath $transcript) { Get-Content -LiteralPath $transcript | Out-Host }
    $resultFile = Join-Path $reportDir 'result.json'
    if (!(Test-Path -LiteralPath $resultFile)) { throw "Standard-account client produced no report (exit $($clientProcess.ExitCode))." }
    $result = Get-Content -LiteralPath $resultFile -Raw | ConvertFrom-Json
    $result | ConvertTo-Json | Out-Host
    "Standard account (S-1-16-$($result.Integrity)) default player before/after exits $($result.Before)/$($result.After). Service progress events during default playback $($result.TracedFrames); named service pixel test $($result.NamedPixels)." >> $env:GITHUB_STEP_SUMMARY
    $result.Retail >> $env:GITHUB_STEP_SUMMARY
    if ($result.Error) { throw $result.Error }
    if ($clientProcess.ExitCode) { throw "Standard client exited $($clientProcess.ExitCode)." }
    if (Get-AppxPackage -AllUsers -Name 'Microsoft.HEVCVideoExtension*') { throw 'Microsoft HEVC appeared during the test.' }
} catch {
    foreach ($log in 'Microsoft-Windows-AppModel-Runtime/Admin','Microsoft-Windows-TWinUI/Operational','Application') {
        Get-WinEvent -FilterHashtable @{LogName=$log; StartTime=$start} -MaxEvents 50 -ErrorAction SilentlyContinue |
            Where-Object { $_.Message -match 'BetterHEVC|backgroundTaskHost|app service' } |
            Select-Object -First 8 TimeCreated,Id,Message | Format-List | Out-Host
    }
    throw
} finally {
    try {
        # Direct analytic channels such as this one may only be read offline.
        if ($enabledHere) { & wevtutil.exe sl $channel /e:false /q:true }
        $events = @(Get-WinEvent -FilterHashtable @{LogName=$channel; StartTime=$start} -Oldest -MaxEvents 6000 -ErrorAction SilentlyContinue)
        $relevant = @($events | Where-Object { $_.ToXml() -match 'BetterHEVC|BetterHevcCodecService' })
        Write-Host "BackgroundTaskInfrastructure diagnostic events: $($events.Count); mentioning the codec: $($relevant.Count)."
        if (!$relevant.Count) { $relevant = @($events | Select-Object -Last 30) }
        foreach ($event in $relevant | Select-Object -Last 60) {
            # XML includes numeric status fields even when the image lacks a localized event description.
            Write-Host ($event.ToXml())
        }
    } catch { Write-Warning "Background task diagnostic query: $($_.Exception.Message)" }
    $p = Get-AppxPackage -User $user.SID.Value -Name BetterHEVC.OpenDecoder -ErrorAction SilentlyContinue
    if ($p -and $testLayout -and $p.InstallLocation -eq $testLayout) { Remove-AppxPackage -User $user.SID.Value -Package $p.PackageFullName -ErrorAction Continue }
    Remove-LocalUser -SID $user.SID
}
