#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PackageDirectory,
    [Parameter(Mandatory)][string]$KnownGoodHevc,
    [string]$UnsupportedProfileHevc
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
$dir = (Get-Item -LiteralPath $PackageDirectory).FullName
$video = (Get-Item -LiteralPath $KnownGoodHevc).FullName
$helper = Join-Path $dir 'BetterHevc.Check.exe'
$ui = Join-Path $dir 'BetterHevc.Windows.exe'
$thumbSetup = Test-Path -LiteralPath (Join-Path $dir 'BetterHevcThumbnails.exe')
$desktopSetup = Test-Path -LiteralPath (Join-Path $dir 'Desktop decoder preview/BetterHevcDesktopSetup.exe')
$native = (& $helper $video | Out-String) | ConvertFrom-Json
if ($LASTEXITCODE -or !$native.hevc -or !$native.thumbnail -or !$native.decoded) {
    throw "Fixture requires working Windows HEVC decode and thumbnail extraction. Results: $($native.decodeHresult), $($native.thumbnailHresult)"
}

function Get-Control($element, [string]$name) {
    $filter = New-Object Windows.Automation.PropertyCondition([Windows.Automation.AutomationElement]::NameProperty, $name)
    return $element.FindFirst([Windows.Automation.TreeScope]::Descendants, $filter)
}

function Test-Window([string[]]$arguments, [string[]]$required, [bool]$canOpen) {
    $launch = @{ FilePath = $ui; PassThru = $true }
    if ($arguments.Length) { $launch.ArgumentList = $arguments }
    $app = Start-Process @launch
    try {
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $pass = $false
        while ($clock.Elapsed.TotalSeconds -lt 35) {
            $app.Refresh()
            if ($app.HasExited) { throw 'Windows support window exited during the check.' }
            if ($app.MainWindowHandle -ne [IntPtr]::Zero) {
                $window = [Windows.Automation.AutomationElement]::FromHandle($app.MainWindowHandle)
                $namesPresent = $true
                foreach ($name in $required) { if (!(Get-Control $window $name)) { $namesPresent = $false } }
                if ($namesPresent) {
                    $photos = Get-Control $window 'Open in Photos'
                    $player = Get-Control $window 'Open in Media Player'
                    if ($photos -and $player -and $photos.Current.IsEnabled -eq $canOpen -and $player.Current.IsEnabled -eq $canOpen) {
                        $pass = $true; break
                    }
                }
            }
            Start-Sleep -Milliseconds 120
        }
        if (!$pass) { throw 'The window did not show the expected checks and file actions.' }
        if ((Get-Control $window 'Device codec in Store') -or (Get-Control $window 'Register device codec')) {
            throw 'The UI offered to change the Windows codec unnecessarily.'
        }
        if ([bool](Get-Control $window ('Thumbnail setup' + [char]0x2026)) -ne $thumbSetup) { throw 'Thumbnail setup detection failed.' }
        if ([bool](Get-Control $window ('Desktop decoder preview' + [char]0x2026)) -ne $desktopSetup) { throw 'Desktop decoder preview detection failed.' }
    } finally {
        if (!$app.HasExited) {
            [void]$app.CloseMainWindow()
            if (!$app.WaitForExit(5000)) { $app.Kill(); [void]$app.WaitForExit(2000) }
        }
        $app.Dispose()
    }
}

Test-Window @() @('Explorer thumbnail    Waiting for a file','Windows HEVC decoder    Waiting for a file') $false
$labels = @(
    "Explorer thumbnail    Available ($($native.thumbnailWidth) $([char]0xd7) $($native.thumbnailHeight))",
    "Windows HEVC decoder    Decoded $($native.frameWidth) $([char]0xd7) $($native.frameHeight) $($native.pixelFormat) frame"
)
Test-Window @('"' + $video + '"') $labels $true
if ($UnsupportedProfileHevc) {
    $unsupported = (Get-Item -LiteralPath $UnsupportedProfileHevc).FullName
    $result = (& $helper $unsupported | Out-String) | ConvertFrom-Json
    if ($result.decoded -or !$result.hevc -or $result.hevcProfile -le 3) { throw 'Expected a recognized HEVC track beyond profile 3 that this Source Reader cannot decode.' }
    Test-Window @('"' + $unsupported + '"') @("The Source Reader could not decode HEVC profile $($result.hevcProfile). Try opening the original in Photos or Media Player. These apps can support additional formats.") $true
}
'PASS standalone Windows kit, idle state, native thumbnail, mapped HEVC frame and file actions'
