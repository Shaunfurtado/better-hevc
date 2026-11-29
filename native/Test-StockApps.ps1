#requires -Version 5.1
[CmdletBinding()]
param(
    [string]$Helper,
    [string]$Ffmpeg = 'ffmpeg.exe',
    [string]$FixtureDirectory,
    [ValidateSet('Main','Main10','444','H264')][string]$Profile = 'Main',
    [switch]$RequireNoMicrosoftHevc,
    [switch]$TracePackage,
    [switch]$RequirePackagePlayback,
    [switch]$ObserveOnly,
    [switch]$IsolatedDesktop,
    [switch]$HostedActivationDiagnostics,
    [ValidateSet('Microsoft.Windows.Photos','Microsoft.ZuneMusic')][string]$OnlyApp,
    [string]$ProgressFile
)
$ErrorActionPreference = 'Stop'
if (!$Helper) { $Helper = Join-Path $PSScriptRoot '../dist/BetterHevc.Check.exe' }
$helperPath = (Get-Item -LiteralPath $Helper).FullName

function Get-MicrosoftHevc {
    @(Get-AppxPackage -Name 'Microsoft.HEVCVideoExtension*' | ForEach-Object PackageFullName)
}
function Assert-NoMicrosoftHevc {
    if (@(Get-MicrosoftHevc).Count) { throw 'The current test user has a Microsoft HEVC extension registered.' }
    # Staged packages can be registered at app startup. In strict mode, require visibility
    # across users and provisioning as well as a post-playback check.
    if (@(Get-AppxPackage -Name 'Microsoft.HEVCVideoExtension*' -AllUsers).Count -or
        @(Get-AppxProvisionedPackage -Online | Where-Object DisplayName -like 'Microsoft.HEVCVideoExtension*').Count) {
        throw 'Windows has a staged or provisioned Microsoft HEVC extension.'
    }
}
if ($RequireNoMicrosoftHevc) { Assert-NoMicrosoftHevc }
if (![Environment]::UserInteractive) { throw 'Run on an unlocked interactive Windows desktop.' }
$packageNames = @('Microsoft.Windows.Photos','Microsoft.ZuneMusic')
$hosts = @{}
foreach ($name in $packageNames) {
    $hosts[$name] = Get-AppxPackage -Name $name | Select-Object -First 1
    if (!$hosts[$name]) { throw "Install the stock app $name in the test account." }
}
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
if (!('FixtureBars' -as [type])) { Add-Type -Path (Join-Path $PSScriptRoot 'tests/FixtureBars.cs') }
[void][FixtureBars]::SetProcessDPIAware()
$root = [Windows.Automation.AutomationElement]::RootElement
$scope = [Windows.Automation.TreeScope]
$all = [Windows.Automation.Condition]::TrueCondition
$desktopDll = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Better HEVC Desktop Codec/BetterHevcDesktop.dll'
$desktopDll = [IO.Path]::GetFullPath($desktopDll)

function Find-Named($element, $property, $value) {
    $match = New-Object Windows.Automation.PropertyCondition($property, $value)
    $element.FindFirst($scope::Descendants, $match)
}

function Get-LiveProcess([int]$processId) {
    if ($processId -le 0) { return }
    Get-Process -Id $processId -ErrorAction SilentlyContinue
}

