#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$OutputDirectory,
    [ValidateSet('Main','Main10','444','H264')][string[]]$Profile = @('H264','Main','Main10','444'),
    [string]$Ffmpeg = 'ffmpeg.exe',
    [switch]$Force
)
$ErrorActionPreference = 'Stop'
$ffmpegPath = (Get-Command $Ffmpeg -CommandType Application | Select-Object -First 1).Source
$directory = [IO.Directory]::CreateDirectory([IO.Path]::GetFullPath($OutputDirectory))
$colors = @('magenta','blue','yellow','lime','red')
$filter = 'color=black:size=320x192:rate=24'
for ($i=0; $i -lt 5; $i++) {
    $box = ',drawbox=x=' + (64*$i) + ':y=0:w=64:h=192:t=fill:color='
    $filter += $box + $colors[$i] + $box + $colors[4-$i] + ":enable='gte(mod(t,2),1)'"
}
foreach ($kind in $Profile) {
    $pixel = @{Main='yuv420p';Main10='yuv420p10le';'444'='yuv444p';H264='yuv420p'}[$kind]
    $encoder = if ($kind -eq 'H264') { @('-c:v','libx264','-threads','2') }
        else { @('-c:v','libx265','-x265-params','log-level=error:pools=2:frame-threads=1','-tag:v','hvc1') }
    $path = Join-Path $directory.FullName ($kind + '.mov')
    if ([IO.File]::Exists($path) -and !$Force) { throw "A fixture already exists for $kind. Use -Force to regenerate it." }
    $scratch = Join-Path $directory.FullName ([guid]::NewGuid().ToString('N') + '.mov')
    try {
        & $ffmpegPath -nostdin -hide_banner -loglevel error -f lavfi -i $filter -t 10 -an @encoder -preset ultrafast -pix_fmt $pixel $scratch
        if ($LASTEXITCODE) { throw "FFmpeg could not create the $kind fixture." }
        Move-Item -LiteralPath $scratch -Destination $path -Force:$Force
        Get-Item -LiteralPath $path
    } finally {
        if ([IO.File]::Exists($scratch)) { Remove-Item -LiteralPath $scratch }
    }
}
