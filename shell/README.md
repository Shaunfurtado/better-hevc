# Explorer video thumbnails

On Windows 11 x64, open **BetterHevcThumbnails.exe** and choose **Enable thumbnails**. Open a video folder in Explorer and select Large icons. The first enable downloads the publisher's 11.6 MB Icaros 3.3.6 archive. Setup verifies its SHA-256 before extracting. A verified local copy supports later offline activation. [Icaros release and license](https://github.com/Xanashi/Icaros/releases/tag/v3.3.6)

The change applies to the signed-in user's thumbnail handler for MOV, MP4, M4V, HEVC and H265. Icaros decodes frames for videos with those extensions, including H.264 clips. Windows controls its own thumbnail cache. Cached images can persist after changing providers. Opening this tool does not select a default player or install a Media Foundation codec for Photos.

Choose **Restore previous handlers** to remove the registration. Setup restores the previous per-user values and preserves a different handler selected afterwards. The private copy of Icaros is retained for reuse. After restoring and closing applications using the provider, you can remove the `%LOCALAPPDATA%\BetterHEVC\ExplorerThumbnails` folder.

## Implementation

Setup extracts the complete official Icaros freeware archive. An embedded x64 COM bridge loads its private copy of the Icaros provider using an absolute path. The bridge delegates the class factory to the provider. Windows uses its ordinary shell thumbnail hosting and cache. Setup writes per-user shell extension bindings and a journal for rollback. It requires neither administrator rights nor an Explorer restart. [Microsoft thumbnail provider guide](https://learn.microsoft.com/windows/win32/shell/building-thumbnail-providers)

## Build and test

Run `./shell/build.ps1` from a Windows x64 checkout with Visual Studio 2022 C++ tools, the Windows SDK, CMake and .NET Framework. The single distribution file is `dist/BetterHevcThumbnails.exe`.

Run `./shell/Test-Thumbnails.ps1` with an FFmpeg build that includes libx265. The test creates a short synthetic HEVC Range Extensions 4:4:4 MOV. It copies that clip to a randomly named file extension, checks extraction before and after enabling the provider for that extension, and checks another new file after restoring it. The registry test covers repeated restore, restoration of typed values and a subsequent provider change. Fixtures, cache and extracted runtime remain in the ignored build directory. The download comes from the upstream release.

On the Windows 11 x64 development laptop, both IShellItemImageFactory with SIIGBF_THUMBNAILONLY and IThumbnailCache with WTS_FORCEEXTRACTION produced a 256 × 144 image with red and blue pixel samples at the expected positions. Extraction on the unregistered test extension failed before and after. The stock MOV handler on this machine also failed on that particular 4:4:4 fixture. This checks fresh extraction through Windows Shell without replacing the laptop's real video handlers. The test does not inspect the surrogate's integrity token.
