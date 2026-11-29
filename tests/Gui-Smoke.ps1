#requires -Version 5.1
<#
.SYNOPSIS
Exercises the built Windows player in an interactive desktop session.
.DESCRIPTION
Use Windows PowerShell 5.1 with a configured player runtime and ffmpeg on PATH.
Fixtures are generated in a temporary folder. Input targets belong to the
newly launched test process. Test windows are temporarily topmost for the
presentation check. Only two pixels from the generated colour-card window
are sampled, and no screenshot is saved. The shortcut test uses the same
temporary folder. A complete run exercises corrupt files, replay, queueing,
pause, seek, decoder switching, fullscreen, rotation and shortcut ownership.
.EXAMPLE
.\tests\Gui-Smoke.ps1 -PlayerPath .\dist\BetterHevc.exe
#>
[CmdletBinding()]
param(
    [string]$PlayerPath,
    [ValidateSet('All','Files','Controls','Rotation','Shortcut')][string]$Group = 'All'
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms
if (-not ('BetterHevcSmokeWindow' -as [type])) {
    Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class BetterHevcSmokeWindow {
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int x, y; }
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int left, top, right, bottom; }
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll", EntryPoint="GetWindowLongW")] public static extern int Style(IntPtr h, int index);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point p);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern bool ScreenToClient(IntPtr h, ref Point p);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint which);
    [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h, out Rect r);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    delegate bool Visit(IntPtr h, IntPtr arg);
    [DllImport("user32.dll")] static extern bool EnumWindows(Visit visit, IntPtr arg);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out Rect r);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int w, int h, uint flags);
    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr h);
    [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr h, IntPtr dc);
    [DllImport("gdi32.dll")] static extern uint GetPixel(IntPtr dc, int x, int y);
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    // Only dispatch events or sample pixels where the test process owns the surface.
    static IntPtr OwnedPoint(int pid, Point p) {
        var h = WindowFromPoint(p); uint owner; GetWindowThreadProcessId(h,out owner);
        if (owner != pid) throw new InvalidOperationException("Test player is covered by another window.");
        return h;
    }
    public static void Click(int pid, int x, int y) {
        var p = new Point { x=x, y=y }; var h = OwnedPoint(pid,p); ScreenToClient(h,ref p);
        var position = new IntPtr((p.y << 16) | (p.x & 65535));
        PostMessage(h,0x201,new IntPtr(1),position); PostMessage(h,0x202,IntPtr.Zero,position);
    }
    static void ClickLocal(IntPtr h, int x, int y) {
        var position = new IntPtr((y << 16) | (x & 65535));
        PostMessage(h,0x201,new IntPtr(1),position); PostMessage(h,0x202,IntPtr.Zero,position);
    }
    public static void OpenPlaybackMenu(IntPtr form) {
        for (IntPtr child=GetWindow(form,5); child!=IntPtr.Zero; child=GetWindow(child,2)) {
            Rect screen,r; GetWindowRect(child,out screen); GetClientRect(child,out r);
            var p=new Point { x=screen.left,y=screen.top }; ScreenToClient(form,ref p);
            if (IsWindowVisible(child) && p.y<=2 && r.bottom>0 && r.right>r.bottom*6) {
                ClickLocal(child,r.bottom*3,r.bottom/2); return;
            }
        }
        throw new InvalidOperationException("Could not identify the player menu bar.");
    }
    public static bool SelectFirstPopupItem(int pid, IntPtr form) {
        IntPtr popup=IntPtr.Zero;
        EnumWindows(delegate(IntPtr h, IntPtr unused) {
            uint owner; GetWindowThreadProcessId(h,out owner);
            if (h!=form && owner==pid && IsWindowVisible(h) && (Style(h,-16) & 0x80000000u)!=0) {
                popup=h; return false;
            }
            return true;
        },IntPtr.Zero);
        if (popup==IntPtr.Zero) return false;
        Rect r; GetClientRect(popup,out r);
        ClickLocal(popup,r.right/2,8);
        return true;
    }
    public static string PrimaryColor(int pid, int x, int y) {
        var p = new Point { x=x, y=y };
        try { OwnedPoint(pid,p); } catch (InvalidOperationException) { return "covered"; }
        var dc=GetDC(IntPtr.Zero); uint color;
        try { color=GetPixel(dc,x,y); } finally { ReleaseDC(IntPtr.Zero,dc); }
        int r=(int)(color & 255), g=(int)((color >> 8) & 255), b=(int)((color >> 16) & 255);
        if (r>150 && g<90 && b<90) return "red";
        if (g>150 && r<90 && b<90) return "green";
        if (b>150 && r<90 && g<90) return "blue";
        if (r>150 && g>150 && b<90) return "yellow";
        return "other";
    }
}
'@
}
[void][BetterHevcSmokeWindow]::SetThreadDpiAwarenessContext([IntPtr](-4))

