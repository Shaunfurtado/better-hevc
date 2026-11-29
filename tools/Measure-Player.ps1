#requires -Version 5.1
<#
.SYNOPSIS
Measures Better HEVC's native-window playback in automatic and software modes.
.EXAMPLE
.\tools\Measure-Player.ps1 -MediaPath 'D:\Videos\portrait.mov','D:\Videos\landscape.mp4' -OutputPath .\player-audit.json
.DESCRIPTION
Keep the player window visible on the same display throughout the run. Each trial
starts a fresh, muted player and samples up to six seconds. Repeats reverse the
order of the two modes. Disk and driver caches can stay warm between processes.
Media labels follow input order. Reports contain no media names or file paths.
OutputPath must be a new file. Without it, JSON goes to standard output.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)]
    [ValidateNotNullOrEmpty()]
    [string[]]$MediaPath,
    [string]$PlayerPath,
    [ValidateRange(1, 100)][int]$Repeats = 3,
    [ValidateRange(1, 300)][int]$TimeoutSeconds = 35,
    [string]$OutputPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (!$PlayerPath) { $PlayerPath = Join-Path $PSScriptRoot '..\dist\BetterHevc.exe' }
$metrics = @('elapsedMs', 'firstFrameMs', 'decoded', 'displayed', 'lost', 'mediaTimeMs',
             'durationMs', 'peakWorkingSetBytes', 'cpuMs')
$extraMetrics = @('formReadyMs', 'discoveryReadyMs', 'libraryReadyMs', 'engineReadyMs',
                  'playRequestedMs', 'decodedAudio')

function Invoke-PlaybackTrial($clip, $label, $round, $mode) {
    $resultPath = Join-Path $tempFolder ("$([Guid]::NewGuid()).json")
    $row = [ordered]@{
        media = $label
        repeat = $round
        mode = $mode
        success = $false
        outcome = 'launch-error'
        exitCode = $null
        hostWallMs = $null
    }
    $process = New-Object Diagnostics.Process
    $clock = [Diagnostics.Stopwatch]::StartNew()
    try {
        # Absolute Windows file paths cannot contain a double quote or end with
        # a directory separator. Quoting these two arguments preserves spaces.
        $arguments = '--probe "{0}" "{1}"' -f $clip, $resultPath
        if ($mode -eq 'software') { $arguments += ' --software' }
        if ([IO.File]::Exists($resultPath)) { throw 'Result already exists.' }
        $process.StartInfo.FileName = $player
        $process.StartInfo.Arguments = $arguments
        $process.StartInfo.WorkingDirectory = [IO.Path]::GetDirectoryName($player)
        $process.StartInfo.UseShellExecute = $false
        $process.StartInfo.CreateNoWindow = $true
        # Native logs can contain the input name. Drain both streams asynchronously.
        $process.StartInfo.RedirectStandardOutput = $true
        $process.StartInfo.RedirectStandardError = $true
        [void]$process.Start()
        $process.BeginOutputReadLine()
        $process.BeginErrorReadLine()
        if (!$process.WaitForExit($TimeoutSeconds * 1000)) {
            $row.outcome = 'timeout'
            return [pscustomobject]$row
        }
        $row.hostWallMs = $clock.ElapsedMilliseconds
        $row.exitCode = $process.ExitCode
        $row.outcome = 'missing-report'
        if (![IO.File]::Exists($resultPath)) { return [pscustomobject]$row }
        $row.outcome = 'invalid-report'
        $report = [IO.File]::ReadAllText($resultPath) | ConvertFrom-Json
        if ($report.success -isnot [bool] -or $report.mode -ne $mode) {
            return [pscustomobject]$row
        }
        # Copy only known numeric fields and a version number. A player error
        # or an extra field could contain a private path.
        foreach ($metric in $metrics) {
            $value = $report.$metric
            if ($value -isnot [ValueType] -or $value -is [bool] -or
                [double]::IsNaN($value) -or [double]::IsInfinity($value)) {
                return [pscustomobject]$row
            }
            $row[$metric] = $value
        }
        $version = [regex]::Match([string]$report.engineVersion, '^\d+(?:\.\d+){1,3}')
        if ($version.Success) { $row.engineVersion = $version.Value }
        $reasons = @('sample-complete', 'end-of-file', 'runtime-missing', 'file-missing',
                     'open-error', 'decoder-error', 'no-video-frames', 'playback-timeout',
                     'closed', 'initialization-error')
        if ($report.exitReason -in $reasons) { $row.exitReason = [string]$report.exitReason }
        foreach ($metric in $extraMetrics) {
            if ($report.PSObject.Properties[$metric] -and $report.$metric -is [ValueType]) {
                $row[$metric] = [long]$report.$metric
            }
        }
        $row.outcome = 'probe-failed'
        if (!$report.success -or $row.exitCode -ne 0) { return [pscustomobject]$row }
        $row.outcome = 'invalid-measurement'
        if ($report.displayed -lt 1 -or $report.decoded -lt 1 -or
            $report.firstFrameMs -lt 0 -or $report.firstFrameMs -gt $report.elapsedMs -or
            $report.lost -lt 0 -or $report.peakWorkingSetBytes -lt 0 -or $report.cpuMs -lt 0) {
            return [pscustomobject]$row
        }
        $row.success = $true
        $row.outcome = 'played'
    }
    catch {
        # Use the stage in the row instead of a native error containing a path.
    }
    finally {
        try {
            if (!$process.HasExited) {
                $process.Kill()
                [void]$process.WaitForExit(5000)
            }
        }
        catch [InvalidOperationException] { }  # No running process after a launch failure.
        $process.Dispose()
        [IO.File]::Delete($resultPath)
    }
    [pscustomobject]$row
}

