# Better HEVC

Better HEVC adds Explorer thumbnails for phone videos on Windows 11 x64. It can check an original recording, open it in Photos or modern Media Player, and recover eligible OEM codec registration. It also includes an independent Media Foundation decoder for compatible apps. **Photos and Media Player still requested a codec in our extension-free Windows 11 ARM64 test.** [Test results](docs/windows-integration.md)

## Use Explorer, Photos and Media Player

1. Download the [Windows support kit](https://github.com/Shaunfurtado/better-hevc/releases/download/v0.2.0/BetterHEVC-Windows-x64.zip), extract the ZIP and open **BetterHevc.Windows.exe**.
2. Drop a recording on the window. It checks whether Explorer can produce a thumbnail and whether Windows can decode a frame. Choose **Open in Photos** or **Open in Media Player** to check the original file in that app.
3. For missing previews, choose **Thumbnail setup → Enable thumbnails**. This installs a per-user Explorer thumbnail provider for MOV, MP4, M4V, HEVC and H265. The first setup downloads the verified Icaros archive from its publisher. Select **Restore previous handlers** in the same window to undo it.

If Windows needs a decoder, the kit can request registration of an OEM codec already staged on a Windows 11 24H2 or later PC. It can also open Microsoft's manufacturer listing to check eligibility. This depends on the device. If double-click already opens another app, **Windows default apps** lets you choose the association yourself. [Windows kit guide](native/windows-support.md) · [Explorer setup](shell/README.md) · [Manufacturer listing](https://apps.microsoft.com/detail/9n4wgh0z6vhq)

The optional **Desktop decoder preview** adds an independent x64 software decoder for Media Foundation clients. Its setup has **Install decoder** and **Remove decoder** buttons and asks for administrator permission. On a clean x64 Windows Server runner, both the default Windows playback API and Source Reader decoded the original MOV after installation. In a separate extension-free Windows 11 ARM64 test, Photos and modern Media Player still reported a missing codec with a native build of this transform installed. For those two apps, use a supported Windows codec when available. [Native integration results](docs/windows-integration.md) · [Desktop preview](codec/desktop/README.md)

## Play a video in the portable player

The optional portable player works independently of Windows' HEVC codec. It can reuse an existing x64 VLC installation.

1. Download [BetterHevc.exe](https://github.com/Shaunfurtado/better-hevc/releases/download/v0.1.0/BetterHevc.exe). Put it in a folder you can keep, such as a folder under Downloads.
2. Double-click it. If it asks for an engine, click **Download engine**. This retrieves the official 83 MB VideoLAN archive, verifies its SHA-256, and extracts it beside the player. Allow about 270 MiB of free space for setup. A compatible 64-bit VLC installation skips the download.
3. Drop a video on the window or click **Choose videos**. Drop several to play them in order. After setup, playback works offline.

To prepare a copy for another PC, choose **File → Prepare engine for offline use** and copy the executable and the adjacent `runtime` folder together. Developers can pass `--private-engine` first on the command line to require this copy during testing.

The executable is unsigned. Each release includes its SHA-256 for checking the downloaded file. It runs as a normal user and uses the .NET Framework included with Windows 11. The player provides playback inside its own window. Applications such as Photos and video editors continue to use their own codecs.

## Everyday controls

| Action | Control |
| --- | --- |
| Open one or more videos | **Ctrl+O**, drag onto the window, or drop files on the executable |
| Play / pause, replay at the end | **Space** or the Play button |
| Seek | Use the timeline or press **Left / Right** to move five seconds |
| Mute / unmute | **M** |
| Fullscreen / return | **F11**, then **Esc** to return |
| Check decoded, displayed and lost frames | **Playback → Playback details** |
| Try a different decoder if the picture is black or corrupted | **Playback → Use software decoding** |
| Open videos from Explorer without changing file defaults | **File → Add to Explorer’s Send to menu**. Right-click selected videos and use **Show more options → Send to → Better HEVC** |

Automatic mode lets libVLC choose an available accelerator. On a decoder error or a 12-second wait for the first reported frame, the app retries that file once in software. The next file uses your selected preference. A manual mode change during playback resumes near the current position. Files and settings passed to the player stay out of the public benchmark reports.

To remove the player, remove its optional **Send to** shortcut from the File menu, close the window, and delete the executable and its private `runtime` folder if present. If you move the executable, remove the shortcut before moving it and add it again afterward.

## Measurements and scope

The [playback audit](docs/playback-audit.md) measures the actual application, including display and audio decoding. The [FFmpeg audit](docs/decode-audit.md) isolates decode throughput and memory use. The [VLC comparison](docs/player-comparison.md) measures the installed player on the same laptop. These tests cover real 1080p and 4K iPhone recordings and a generated 4K60 10-bit clip. HDR display fidelity, Dolby Vision metadata, long-session battery life, ARM64 and other GPU drivers need separate validation.

## Build and test

Build the Windows integration kit from PowerShell with Visual Studio 2022 C++ x64 Build Tools, the Windows SDK and CMake. Its executables and instructions are packaged together under `dist`.

```powershell
.\build-windows-kit.ps1
```

For the portable player, run the following commands.

```powershell
.\build.ps1
.\dist\BetterHevc.exe
```

The build uses the 64-bit .NET Framework compiler supplied with Windows. To collect playback measurements, run the following command on an interactive Windows desktop.

```powershell
.\tools\Measure-Player.ps1 -MediaPath 'C:\Videos\sample.mov' -Repeats 3 -OutputPath .\audit.json
```

For the standalone throughput test you also need Python, FFmpeg, and ffprobe. See the [decode audit](docs/decode-audit.md) for arguments and fixture generation. Engine selection, integrity checks, recovery and upgrades are described in the [runtime notes](docs/runtime.md). The [design research](docs/design-research.md) covers Media Foundation, libVLC, mpv, phone orientation and HDR.

To check the Windows codec used by other applications, developers can build the optional [Media Foundation diagnostic](docs/windows-decoder.md). It requests uncompressed video and maps three real frames from a local HEVC recording. To exercise the player's controls and rendering, run `tests/Gui-Smoke.ps1` with Windows PowerShell on an interactive desktop with FFmpeg on PATH. The smoke test generates its own media. [Control and rendering test results](docs/gui-regression.md)

Better HEVC's own code uses the MIT license. The independent decoder dynamically links libde265 under LGPL-3.0-or-later. Its license notices ship with the binaries and its corresponding source archive accompanies the release. Icaros and the portable player's optional VideoLAN runtime come from their respective publishers and retain their own licenses. [Project license](LICENSE) · [libde265](https://github.com/strukturag/libde265) · [Icaros](https://github.com/Xanashi/Icaros/releases) · [VideoLAN](https://www.videolan.org/legal.html)