if (!$PlayerPath) { $PlayerPath = Join-Path $PSScriptRoot '..\dist\BetterHevc.exe' }
$exe = (Get-Item -LiteralPath $PlayerPath).FullName
if ($Group -ne 'Shortcut') {
    $ffmpeg = (Get-Command ffmpeg.exe -CommandType Application | Select-Object -First 1).Source
}
$folder = Join-Path ([IO.Path]::GetTempPath()) ("BetterHevc-gui-" + [guid]::NewGuid())
[void][IO.Directory]::CreateDirectory($folder)
$process = $null
$desktop = [Windows.Automation.AutomationElement]::RootElement
$children = [Windows.Automation.TreeScope]::Children
$subtree = [Windows.Automation.TreeScope]::Subtree

function Wait-For($description, [scriptblock]$predicate, $timeout = 12) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($clock.Elapsed.TotalSeconds -lt $timeout) {
        if ($process -and $process.HasExited) { throw "Player exited while waiting for $description." }
        try { $value = & $predicate; if ($value) { return $value } }
        catch [Windows.Automation.ElementNotAvailableException] { }
        Start-Sleep -Milliseconds 100
    }
    $visible = foreach ($window in $desktop.FindAll($children, $pidFilter)) {
        foreach ($item in $window.FindAll($subtree, [Windows.Automation.Condition]::TrueCondition)) {
            if ($item.Current.Name) { $item.Current.Name }
        }
    }
    throw "Timed out waiting for $description. Test window labels: $($visible -join ', ')."
}

