#requires -Version 5.1
[CmdletBinding()]
param([switch]$TemporarilyTestCurrentAccount)
$ErrorActionPreference='Stop'
if (!$TemporarilyTestCurrentAccount) { throw 'Pass -TemporarilyTestCurrentAccount to temporarily exercise the real per-user video thumbnail bindings.' }
if (![Environment]::Is64BitProcess -or [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64') { throw 'Native x64 Windows is required.' }
$who=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if ($who.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Use a standard desktop PowerShell session.' }
$repo=(Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$id='{8119A163-FC83-4D02-B110-8CCCE6ABAFD5}'
$state='Registry::HKEY_CURRENT_USER\Software\BetterHEVC\ExplorerThumbnails'
if ((Test-Path -LiteralPath $state) -or (Test-Path -LiteralPath "Registry::HKEY_CLASSES_ROOT\CLSID\$id")) { throw 'An existing thumbnail setup is present. No bindings were changed.' }
$role='ShellEx\{E357FCCD-A995-4576-B01F-234630154E96}'
$types=@('.mov','.mp4','.m4v','.hevc','.h265')
$paths=@("HKEY_CURRENT_USER\Software\Classes\CLSID\$id","HKEY_CLASSES_ROOT\CLSID\$id",'HKEY_CURRENT_USER\Software\BetterHEVC\ExplorerThumbnails')
foreach ($ext in $types) {
    if (Test-Path -LiteralPath "Registry::HKEY_CURRENT_USER\Software\Classes\$ext\$role") { throw "Existing per-user override for $ext. No bindings were changed." }
    $paths += @("HKEY_CURRENT_USER\Software\Classes\$ext","HKEY_CLASSES_ROOT\$ext\$role","HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\$ext\UserChoice")
}
& (Join-Path $PSScriptRoot 'build.ps1') -BuildTests
$tools=Join-Path $repo 'build/thumbnail-tools'
$harness=Join-Path $tools 'HostedChecks.exe'
$checker=Join-Path $tools 'Release/CheckTestPattern.exe'
$nonce=[guid]::NewGuid().ToString('N')
$work=[IO.Directory]::CreateDirectory((Join-Path $tools ('phone-'+$nonce))).FullName
function Snapshot([string]$stage) {
    $fingerprints=@()
    for ($i=0;$i -lt $paths.Count;$i++) {
        $p=$paths[$i]
        if (!(Test-Path -LiteralPath ('Registry::'+$p))) { $fingerprints += 'absent'; continue }
        $dump=Join-Path $work ("$stage-{0:D2}.reg" -f $i)
        & (Join-Path ([Environment]::SystemDirectory) 'reg.exe') export $p $dump /y /reg:64 | Out-Null
        if ($LASTEXITCODE) { throw "Could not snapshot $p" }
        $fingerprints += (Get-FileHash -LiteralPath $dump -Algorithm SHA256).Hash
    }
    return $fingerprints
}
$initial=@(Snapshot before)
$hadParent=Test-Path 'Registry::HKEY_CURRENT_USER\Software\BetterHEVC'
$rext=Join-Path $repo 'native/tests/fixtures/444.mov'
$rextMp4=Join-Path $work '444.mp4'
& ffmpeg.exe -nostdin -hide_banner -loglevel error -i $rext -map 0:v:0 -c copy -movflags +faststart $rextMp4
if ($LASTEXITCODE) { throw 'Could not remux the synthetic 4:4:4 acceptance fixture.' }
$card=Join-Path $work 'range-extensions-test-pattern.mov'
& ffmpeg.exe -nostdin -hide_banner -loglevel error -f lavfi -i 'color=blue:size=320x180:rate=5,drawbox=x=0:y=0:w=160:h=180:color=red:t=fill,format=yuv444p' -t 1 -c:v libx265 -x265-params 'log-level=error:pools=2:frame-threads=1' -tag:v hvc1 $card
if ($LASTEXITCODE) { throw 'Could not generate the red-and-blue 4:4:4 fixture.' }
$prior=$env:BETTER_HEVC_LOCAL_ROUNDTRIP
try {
    $env:BETTER_HEVC_LOCAL_ROUNDTRIP=$nonce
    & $harness --local-reversible $work $checker $rext $rextMp4 (Join-Path $PSScriptRoot 'tests/fixtures/Main10.mp4') (Join-Path $PSScriptRoot 'tests/fixtures/H264.mp4') $card
    if ($LASTEXITCODE) { throw "Current-account extraction did not pass. Review the output above." }
} finally {
    try {
        # A killed child can leave its real journal. Only recover a bridge
        # rooted inside this invocation's unique, previously absent directory.
        if (Test-Path -LiteralPath $state) {
            & $harness --recover-local $work
            if ($LASTEXITCODE) { throw "Journal ownership changed. Inspect the saved before snapshots in $work." }
        }
        if (!$hadParent) {
            $parent=[Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\BetterHEVC')
            if ($parent) {
                try { $empty=$parent.ValueCount -eq 0 -and $parent.SubKeyCount -eq 0 } finally { $parent.Dispose() }
                if ($empty) { [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKey('Software\BetterHEVC',$false) }
            }
        }
        $final=@(Snapshot after)
        for ($i=0;$i -lt $paths.Count;$i++) {
            if ($initial[$i] -ne $final[$i]) { throw "Independent registry comparison differs for $($paths[$i]). Saved evidence is in $work." }
        }
        Write-Host "Verified all $($paths.Count) independent registry snapshots. Workspace evidence: $work"
    } finally { $env:BETTER_HEVC_LOCAL_ROUNDTRIP=$prior }
}
