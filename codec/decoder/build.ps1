#requires -Version 5.1
[CmdletBinding()]
param([string]$SourceArchive, [string]$OutputDirectory, [ValidateSet('x64','ARM64')][string]$Architecture = 'x64')

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$tools = & (Join-Path $PSScriptRoot '../Get-BuildTools.ps1') -Architecture $Architecture
$suffix = if ($Architecture -eq 'ARM64') { '-arm64' } else { '' }
$work = [IO.Directory]::CreateDirectory((Join-Path $root "build/native-work$suffix")).FullName
if (!$OutputDirectory) { $OutputDirectory = Join-Path $root "build/codec-decoder$suffix" }
$out = [IO.Directory]::CreateDirectory([IO.Path]::GetFullPath($OutputDirectory)).FullName
$archiveName = 'libde265-1.1.3.tar.gz'
$url = 'https://github.com/strukturag/libde265/releases/download/v1.1.3/' + $archiveName
$expected = '554228bd17788c99a7e63b37ab5634722190e6e2bf60c1dcb01cef328e133905'
if (!$SourceArchive) {
    $SourceArchive = Join-Path $work $archiveName
    if (!(Test-Path -LiteralPath $SourceArchive -PathType Leaf)) {
        $partial = Join-Path $work ([guid]::NewGuid().ToString('N') + '.download')
        try {
            & curl.exe --fail --location --retry 3 --output $partial $url
            if ($LASTEXITCODE) { throw 'Could not download the libde265 source archive.' }
            if ((Get-FileHash -LiteralPath $partial).Hash -ne $expected) { throw 'Unexpected libde265 source digest.' }
            Move-Item -LiteralPath $partial -Destination $SourceArchive
        } finally { if (Test-Path -LiteralPath $partial) { Remove-Item -LiteralPath $partial } }
    }
}
$archive = (Resolve-Path -LiteralPath $SourceArchive).Path
if ((Get-FileHash -LiteralPath $archive).Hash -ne $expected) { throw 'Unexpected libde265 source digest.' }
& tar.exe -xzf $archive -C $work
if ($LASTEXITCODE) { throw 'Could not extract the verified libde265 source archive.' }
$source = Join-Path $work 'libde265-1.1.3'
$lib = Join-Path $work 'lib'
$transform = Join-Path $work 'transform'
$generator = @('-G',$tools.Generator,'-A',$Architecture)
& cmake -S $source -B $lib @generator '-DCMAKE_POLICY_DEFAULT_CMP0091=NEW' '-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded' '-DENABLE_DECODER=OFF' '-DENABLE_SDL=OFF' '-DENABLE_AVX512=OFF' "-DCMAKE_RUNTIME_OUTPUT_DIRECTORY_RELEASE=$out" "-DCMAKE_ARCHIVE_OUTPUT_DIRECTORY_RELEASE=$out"
if ($LASTEXITCODE) { throw 'Could not configure the upstream decoder library.' }
& cmake --build $lib --config Release --target de265 --parallel 6
if ($LASTEXITCODE) { throw 'Could not compile libde265.' }
& cmake -S $PSScriptRoot -B $transform @generator "-DDE265_SOURCE=$source" "-DDE265_BUILD=$lib" "-DDECODER_OUT=$out"
if ($LASTEXITCODE) { throw 'Could not configure the Media Foundation transform.' }
& cmake --build $transform --config Release --parallel 4
if ($LASTEXITCODE) { throw 'Could not compile the Media Foundation transform.' }
Copy-Item -LiteralPath (Join-Path $source 'libde265/COPYING') -Destination (Join-Path $out 'LGPL-3.0.txt')
Copy-Item -LiteralPath (Join-Path $source 'COPYING') -Destination (Join-Path $out 'GPL-3.0.txt')
@"
libde265 1.1.3, copyright struktur AG and contributors. This unmodified shared library is distributed under LGPL-3.0-or-later. The bundled upstream COPYING files contain the license texts.
Exact source archive: $url
SHA-256: $expected
Sources and build recipe: https://github.com/Shaunfurtado/better-hevc/tree/v0.2.0/codec/decoder
"@ | Set-Content -Encoding ASCII -LiteralPath (Join-Path $out 'THIRD-PARTY.txt')
