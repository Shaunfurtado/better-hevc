# Better HEVC and VLC desktop playback

On this Windows 11 laptop, Better HEVC and VLC's Qt desktop player finished the same six-second phone video in effectively the same time. Better HEVC used less peak process memory in each matched trial. Both frontends used libVLC 3.0.24.

| Process measurement | Better HEVC median [min, max] | VLC desktop median [min, max] |
| --- | ---: | ---: |
| Launch to process exit | 7.582 s [7.358, 7.628] | 7.589 s [7.568, 7.601] |
| Total process CPU time | 2.000 s [1.797, 2.609] | 2.391 s [2.172, 2.453] |
| Peak process working set | 423.5 MiB [412.1, 435.9] | 858.3 MiB [855.8, 859.4] |

The 7 ms difference in median elapsed time is smaller than the 25 ms polling interval. The CPU ranges overlap. The working-set difference was about 435 MiB on this clip. Working set includes shared resident pages and excludes GPU VRAM. These figures describe one clip, graphics driver, display and pair of frontends. They do not establish battery life, sustained playback behavior or faster HEVC decoding.

## Matched runs

The local phone recording contained 178 frames of HEVC Main 4:2:0 8-bit, 3840 × 2160, 30 fps, BT.709 SDR, with an AAC track. The duration was 5.932 seconds. The test machine ran Windows 11 Pro build 26300, with a Ryzen 7 5800H, Radeon integrated graphics, an RTX 3050 Laptop GPU, AC power and a 1920 × 1080 display at 144 Hz. Each fresh process played the original file through EOF in a visible window, with mute requested for Better HEVC and zero gain for VLC. The direct VLC validation log recorded a first picture, D3D11VA hardware decoding and EOF. Better HEVC reported a displayed frame and EOF on every run.

The measured Better HEVC candidate's SHA-256 was `b9afeaf38040d0f5052b9455bbbbd917a6de071891f4e31e87cf1fcf59d8e7f3`. The [playback audit](playback-audit.md) records subsequent changes evaluated during development. Rerun the comparison when the runtime, frontend or configuration changes.

The VLC executable and its two libVLC DLLs matched the installed DLLs and executable by SHA-256. Both programs used the same installed plugin directory and its 309,705-byte plugin cache. VLC ran with a private adjacent `portable` folder and its Qt window preferences stored there. Window client heights matched at 536 px. At the laptop's display scaling, Qt kept a 970 px client width and Better HEVC used 880 px. Each frontend managed its own video viewport. [VLC Windows profile selection](https://github.com/videolan/vlc/blob/3.0.x/src/win32/dirs.c) · [VLC Qt settings](https://github.com/videolan/vlc/blob/3.0.x/modules/gui/qt/qt.cpp)

| Order | Frontend | Launch to exit (ms) | Process CPU (ms) | Peak working set (MiB) |
| ---: | --- | ---: | ---: | ---: |
| 1 | VLC desktop | 7,601 | 2,453 | 855.8 |
| 2 | Better HEVC | 7,628 | 2,609 | 423.5 |
| 3 | Better HEVC | 7,358 | 1,797 | 435.9 |
| 4 | VLC desktop | 7,568 | 2,172 | 858.3 |
| 5 | VLC desktop | 7,589 | 2,391 | 859.4 |
| 6 | Better HEVC | 7,582 | 2,000 | 412.1 |

The observer started a monotonic timer before process creation, sampled the Windows process peak-working-set counter every 25 ms, and read final user plus kernel CPU time with `GetProcessTimes` after exit. Timing runs used warm filesystem caches and disabled verbose tracing. Better HEVC sampled its engine's first displayed-picture counter every 50 ms. Its three observations were 1,568, 1,507 and 1,426 ms after managed entry. VLC's validation log established first-picture delivery qualitatively. There is no matched first-frame latency result for VLC.

## Checking the software fallback

A separate instrumented run tested the same clip in both Better HEVC modes. The observer sampled the Windows `GPU Engine` utilization counter approximately every 220 ms, kept instances belonging to the player PID whose engine type was `VideoDecode`, and calculated utilization from consecutive samples. The software run still had a visible window and used the GPU for presentation.

| Observation | Automatic | Forced software |
| --- | ---: | ---: |
| Scans with a matching video-decode engine instance | 26 of 29 | 28 of 35 |
| Positive video-decode intervals | 22 | 0 |
| Highest observed video-decode utilization | 39.21% | 0.00% |
| Process CPU time reported by the probe | 1.500 s | 16.937 s |
| First displayed-picture observation | 1.344 s | 2.792 s |

This check caught a real issue. In libVLC 3, binding a Windows video output handle resets the player's hardware-decoder variable. The earlier software setting applied during engine creation still allowed D3D11VA on the phone clip. Applying the decoder preference to the media item fixed the behavior. The WDDM result above verifies the corrected path on this hardware. Drivers can schedule work on different engine types. [libVLC HWND implementation](https://github.com/videolan/vlc/blob/3.0.x/lib/media_player.c) · [Microsoft's GPU engine accounting](https://devblogs.microsoft.com/directx/gpus-in-the-task-manager/)

## Reproducing the comparison

1. Run `tools/Measure-Player.ps1` on a local clip to measure the two Better HEVC modes. Use a clip shorter than six seconds for an EOF comparison against another player. Keep each window visible on the same display.
2. For a desktop baseline on a machine with an installed VLC, use a private copy of its `vlc.exe`, `libvlc.dll` and `libvlccore.dll`. Create a `portable` directory alongside the copy. For that process, set `VLC_PLUGIN_PATH` to the installed version's plugins and `VLC_DATA_PATH` to its installation directory. Match the plugin cache. The official ZIP and an installation can differ here.
3. Launch the Qt process with the arguments below followed by the absolute filename. Use a new process for every trial. Alternate the order of the frontends and record the client dimensions and power state. The silent output gain keeps the audio decoding path active.

```text
--ignore-config --intf=qt --no-qt-recentplay --no-qt-updates-notif
--no-qt-privacy-ask --qt-continue=0 --no-qt-video-autoresize --no-qt-system-tray
--no-metadata-network-access --no-media-library --no-one-instance
--no-video-title-show --gain=0 --play-and-exit
```
