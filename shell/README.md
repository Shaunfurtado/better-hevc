# Explorer video thumbnails

On Windows 11 x64, open **BetterHevcThumbnails.exe** and choose **Enable thumbnails**. Open a video folder in Explorer and select Large icons. The first enable downloads the publisher's 11.6 MB Icaros 3.3.6 archive. Setup verifies its SHA-256 before extracting. A verified local copy supports later offline activation. [Icaros release and license](https://github.com/Xanashi/Icaros/releases/tag/v3.3.6)

Some Windows versions include an archive extractor that cannot read the LZMA-compressed entries in the publisher's ZIP. On these systems setup downloads 2.4 MB of portable tools from the official 7-Zip 26.06 release, verifies both downloads and the extracted executable using pinned SHA-256 digests, unpacks the Icaros archive, and removes the temporary tools. [7-Zip release](https://github.com/ip7z/7zip/releases/tag/26.06)

The change applies to the signed-in user's thumbnail handler for MOV, MP4, M4V, HEVC and H265. Icaros decodes frames for videos with those extensions, including H.264 clips. Windows controls its own thumbnail cache. Cached images can persist after changing providers. Opening this tool does not select a default player or install a Media Foundation codec for Photos.

Choose **Restore previous handlers** to remove the registration. Setup restores the previous per-user values and preserves a different handler selected afterwards. The private copy of Icaros is retained for reuse. After restoring and closing applications using the provider, you can remove the `%LOCALAPPDATA%\BetterHEVC\ExplorerThumbnails` folder.

## Implementation

Setup extracts the complete official Icaros freeware archive. An embedded x64 COM bridge loads its private copy of the Icaros provider using an absolute path. The bridge delegates the class factory to the provider. Windows uses its ordinary shell thumbnail hosting and cache. Setup writes per-user shell extension bindings and a journal for rollback. It requires neither administrator rights nor an Explorer restart. [Microsoft thumbnail provider guide](https://learn.microsoft.com/windows/win32/shell/building-thumbnail-providers)

## Build and test

Run `./shell/build.ps1` from a Windows x64 checkout with Visual Studio 2022 C++ tools, the Windows SDK, CMake and .NET Framework. The single distribution file is `dist/BetterHevcThumbnails.exe`.

Run `./shell/Test-Thumbnails.ps1` with an FFmpeg build that includes libx265. The test creates a short synthetic HEVC Range Extensions 4:4:4 MOV. It copies that clip to a randomly named file extension, checks extraction before and after enabling the provider for that extension, and checks another new file after restoring it. The registry test covers repeated restore, restoration of typed values and a subsequent provider change. Fixtures, cache and extracted runtime remain in the ignored build directory. The download comes from the upstream release.

On the Windows 11 x64 development laptop, both IShellItemImageFactory with SIIGBF_THUMBNAILONLY and IThumbnailCache with WTS_FORCEEXTRACTION produced a 256 × 144 image with red and blue pixel samples at the expected positions. Extraction on the unregistered test extension failed before and after. The stock MOV handler failed on this 4:4:4 fixture during the initial test and rendered it in a later run. The throwaway-extension check exercises fresh extraction while preserving the laptop's real video handlers.

The x64 GitHub-hosted acceptance step runs `Test-HostedThumbnails.ps1` on a disposable account. It requires an available Windows Shell thumbnail cache and zero enumerated HEVC video decoders before enabling the real product configuration. It checks a Main MOV, Main 10 MP4 and H.264 MP4 through both Shell APIs using fresh filenames. Five sampled RGB colors must match the source sequence or its mirrored phase. The test compares the initial open-with and thumbnail settings for all five product extensions after removal. The MP4 fixtures were remuxed from `native/tests/fixtures` using `ffmpeg -i input.mov -map 0:v:0 -c copy -movflags +faststart output.mp4`.

On a clean x64 Windows Server 2022 runner, a real standard user in an interactive session had zero HEVC Media Foundation transforms. Windows initially returned no thumbnail for the two HEVC files and rendered the H.264 control. With the product enabled, all three files produced the expected colors through both the normal image API (256 × 154) and forced extraction (320 × 192). After removal, both HEVC files returned to their original thumbnail failure, H.264 still rendered correctly, and the file-type settings matched their initial values. [Clean-host acceptance log](https://github.com/Shaunfurtado/better-hevc/actions/runs/46293173725/job/141441144427)

On the Windows 11 x64 laptop, a separate opt-in test enabled the real per-user bindings on ordinary MOV and MP4 files. The Shell resolved the project's thumbnail class and returned the correct pixels for two 4:4:4 MOVs (five-color and red/blue patterns), a 4:4:4 MP4, a Main 10 MP4 and an H.264 MP4. Both the Shell item image factory and forced thumbnail extraction passed for all five. After removal, fresh files matched baseline behavior and 18 independent registry snapshots matched their originals, including thumbnail registrations and Windows open-with choices. This laptop already had Microsoft's HEVC extension and its original handler also rendered all five previews on this run. `Test-PhoneThumbnailBindings.ps1 -TemporarilyTestCurrentAccount` reproduces the real-binding round trip in a standard x64 Windows account with FFmpeg and Visual Studio installed. The script declines a profile with existing project registration or thumbnail overrides.

### Thumbnail latency

Run `./shell/Test-Thumbnails.ps1 -Benchmark` to generate the two fixtures and time Windows Shell at a requested thumbnail size of 256 pixels. On Windows 11 build 26300 with a Ryzen 7 5800H, three independent registrations on throwaway extensions produced these ranges in milliseconds. Each run used a new copy of each fixture and a new probe process.

| One-second synthetic MOV | First forced extraction | Forced p50 | Forced p95 | Cache-only p50 | Cache-only p95 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 320 × 180, HEVC 4:4:4, 5 fps, two-color card | 104–134 | 20.4–25.3 | 24.4–35.7 | 4.2–6.0 | 4.6–7.1 |
| 3840 × 2160, HEVC Main 10, 24 fps, moving FFmpeg test pattern | 221–255 | 124.7–130.0 | 134.2–170.1 | 4.0–4.3 | 4.7–4.8 |

Each run timed one initial forced extraction, 20 forced extractions of the same file and 20 `WTS_INCACHEONLY` calls. Timing covers shell-item creation, thumbnail-cache interface acquisition and bitmap retrieval inside the caller. Each p50 is the median. Each p95 is the nineteenth sorted duration of 20. OS file caches and thumbnail surrogates could already be warm. The UHD fixture is 2,886,657 bytes. Long camera recordings, complex scenes and folder-wide concurrent loading can produce different timings.