function In-Package($process, $package) {
    if (!$process) { return $false }
    [FixtureBars]::PackageFamily($process.Id) -eq $package.PackageFamilyName -or
        ($process.Path -and $process.Path.StartsWith(($package.InstallLocation + '\'), [StringComparison]::OrdinalIgnoreCase))
}

function Get-TargetWindow($package, [string]$name) {
    $stem = [IO.Path]::GetFileNameWithoutExtension($name)
    foreach ($window in $root.FindAll($scope::Children, $all)) {
        $process = Get-LiveProcess $window.Current.ProcessId
        if (!$process -or ($process.ProcessName -ne 'ApplicationFrameHost' -and !(In-Package $process $package))) { continue }
        $target = Find-Named $window ([Windows.Automation.AutomationElement]::NameProperty) $name
        if (!$target) { $target = Find-Named $window ([Windows.Automation.AutomationElement]::NameProperty) $stem }
        if (!$target) { continue }
        $app = Get-LiveProcess $target.Current.ProcessId
        if (In-Package $app $package) {
            return @{ Window = $window; AppId = $app.Id }
        }
    }
}

function Get-AppViews($package) {
    foreach ($w in $root.FindAll($scope::Children,$all)) {
        $process = Get-LiveProcess $w.Current.ProcessId
        if (!$process -or ($process.ProcessName -ne 'ApplicationFrameHost' -and !(In-Package $process $package))) { continue }
        $packageProcesses = @{}
        $ids = New-Object 'System.Collections.Generic.HashSet[string]'
        $missingCodec = $false
        $openError = $false
        $appId = if (In-Package $process $package) { $process.Id } else { 0 }
        foreach ($control in $w.FindAll($scope::Descendants,$all)) {
            $processId = [int]$control.Current.ProcessId
            if ($processId -lt 1) { continue }
            if (!$packageProcesses.ContainsKey($processId)) { $packageProcesses[$processId] = In-Package (Get-LiveProcess $processId) $package }
            if (!$packageProcesses[$processId]) { continue }
            $appId = $processId
            if ($control.Current.Name -match '(?i)0xC00D5212|HEVC Video Extensions?|missing codec|codec is missing|codec.*is required') { $missingCodec = $true }
            if ($control.Current.Name -match "(?i)0xC00D[0-9a-f]{4}|(?:can.t|cannot|couldn.t|unable to) (?:open|play)|unsupported (?:format|encoding)|format (?:is not|isn.t) supported") { $openError = $true }
            # Fixed accessibility IDs only, never document titles, account or screen contents.
            $id = $control.Current.AutomationId
            if ($id -match '^[a-zA-Z][a-zA-Z.]{1,64}$' -and $ids.Count -lt 50) { [void]$ids.Add($id) }
        }
        if ($appId) { [pscustomobject]@{ Window=$w; ProcessId=$appId; Controls=@($ids | Sort-Object); MissingCodec=$missingCodec; OpenError=$openError } }
    }
}

function Get-TraceLines {
    if ($tracePath -and (Test-Path -LiteralPath $tracePath)) { Get-Content -LiteralPath $tracePath }
}
function Save-Observation($app, $stage, $details) {
    if (!$ProgressFile) { return }
    [pscustomobject]@{ app=$app; stage=$stage; observation=$details } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $ProgressFile -Encoding UTF8
}
function Open-WithShell($flag, $path) {
    $child = New-Object Diagnostics.Process
    try {
        $child.StartInfo = New-Object Diagnostics.ProcessStartInfo($helperPath, ($flag+' "'+$path+'"'))
        $child.StartInfo.UseShellExecute = $false
        $child.StartInfo.CreateNoWindow = $true
        $child.StartInfo.RedirectStandardOutput = $true
        [void]$child.Start()
        if (!$child.WaitForExit(8000)) {
            try { $child.Kill() } catch [InvalidOperationException] { }
            return [pscustomobject]@{ launched=$false; hresult='handoff-timeout' }
        }
        $child.StandardOutput.ReadToEnd() | ConvertFrom-Json
    } finally { $child.Dispose() }
}

function Wait-WinRtResult($operation, $type, $timeout=2500) {
    $asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation' + [char]96 + '1'
    } | Select-Object -First 1
    $task = $asTask.MakeGenericMethod($type).Invoke($null,@($operation))
    if ($task.Wait($timeout)) { $task.Result }
}
function Open-TargetedFile($package, $path) {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $fileType = [Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime]
    $launcher = [Windows.System.Launcher,Windows.System,ContentType=WindowsRuntime]
    $options = [Windows.System.LauncherOptions,Windows.System,ContentType=WindowsRuntime]::new()
    $options.TargetApplicationPackageFamilyName = $package.PackageFamilyName
    $file = Wait-WinRtResult ($fileType::GetFileFromPathAsync($path)) $fileType 4000
    Wait-WinRtResult ($launcher::LaunchFileAsync($file,$options)) ([bool]) 6000
}
function Close-TestMediaSession($package, [string]$name, $priorHandles) {
    # Player can hide the filename in its playback UI. Its media controls still
    # identify the exact document before closing a newly opened app window.
    $windows = @($root.FindAll($scope::Children,$all) | Where-Object {
        $_.Current.Name -eq 'Media Player' -and $_.Current.NativeWindowHandle -notin $priorHandles -and
        (Get-LiveProcess $_.Current.ProcessId).ProcessName -in 'ApplicationFrameHost','Microsoft.Media.Player'
    })
    if ($windows.Count -ne 1) { return }
    try {
        Add-Type -AssemblyName System.Runtime.WindowsRuntime
        $managerType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager,Windows.Media.Control,ContentType=WindowsRuntime]
        $mediaType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties,Windows.Media.Control,ContentType=WindowsRuntime]
        $manager = Wait-WinRtResult ($managerType::RequestAsync()) $managerType
        $sessions = @($manager.GetSessions() | Where-Object { $_.SourceAppUserModelId -like ($package.PackageFamilyName + '!*') })
        if ($sessions.Count -ne 1) { return }
        $media = Wait-WinRtResult ($sessions[0].TryGetMediaPropertiesAsync()) $mediaType
        if ($media.Title -in $name,[IO.Path]::GetFileNameWithoutExtension($name)) {
            $windows[0].GetCurrentPattern([Windows.Automation.WindowPattern]::Pattern).Close()
        }
    } catch { Write-Verbose 'The media session could not be identified for closing.' }
}