function Find-Name([string]$name) {
    $condition = New-Object Windows.Automation.PropertyCondition(
        [Windows.Automation.AutomationElement]::NameProperty, $name)
    foreach ($window in $desktop.FindAll($children, $pidFilter)) {
        $found = $window.FindFirst($subtree, $condition)
        if ($found) { return $found }
    }
}
function Find-Label([string]$pattern) {
    foreach ($window in $desktop.FindAll($children, $pidFilter)) {
        foreach ($label in $window.FindAll($subtree, [Windows.Automation.Condition]::TrueCondition)) {
            if ($label.Current.Name -match $pattern) { return $label.Current.Name }
        }
    }
}
function Invoke-Name([string]$name) {
    $element = Wait-For $name { Find-Name $name }
    $invoke = $null
    if ($element.TryGetCurrentPattern([Windows.Automation.InvokePattern]::Pattern, [ref]$invoke)) {
        $invoke.Invoke()
    } elseif ($element.Current.NativeWindowHandle -and $element.Current.ClassName -match 'Button') {
        [void][BetterHevcSmokeWindow]::PostMessage([IntPtr]$element.Current.NativeWindowHandle,0xf5,[IntPtr]0,[IntPtr]0)
    } else {
        Click-Element $element
    }
}
function Switch-Decoder {
    $element = Find-Name 'Playback'
    if ($element) {
        $expand = $null
        if ($element.TryGetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern, [ref]$expand)) {
            $expand.Expand()
        } else { Click-Element $element }
    } else {
        # The legacy ToolStrip provider sometimes exposes no menu items to UIA.
        [BetterHevcSmokeWindow]::OpenPlaybackMenu($process.MainWindowHandle)
    }
    Start-Sleep -Milliseconds 200
    $command = Find-Name 'Use software decoding'
    if ($command) { Invoke-Name 'Use software decoding' }
    elseif (![BetterHevcSmokeWindow]::SelectFirstPopupItem($process.Id,$process.MainWindowHandle)) {
        throw 'Could not identify the player menu popup.'
    }
}
function Click-Element($element) {
    $rect = $element.Current.BoundingRectangle
    [BetterHevcSmokeWindow]::Click($process.Id, [int]($rect.X+$rect.Width/2), [int]($rect.Y+$rect.Height/2))
}
function Send-Key([int]$key) {
    foreach ($message in 0x100,0x101) {
        if (![BetterHevcSmokeWindow]::PostMessage($process.MainWindowHandle, $message, [IntPtr]$key, [IntPtr]0)) {
            throw 'Could not post a key to the test player.'
        }
    }
}
function Start-App([string[]]$files) {
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $exe
    $info.Arguments = ($files | ForEach-Object { '"' + $_ + '"' }) -join ' '
    $info.WorkingDirectory = $folder
    $info.UseShellExecute = $false
    $script:process = [Diagnostics.Process]::Start($info)
    $script:pidFilter = New-Object Windows.Automation.PropertyCondition(
        [Windows.Automation.AutomationElement]::ProcessIdProperty, $process.Id)
    [void](Wait-For 'main window' { $process.Refresh(); $process.MainWindowHandle -ne [IntPtr]::Zero })
    # Foreground visibility is necessary to test real presented colours.
    [void][BetterHevcSmokeWindow]::SetWindowPos($process.MainWindowHandle,[IntPtr](-1),0,0,0,0,0x13)
}
function Stop-App {
    if (!$process) { return }
    try {
        if (!$process.HasExited) {
            [void]$process.CloseMainWindow()
            if (!$process.WaitForExit(3500)) { $process.Kill(); [void]$process.WaitForExit(3500) }
        }
    } finally { $process.Dispose(); $script:process = $null }
}
function New-Clip([string]$path, [int]$frames) {
    & $ffmpeg -nostdin -loglevel error -n -f lavfi -i 'testsrc2=size=320x180:rate=24' -frames:v $frames -c:v libx265 -preset ultrafast -x265-params 'pools=2:frame-threads=1:log-level=error' -tag:v hvc1 $path
    if ($LASTEXITCODE -ne 0) { throw 'Could not generate the HEVC GUI fixture.' }
}
function Get-PatternPair {
    $bounds = New-Object 'BetterHevcSmokeWindow+Rect'
    [void][BetterHevcSmokeWindow]::GetWindowRect($process.MainWindowHandle,[ref]$bounds)
    $x = [int](($bounds.left + $bounds.right)/2)
    $height = $bounds.bottom - $bounds.top
    $top = [BetterHevcSmokeWindow]::PrimaryColor($process.Id,$x,[int]($bounds.top + $height*0.32))
    $bottom = [BetterHevcSmokeWindow]::PrimaryColor($process.Id,$x,[int]($bounds.top + $height*0.64))
    if ($seenPairs.Add("$top/$bottom")) { Write-Verbose "Synthetic pattern observed $top/$bottom" }
    return "$top/$bottom"
}

