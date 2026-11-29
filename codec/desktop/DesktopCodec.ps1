#requires -Version 5.1
[CmdletBinding()]
param([Parameter(Mandatory,Position=0)][ValidateSet('Install','Remove')][string]$Action)
$ErrorActionPreference = 'Stop'
if (![Environment]::Is64BitProcess) { throw 'Use 64-bit Windows PowerShell or PowerShell.' }
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identity)
if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'This experimental machine-wide decoder requires an already elevated PowerShell window.'
}
$id = '{A2FA982A-9062-4165-A820-A9AF823DD572}'
$directory = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Better HEVC Desktop Codec'
$server = Join-Path $directory 'BetterHevcDesktop.dll'
$probe = Join-Path $directory 'DesktopProbe.exe'
$marker = Join-Path $directory 'BetterHevcDesktop.identity'
$registry = 'SOFTWARE\Classes\CLSID\' + $id
$lm = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine','Registry64')
$trusted = @('S-1-5-18','S-1-5-32-544','S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
$admin = [Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
$payload = @('BetterHevcDesktop.dll','DesktopProbe.exe','libde265.dll','GPL-3.0.txt','LGPL-3.0.txt','THIRD-PARTY.txt','LICENSE.txt','DesktopCodec.ps1','README.md')

function Assert-Regular([string]$path) {
    if ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) { throw "Redirected install path: $path" }
}
function Assert-Private([string]$path) {
    Assert-Regular $path
    $acl = Get-Acl -LiteralPath $path
    if ($trusted -notcontains $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value) {
        throw "Install path has an unexpected owner: $path"
    }
    $write = [Security.AccessControl.FileSystemRights]'Write,Delete,DeleteSubdirectoriesAndFiles,ChangePermissions,TakeOwnership'
    foreach ($rule in $acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])) {
        if ($rule.AccessControlType -eq 'Allow' -and !($rule.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly) -and
            ($rule.FileSystemRights -band $write) -and $trusted -notcontains $rule.IdentityReference.Value) {
            throw "Install path allows another principal to write: $path"
        }
    }
}
function Set-PrivateOwner([string]$path) {
    $acl = Get-Acl -LiteralPath $path
    $acl.SetOwner($admin)
    Set-Acl -LiteralPath $path -AclObject $acl
    Assert-Private $path
}
function Set-DirectorySecurity {
    # A CREATOR OWNER entry on the parent can resolve to an individual admin's
    # user SID, which also has a non-elevated token. Give only admin identities
    # write access. Standard and packaged applications can read the codec.
    $acl = [Security.AccessControl.DirectorySecurity]::new()
    $acl.SetOwner($admin)
    $acl.SetAccessRuleProtection($true,$false)
    foreach ($entry in @('S-1-5-18','S-1-5-32-544','S-1-5-32-545','S-1-15-2-1','S-1-15-2-2')) {
        $sid = [Security.Principal.SecurityIdentifier]::new($entry)
        $rights = if ($trusted -contains $entry) { 'FullControl' } else { 'ReadAndExecute' }
        $rule = [Security.AccessControl.FileSystemAccessRule]::new($sid,$rights,'ContainerInherit,ObjectInherit','None','Allow')
        $acl.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $directory -AclObject $acl
    Assert-Private $directory
}
function Assert-Marker {
    if (!(Test-Path -LiteralPath $marker -PathType Leaf)) { throw "A different installation occupies $directory" }
    Assert-Private $marker
    if ([IO.File]::ReadAllText($marker).Trim() -ne $id) { throw 'Unrecognized desktop decoder directory.' }
}
function Get-Binding {
    $key = $lm.OpenSubKey($registry)
    if ($null -eq $key) { return $null }
    try {
        $inproc = $key.OpenSubKey('InprocServer32')
        if (!$inproc) { throw 'The desktop decoder CLSID already exists without an in-process binding.' }
        try {
            $value = $inproc.GetValue('','',[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            if ($value -ne $server -or $inproc.GetValue('ThreadingModel') -ne 'Both') { throw 'A different component owns the desktop decoder CLSID.' }
            return $value
        } finally { $inproc.Dispose() }
    } finally { $key.Dispose() }
}
function Invoke-Probe([string]$command) {
    & $probe $command
    if ($LASTEXITCODE) { throw "Desktop decoder probe failed during $command (exit $LASTEXITCODE)." }
}
function Remove-PrivateFiles {
    foreach ($name in ($payload + @('SHA256SUMS.txt','BetterHevcDesktop.identity'))) {
        $file = Join-Path $directory $name
        if (Test-Path -LiteralPath $file) {
            Assert-Private $file
            [IO.File]::Delete($file)
        }
    }
    if (![IO.Directory]::GetFileSystemEntries($directory).Length) { [IO.Directory]::Delete($directory) }
}
function Assert-Payload([string]$at) {
    $lines = @(Get-Content -LiteralPath (Join-Path $at 'SHA256SUMS.txt'))
    if ($lines.Count -ne $payload.Count) { throw 'Unexpected desktop payload manifest.' }
    foreach ($name in $payload) {
        $path = Join-Path $at $name
        $sum = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        if ($lines -notcontains "$sum  $name") { throw "Payload digest mismatch: $name" }
    }
}

$gate = [Threading.Mutex]::new($false, 'Global\BetterHEVC.DesktopCodec.A2FA982A')
$held = $false
try {
    try { $held = $gate.WaitOne(0) } catch [Threading.AbandonedMutexException] { $held = $true }
    if (!$held) { throw 'Another desktop decoder setup is running.' }
    Assert-Private (Split-Path $directory -Parent)
    $binding = Get-Binding
    if (Test-Path -LiteralPath $directory) {
        Assert-Private $directory
        Assert-Marker
    } elseif ($binding) { throw 'Existing desktop decoder registration must be recovered before installation.' }
    if ($Action -eq 'Remove') {
        if (!(Test-Path -LiteralPath $directory)) { return }
        if ($binding) {
            Assert-Private $probe
            Invoke-Probe unregister
            $lm.DeleteSubKeyTree($registry)
        }
        Remove-PrivateFiles
        return
    }
    Assert-Payload $PSScriptRoot
    if ($binding) {
        foreach ($name in ($payload + 'SHA256SUMS.txt')) { Assert-Private (Join-Path $directory $name) }
        Assert-Payload $directory
        if ((Get-FileHash -LiteralPath (Join-Path $directory 'SHA256SUMS.txt')).Hash -ne
            (Get-FileHash -LiteralPath (Join-Path $PSScriptRoot 'SHA256SUMS.txt')).Hash) { throw 'Remove the prior preview before installing a different build.' }
        Invoke-Probe enumerate
        return
    }
    if (Test-Path -LiteralPath $directory) { throw 'An incomplete installation exists. Run Remove first.' }
    # Directory.CreateDirectory with protected Program Files inheritance establishes
    # the boundary before any executable from this payload is launched.
    [void][IO.Directory]::CreateDirectory($directory)
    $ownClass = $false
    $catalogAttempted = $false
    try {
        Set-DirectorySecurity
        [IO.File]::WriteAllText($marker, $id)
        Set-PrivateOwner $marker
        foreach ($name in ($payload + 'SHA256SUMS.txt')) {
            $path = Join-Path $directory $name
            [IO.File]::Copy((Join-Path $PSScriptRoot $name),$path,$false)
            Set-PrivateOwner $path
        }
        Assert-Payload $directory
        Invoke-Probe absent
        $key = $lm.CreateSubKey($registry)
        $ownClass = $true
        try {
            $key.SetValue('', 'Better HEVC Desktop Decoder', 'String')
            $inproc = $key.CreateSubKey('InprocServer32')
            try { $inproc.SetValue('', $server, 'String'); $inproc.SetValue('ThreadingModel','Both','String') }
            finally { $inproc.Dispose() }
        } finally { $key.Dispose() }
        $catalogAttempted = $true
        Invoke-Probe register
        Invoke-Probe enumerate
        Write-Host "Installed the experimental desktop decoder in $directory"
    } catch {
        $failure = $_
        if ($ownClass) {
            if ($catalogAttempted) { Invoke-Probe unregister }
            $lm.DeleteSubKeyTree($registry)
        }
        Remove-PrivateFiles
        throw $failure
    }
} finally {
    if ($held) { $gate.ReleaseMutex() }
    $gate.Dispose()
    $lm.Dispose()
}