function Get-Spread([double[]]$values) {
    [array]::Sort($values)
    $lower = [int][math]::Floor(($values.Count - 1) / 2)
    $upper = [int][math]::Floor($values.Count / 2)
    [ordered]@{
        min = $values[0]
        median = ($values[$lower] + $values[$upper]) / 2
        max = $values[-1]
    }
}

if (!(Test-Path -LiteralPath $PlayerPath -PathType Leaf)) { throw 'Player executable is missing. Build the player or supply -PlayerPath.' }
$player = (Get-Item -LiteralPath $PlayerPath).FullName
$clips = @(foreach ($path in $MediaPath) {
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw 'A media input is missing or is a directory.' }
    (Get-Item -LiteralPath $path).FullName
})
if ($OutputPath) {
    $destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
    if (Test-Path -LiteralPath $destination) { throw 'The audit output already exists. Choose a new filename.' }
    if (![IO.Directory]::Exists([IO.Path]::GetDirectoryName($destination))) { throw 'The audit output folder does not exist.' }
}

$startedUtc = [DateTime]::UtcNow.ToString('o')
$tempFolder = Join-Path ([IO.Path]::GetTempPath()) ("better-hevc-audit-$([Guid]::NewGuid())")
[void][IO.Directory]::CreateDirectory($tempFolder)
try {
    $rows = @(for ($i = 0; $i -lt $clips.Count; $i++) {
        $label = 'clip-{0:D2}' -f ($i + 1)
        for ($round = 1; $round -le $Repeats; $round++) {
            $modes = @('auto', 'software')
            if (($round + $i) % 2 -eq 0) { [array]::Reverse($modes) }
            foreach ($mode in $modes) {
                Write-Verbose "$label, repeat $round, $mode"
                Invoke-PlaybackTrial $clips[$i] $label $round $mode
            }
        }
    })
}
finally {
    [IO.Directory]::Delete($tempFolder)
}
$summaries = @(foreach ($group in $rows | Group-Object -Property media,mode) {
    $passed = @($group.Group | Where-Object success)
    $spread = [ordered]@{}
    if ($passed.Count -gt 0) {
        foreach ($metric in $metrics + $extraMetrics + 'hostWallMs') {
            $available = @($passed | Where-Object { $_.PSObject.Properties[$metric] })
            if ($available.Count -eq $passed.Count) {
                $spread[$metric] = Get-Spread @($available | ForEach-Object { $_.$metric })
            }
        }
    }
    [ordered]@{
        media = $group.Group[0].media
        mode = $group.Group[0].mode
        trials = $group.Count
        passed = $passed.Count
        metrics = $spread
    }
})
$audit = [ordered]@{
    schemaVersion = 1
    startedUtc = $startedUtc
    repeatsPerMode = $Repeats
    timeoutSeconds = $TimeoutSeconds
    summary = $summaries
    trials = $rows
}
$json = $audit | ConvertTo-Json -Depth 8
if ($OutputPath) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($json + [Environment]::NewLine)
    $stream = [IO.File]::Open($destination, [IO.FileMode]::CreateNew)
    try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
}
else { $json }
$failed = @($rows | Where-Object { !$_.success })
if ($failed.Count) { throw "$($failed.Count) of $($rows.Count) playback trials failed. See the trial outcomes in the JSON report." }