function Test-Host($package, [string]$flag, [string]$path) {
    $name = [IO.Path]::GetFileName($path)
    Save-Observation $package.Name 'checking existing windows' $null
    if (@(Get-AppViews $package).Count) {
        return [pscustomobject]@{ app=$package.Name; version=[string]$package.Version; playback=$false; reason='pre-existing app window left untouched' }
    }
    $priorHandles = @($root.FindAll($scope::Children, $all) | ForEach-Object { $_.Current.NativeWindowHandle })
    $lineStart = @(Get-TraceLines).Count
    $target = $null
    $positions = New-Object 'System.Collections.Generic.List[double]'
    $patterns = New-Object 'System.Collections.Generic.HashSet[int]'
    $activated = $false
    $moduleListRead = $false
    $desktopModule = $false
    $microsoftModule = $false
    $namedWindow = $false
    $missingControls = @()
    $explicitMissing = $false
    $explicitOpenError = $false
    $targeted = $null
    $startEntry = $null
    $processesSeen = New-Object 'System.Collections.Generic.HashSet[string]'
    $lastSnapshot = -2
    $minimum = 0
    $maximum = 0
    try {
        Save-Observation $package.Name 'opening original through shell' $null
        $launch = Open-WithShell $flag $path
        $activated = $launch.launched
        Save-Observation $package.Name 'shell handoff complete' $launch
        if ($activated -or $HostedActivationDiagnostics) {
            $timer = [Diagnostics.Stopwatch]::StartNew()
            $restarted = $false
            while ($timer.Elapsed.TotalSeconds -lt 20) {
                try {
                    if ($HostedActivationDiagnostics -and !$target -and $timer.Elapsed.TotalSeconds -gt $lastSnapshot+1) {
                        $lastSnapshot = $timer.Elapsed.TotalSeconds
                        foreach ($p in Get-Process Photos,Microsoft.Photos,Microsoft.Media.Player,Music.UI -ErrorAction SilentlyContinue) {
                            if (In-Package $p $package) { [void]$processesSeen.Add("$($p.ProcessName), session=$($p.SessionId), window=$($p.MainWindowHandle -ne 0)") }
                        }
                        if ($null -eq $targeted -and $lastSnapshot -gt 4) {
                            try { $targeted = [string](Open-TargetedFile $package $path) }
                            catch { $targeted = 'failed 0x' + $_.Exception.HResult.ToString('X8') }
                            if ($targeted -eq 'True') { $activated = $true }
                            Save-Observation $package.Name 'targeted WinRT handoff' @{ shell=$launch.hresult; winrt=$targeted; processes=@($processesSeen | Sort-Object) }
                        }
                    }
                    if (!$target) {
                        $target = Get-TargetWindow $package $name
                        if (!$target) { Start-Sleep -Milliseconds 120; continue }
                        $namedWindow = $true
                        [void][FixtureBars]::SetForegroundWindow($target.Window.Current.NativeWindowHandle)
                    }
                    $window = $target.Window
                    # Read this app process only. A shared frame host or thumbnail process
                    # may load an independent transform for unrelated work.
                    try {
                        $modules = (Get-LiveProcess $target.AppId).Modules
                        if ($modules -and $modules.Count -gt 0) {
                            $moduleListRead = $true
                            foreach ($module in $modules) {
                                if ($module.FileName -eq $desktopDll) { $desktopModule = $true }
                                if ($module.ModuleName -in 'HEVCDECODER_STORE.dll','hevcdecoder.dll') { $microsoftModule = $true }
                            }
                        }
                    } catch [ComponentModel.Win32Exception] { }
                    $slider = Find-Named $window ([Windows.Automation.AutomationElement]::AutomationIdProperty) 'ProgressSlider'
                    if ($slider) {
                        $range = $slider.GetCurrentPattern([Windows.Automation.RangeValuePattern]::Pattern).Current
                        if ($range.Maximum -gt $range.Minimum) {
                            $positions.Add(100 * ($range.Value - $range.Minimum) / ($range.Maximum - $range.Minimum))
                        }
                    }
                    $rect = $window.Current.BoundingRectangle
                    $color = [FixtureBars]::Pattern($rect.Left,$rect.Top,$rect.Width,$rect.Height,$target.AppId,$window.Current.ProcessId)
                    if ($color) { [void]$patterns.Add($color) }
                    if ($positions.Count) {
                        $bounds = $positions | Measure-Object -Minimum -Maximum
                        $minimum = $bounds.Minimum; $maximum = $bounds.Maximum
                    }
                    if ($ProgressFile) {
                        Save-Observation $package.Name 'observing target window' @{ named=$namedWindow; timeline=$maximum-$minimum; patterns=$patterns.Count; desktopModule=$desktopModule; moduleListRead=$moduleListRead }
                    }
                    if ($maximum - $minimum -gt 10 -and $patterns.Count -eq 2) { break }
                    if (!$restarted -and $timer.Elapsed.TotalSeconds -gt 3 -and $maximum -eq $minimum) {
                        $play = Find-Named $window ([Windows.Automation.AutomationElement]::NameProperty) 'Play'
                        if ($play -and $play.Current.ControlType -eq [Windows.Automation.ControlType]::Button) {
                            $play.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
                            $restarted = $true
                        }
                    }
                } catch [Windows.Automation.ElementNotAvailableException] { $target = $null }
                Start-Sleep -Milliseconds 120
            }
        }
    } finally {
        if ($activated -and (!$namedWindow -or $patterns.Count -ne 2)) {
            try {
                $views = @(Get-AppViews $package | Where-Object { $_.Window.Current.NativeWindowHandle -notin $priorHandles })
                $missingControls = @($views | ForEach-Object Controls | Sort-Object -Unique)
                $explicitMissing = @($views | Where-Object MissingCodec).Count -gt 0
                $explicitOpenError = @($views | Where-Object OpenError).Count -gt 0
                if ($IsolatedDesktop -and !$namedWindow -and $views.Count -eq 1) {
                    $modules = (Get-LiveProcess $views[0].ProcessId).Modules
                    $moduleListRead = $modules -and $modules.Count -gt 0
                    $desktopModule = @($modules | Where-Object FileName -eq $desktopDll).Count -gt 0
                    $microsoftModule = @($modules | Where-Object ModuleName -in 'HEVCDECODER_STORE.dll','hevcdecoder.dll').Count -gt 0
                }
            } catch [Windows.Automation.ElementNotAvailableException] { }
        }
        if ($HostedActivationDiagnostics -and !$namedWindow -and !$env:BETTER_HEVC_TEST_COMBINED_ACTIVE) {
            $id = $package.PackageFamilyName + $(if ($flag -eq '--photos') { '!App' } else { '!Microsoft.ZuneMusic' })
            try {
                $startEntry = [FixtureBars]::ActivateStartEntry($id)
                Start-Sleep -Milliseconds 1300
                $startEntry += ', visiblePackageWindows=' + @(Get-AppViews $package).Count
            } catch { $startEntry = 'failed 0x' + $_.Exception.HResult.ToString('X8') }
        }
        $owned = Get-TargetWindow $package $name
        if ($owned -and $owned.Window.Current.NativeWindowHandle -notin $priorHandles) {
            try { $owned.Window.GetCurrentPattern([Windows.Automation.WindowPattern]::Pattern).Close() }
            catch [Windows.Automation.ElementNotAvailableException] { }
        }
        if ($package.Name -eq 'Microsoft.ZuneMusic' -and $namedWindow) { Close-TestMediaSession $package $name $priorHandles }
        if ($IsolatedDesktop -and $activated) {
            foreach ($view in @(Get-AppViews $package)) {
                if ($view.Window.Current.NativeWindowHandle -notin $priorHandles) {
                    try { $view.Window.GetCurrentPattern([Windows.Automation.WindowPattern]::Pattern).Close() }
                    catch [Windows.Automation.ElementNotAvailableException] { }
                }
            }
        }
    }
    $newLines = @(Get-TraceLines | Select-Object -Skip $lineStart)
    $sessions = @{}
    foreach ($line in $newLines) {
        if ($line -match '^(\{[^}]+\}) caller=(\S*) frame count=(\d+) pts100ns=(-?\d+) hr=00000000$') {
            $id = $Matches[1]; $caller = $Matches[2]; $count = [int]$Matches[3]; $pts = [long]$Matches[4]
            if (!$sessions.ContainsKey($id)) {
                $sessions[$id] = [pscustomobject]@{Id=$id; Caller=$caller; FirstCount=$count; LastCount=$count; FirstPts=$pts; LastPts=$pts}
            }
            $sessions[$id].LastCount = $count; $sessions[$id].LastPts = $pts
        }
    }
    $sustained = @($sessions.Values | Where-Object {
        $_.LastCount - $_.FirstCount -ge 23 -and $_.LastPts -gt $_.FirstPts
    })
    [pscustomobject]@{
        app=$package.Name; version=[string]$package.Version; activated=$activated; activationHresult=$launch.hresult; matchedWindow=$namedWindow
        timelineRangePercent=[Math]::Round(($maximum - $minimum), 1); renderedPatterns=$patterns.Count
        observedControlsOnFailure=$missingControls; reportedMissingCodec=$explicitMissing; reportedOpenError=$explicitOpenError
        targetedFileLaunch=$targeted; startEntryProbe=$startEntry; earlyProcesses=@($processesSeen | Sort-Object)
        playback=($activated -and $maximum - $minimum -gt 10 -and $patterns.Count -eq 2)
        moduleListRead=$moduleListRead; desktopModule=$desktopModule; microsoftModule=$microsoftModule
        newTraceLines=$newLines.Count; decoderSessions=@($sessions.Values)
        sustainedSessions=$sustained.Count
        attributedPlayback=@($sustained | Where-Object Caller -eq $package.PackageFamilyName).Count -gt 0
    }
}

