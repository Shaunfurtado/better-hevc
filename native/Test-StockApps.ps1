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
    [switch]$ObserveOnly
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

function Get-TargetWindow($package, [string]$name) {
    $stem = [IO.Path]::GetFileNameWithoutExtension($name)
    foreach ($window in $root.FindAll($scope::Children, $all)) {
        $process = Get-Process -Id $window.Current.ProcessId -ErrorAction SilentlyContinue
        if (!$process -or $process.ProcessName -notin 'Photos','ApplicationFrameHost','Microsoft.Media.Player') { continue }
        $target = Find-Named $window ([Windows.Automation.AutomationElement]::NameProperty) $name
        if (!$target) { $target = Find-Named $window ([Windows.Automation.AutomationElement]::NameProperty) $stem }
        if (!$target) { continue }
        $app = Get-Process -Id $target.Current.ProcessId -ErrorAction SilentlyContinue
        if ($app -and $app.Path -and $app.Path.StartsWith(($package.InstallLocation + '\'), [StringComparison]::OrdinalIgnoreCase)) {
            return @{ Window = $window; AppId = $app.Id }
        }
    }
}

function Get-TraceLines {
    if ($tracePath -and (Test-Path -LiteralPath $tracePath)) { Get-Content -LiteralPath $tracePath }
}

function Test-Host($package, [string]$flag, [string]$path) {
    $name = [IO.Path]::GetFileName($path)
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
    $minimum = 0
    $maximum = 0
    try {
        $launch = (& $helperPath $flag $path | Out-String) | ConvertFrom-Json
        $activated = !$LASTEXITCODE -and $launch.launched
        if ($activated) {
            $timer = [Diagnostics.Stopwatch]::StartNew()
            $restarted = $false
            while ($timer.Elapsed.TotalSeconds -lt 20) {
                try {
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
                        $modules = (Get-Process -Id $target.AppId -ErrorAction Stop).Modules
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
        $owned = Get-TargetWindow $package $name
        if ($owned -and $owned.Window.Current.NativeWindowHandle -notin $priorHandles) {
            try { $owned.Window.GetCurrentPattern([Windows.Automation.WindowPattern]::Pattern).Close() }
            catch [Windows.Automation.ElementNotAvailableException] { }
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
        app=$package.Name; version=[string]$package.Version; activated=$activated; matchedWindow=$namedWindow
        timelineRangePercent=[Math]::Round(($maximum - $minimum), 1); renderedPatterns=$patterns.Count
        playback=($activated -and $maximum - $minimum -gt 10 -and $patterns.Count -eq 2)
        moduleListRead=$moduleListRead; desktopModule=$desktopModule; microsoftModule=$microsoftModule
        newTraceLines=$newLines.Count; decoderSessions=@($sessions.Values)
        sustainedSessions=$sustained.Count
        attributedPlayback=@($sustained | Where-Object Caller -eq $package.PackageFamilyName).Count -gt 0
    }
}

# A clean test desktop prevents reusing a real playback session.
$busyWindows = @(Get-Process Photos,Microsoft.Media.Player -ErrorAction SilentlyContinue | Where-Object MainWindowHandle -ne 0)
$mediaFrame = @($root.FindAll($scope::Children,$all) | Where-Object {
    $_.Current.Name -eq 'Media Player' -and (Get-Process -Id $_.Current.ProcessId -ErrorAction SilentlyContinue).ProcessName -eq 'ApplicationFrameHost'
})
if ($busyWindows.Count -or $mediaFrame.Count) { throw 'Close the open Photos and Media Player windows before this desktop test.' }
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
    $results = @(Test-Host $hosts[$packageNames[0]] '--photos' $clips[0]; Test-Host $hosts[$packageNames[1]] '--media-player' $clips[1])
    if ($RequireNoMicrosoftHevc) { Assert-NoMicrosoftHevc }
    [pscustomobject]@{ profile=$Profile; fixtureSha256=(Get-FileHash -LiteralPath $clips[0]).Hash; microsoftForCurrentUser=@(Get-MicrosoftHevc); traceEnabled=[bool]$tracePath; results=$results } | ConvertTo-Json -Depth 6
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
