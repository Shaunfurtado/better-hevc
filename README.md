# Better HEVC

A portable video player for Windows 11 x64. Open a phone recording by dropping it on the window, even if Windows has no HEVC extension. Better HEVC plays the original file through VideoLAN’s native Windows renderer and can reuse a current VLC installation.

## Play a video

1. Download **BetterHevc.exe** from the [latest release](https://github.com/Shaunfurtado/better-hevc/releases/latest). Put it in a folder you can keep, such as a folder under Downloads.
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

Run these commands from PowerShell in this checkout.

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

This repository distributes the player and its MIT-licensed source. The optional upstream runtime comes directly from VideoLAN and retains its own licenses. [Project license](LICENSE) · [VideoLAN legal information](https://www.videolan.org/legal.html)