$tracePath = $null; $marker = $null; $createdMarker = $false
$workspace = [IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('better-hevc-fixture-' + [guid]::NewGuid().ToString('N'))))
$clips = @('photos','media-player' | ForEach-Object { Join-Path $workspace.FullName ("test-" + $_ + '-' + [guid]::NewGuid().ToString('N') + '.mov') })
$generated = $null
try {
    if ($TracePackage -or $RequirePackagePlayback) {
        $decoder = Get-AppxPackage -Name BetterHEVC.OpenDecoder | Select-Object -First 1
        if (!$decoder) { throw 'The optional test decoder package is absent.' }
        $state = Join-Path $env:LOCALAPPDATA ("Packages\" + $decoder.PackageFamilyName + '\LocalState')
        if (!(Test-Path -LiteralPath $state -PathType Container)) { throw 'The package LocalState folder is unavailable.' }
        $tracePath = Join-Path $state 'codec-trace.txt'
        $marker = Join-Path $state 'trace.enable'
        if (!(Test-Path -LiteralPath $marker)) { [IO.File]::Open($marker,'CreateNew').Dispose(); $createdMarker=$true }
    }
    if ($FixtureDirectory) {
        $source = (Get-Item -LiteralPath (Join-Path $FixtureDirectory ($Profile + '.mov'))).FullName
    } else {
        $generated = & (Join-Path $PSScriptRoot 'New-StockFixtures.ps1') -OutputDirectory $workspace.FullName -Profile $Profile -Ffmpeg $Ffmpeg
        $source = $generated.FullName
    }
    Copy-Item -LiteralPath $source -Destination $clips[0]
    Copy-Item -LiteralPath $clips[0] -Destination $clips[1]
    $flags = @('--photos','--media-player')
    $results = @(for ($i=0; $i -lt $packageNames.Count; $i++) {
        if ($OnlyApp -and $OnlyApp -ne $packageNames[$i]) { continue }
        $package = $hosts[$packageNames[$i]]
        try { Test-Host $package $flags[$i] $clips[$i] }
        catch { [pscustomobject]@{ app=$package.Name; version=[string]$package.Version; playback=$false; error=$_.FullyQualifiedErrorId; stack=$_.ScriptStackTrace } }
    })
    if ($RequireNoMicrosoftHevc) { Assert-NoMicrosoftHevc }
    $environment = [pscustomobject]@{ session=(Get-Process -Id $PID).SessionId; consoleSession=[FixtureBars]::WTSGetActiveConsoleSessionId()
        desktop=[FixtureBars]::Desktop(); explorerSessions=@(Get-Process explorer -ErrorAction SilentlyContinue | ForEach-Object SessionId)
        visibleRootWindows=$root.FindAll($scope::Children,$all).Count }
    $hasher = [Security.Cryptography.SHA256]::Create()
    try { $hash = [BitConverter]::ToString($hasher.ComputeHash([IO.File]::ReadAllBytes($clips[0]))).Replace('-','') }
    finally { $hasher.Dispose() }
    [pscustomobject]@{ profile=$Profile; desktopEnvironment=$environment; fixtureSha256=$hash; microsoftForCurrentUser=@(Get-MicrosoftHevc); traceEnabled=[bool]$tracePath; results=$results } | ConvertTo-Json -Depth 6
    if (!$ObserveOnly -and @($results | Where-Object { !$_.playback }).Count) { throw 'A stock app failed the moving-image and timeline checks.' }
    if ($RequirePackagePlayback -and @($results | Where-Object { !$_.attributedPlayback }).Count) {
        throw 'A sustained output sequence with the stock app caller identity was missing.'
    }
} finally {
    if ($createdMarker) { Remove-Item -LiteralPath $marker }
    foreach ($clip in $clips) { if ([IO.File]::Exists($clip)) { Remove-Item -LiteralPath $clip -ErrorAction Continue } }
    if ($generated -and [IO.File]::Exists($generated.FullName)) { Remove-Item -LiteralPath $generated.FullName }
    if (![IO.Directory]::GetFileSystemEntries($workspace.FullName).Length) { [IO.Directory]::Delete($workspace.FullName) }
}