try {
    # Include a non-ASCII character even when Windows PowerShell loads an ANSI script.
    $long = Join-Path $folder ("clip " + [char]0x96ea + ' one.mp4')
    $second = Join-Path $folder 'clip two.mp4'
    $short = Join-Path $folder 'short.mp4'
    $bad = Join-Path $folder 'bad.mp4'
    $bars = Join-Path $folder 'color-card.mp4'
    $portrait = Join-Path $folder 'portrait.mov'
    if ($Group -in 'All','Files') {
        New-Clip $short 18
        [IO.File]::WriteAllText($bad, 'This file is plain text.')
        Start-App @((Join-Path $folder 'missing.mp4'))
        [void](Wait-For 'missing file feedback' { Find-Name 'Choose an existing video file.' })
        Invoke-Name 'OK'
        Stop-App
        Write-Output 'PASS missing file'

        Start-App @($bad)
        [void](Wait-For 'corrupt file feedback' { Find-Name 'Playback stopped' } 35)
        Stop-App
        Write-Output 'PASS corrupt file'

        Start-App @($short)
        [void](Wait-For 'subsecond video to finish' { Find-Name 'Replay' })
        Invoke-Name 'Replay'
        [void](Wait-For 'replay to start' { Find-Name 'Pause' })
        [void](Wait-For 'replay to finish' { Find-Name 'Replay' })
        Stop-App
        Write-Output 'PASS subsecond end and replay'

        $following = Join-Path $folder 'after short.mp4'
        [IO.File]::Copy($short,$following)
        Start-App @($short,$following)
        [void](Wait-For 'automatic next video' { $process.Refresh(); $process.MainWindowTitle.StartsWith('after short.mp4') })
        [void](Wait-For 'second short video to finish' { Find-Name 'Replay' })
        Stop-App
        Write-Output 'PASS automatic advance at end of file'
    }

    if ($Group -in 'All','Controls') {
        New-Clip $long 480
        [IO.File]::Copy($long, $second)
        Start-App @($long,$second)
        Invoke-Name 'Pause'
        [void](Wait-For 'paused' { Find-Name 'Play' })
        $beforeSeek = Wait-For 'displayed position' { Find-Label '^0:\d\d / 0:20$' }
        $expectedSeconds = [int]($beforeSeek.Substring(2,2)) + 5
        Send-Key 0x27
        $afterSeek = Wait-For 'seek ahead while paused' {
            $position = Find-Label '^0:\d\d / 0:20$'
            if ($position -and [Math]::Abs([int]($position.Substring(2,2)) - $expectedSeconds) -le 1) { $position }
        }
        $audioButton = Wait-For 'current mute control' {
            if (Find-Name 'Mute') { 'Mute' } elseif (Find-Name 'Unmute') { 'Unmute' }
        }
        $opposite = if ($audioButton -eq 'Mute') { 'Unmute' } else { 'Mute' }
        try {
            Invoke-Name $audioButton
            [void](Wait-For 'changed mute state' { Find-Name $opposite })
        } finally {
            if (Find-Name $opposite) { Invoke-Name $opposite }
        }
        [void](Wait-For 'restored mute state' { Find-Name $audioButton })
        Switch-Decoder
        [void](Wait-For 'software mode preserving pause' {
            (Find-Name 'Play') -and (Find-Name $afterSeek) -and (Find-Label 'Software')
        })
        Invoke-Name 'Play'
        [void](Wait-For 'resume' { Find-Name 'Pause' })
        Send-Key 0x7a
        [void](Wait-For 'borderless fullscreen' {
            ([BetterHevcSmokeWindow]::Style($process.MainWindowHandle,-16) -band 0xc00000) -eq 0 })
        Send-Key 0x1b
        [void](Wait-For 'restored window chrome' {
            ([BetterHevcSmokeWindow]::Style($process.MainWindowHandle,-16) -band 0xc00000) -ne 0 })
        Invoke-Name 'Next'
        [void](Wait-For 'second queue entry' { $process.Refresh(); $process.MainWindowTitle.StartsWith('clip two.mp4') })
        Invoke-Name 'Previous'
        [void](Wait-For 'first queue entry' { $process.Refresh(); $process.MainWindowTitle.StartsWith([IO.Path]::GetFileName($long)) })
        Stop-App
        Write-Output 'PASS pause, seek, mode switch, mute, fullscreen and queue navigation'
    }

    if ($Group -in 'All','Rotation') {
        $pattern = "color=black:s=320x180:r=24,drawbox=x=0:y=0:w=iw/2:h=ih:c=red:t=fill,drawbox=x=iw/2:y=0:w=iw/2:h=ih:c=blue:t=fill,drawbox=x=0:y=0:w=iw/2:h=ih:c=lime:t=fill:enable='lt(mod(t,2),1)',drawbox=x=iw/2:y=0:w=iw/2:h=ih:c=yellow:t=fill:enable='lt(mod(t,2),1)'"
        & $ffmpeg -nostdin -loglevel error -n -f lavfi -i $pattern -t 20 -c:v libx265 -preset ultrafast -x265-params 'pools=2:frame-threads=1:log-level=error' -tag:v hvc1 $bars
        if ($LASTEXITCODE -ne 0) { throw 'Could not generate the color card.' }
        & $ffmpeg -nostdin -loglevel error -n -display_rotation -90 -i $bars -map 0:v:0 -c copy -tag:v hvc1 $portrait
        if ($LASTEXITCODE -ne 0) { throw 'Could not tag the portrait fixture.' }
        Start-App @($portrait)
        $seenPairs = New-Object 'System.Collections.Generic.HashSet[string]'
        [void](Wait-For 'portrait red top and blue bottom' { (Get-PatternPair) -eq 'red/blue' })
        Send-Key 0x7a
        [void](Wait-For 'borderless portrait window' {
            ([BetterHevcSmokeWindow]::Style($process.MainWindowHandle,-16) -band 0xc00000) -eq 0 })
        [void](Wait-For 'fullscreen portrait green top and yellow bottom' { (Get-PatternPair) -eq 'green/yellow' })
        [void](Wait-For 'new fullscreen portrait frame' { (Get-PatternPair) -eq 'red/blue' })
        Stop-App
        Write-Output 'PASS portrait rotation and changing synthetic frames in fullscreen'
    }

    if ($Group -in 'All','Shortcut') {
        $assembly = [Reflection.Assembly]::LoadFrom($exe)
        $change = $assembly.GetType('BetterHevc.ExplorerLink').GetMethod('Change',[Reflection.BindingFlags]'Static,NonPublic')
        $link = Join-Path $folder 'test.lnk'
        [void]$change.Invoke($null,@($link.PSObject.BaseObject,$exe.PSObject.BaseObject,$true))
        $shell = New-Object -ComObject WScript.Shell
        try {
            $shortcut = $shell.CreateShortcut($link)
            try {
                if ($shortcut.TargetPath -ne $exe -or $shortcut.Arguments) { throw 'Invalid shortcut target.' }
            } finally { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shortcut) }
        } finally { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell) }
        [void]$change.Invoke($null,@($link.PSObject.BaseObject,$exe.PSObject.BaseObject,$false))
        if (Test-Path -LiteralPath $link) { throw 'Shortcut was not removed.' }
        $shell = New-Object -ComObject WScript.Shell
        try {
            $shortcut = $shell.CreateShortcut($link)
            try {
                $shortcut.TargetPath = $exe
                $shortcut.Description = 'Unrelated shortcut'
                $shortcut.Save()
            } finally { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shortcut) }
        } finally { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell) }
        $originalHash = (Get-FileHash -LiteralPath $link).Hash
        $declined = $false
        try { [void]$change.Invoke($null,@($link.PSObject.BaseObject,$exe.PSObject.BaseObject,$false)) }
        catch [Management.Automation.MethodInvocationException] { $declined = $true }
        if (!$declined -or (Get-FileHash -LiteralPath $link).Hash -ne $originalHash) {
            throw 'The unrelated shortcut was changed.'
        }
        Write-Output 'PASS optional shortcut add, removal and collision handling in temporary folder'
    }
} finally {
    Stop-App
    if (([IO.Path]::GetDirectoryName($folder) -eq [IO.Path]::GetTempPath().TrimEnd('\')) -and
        ([IO.Path]::GetFileName($folder) -match '^BetterHevc-gui-[a-f0-9-]+$')) {
        Remove-Item -LiteralPath $folder -Recurse -Force
    }
}
