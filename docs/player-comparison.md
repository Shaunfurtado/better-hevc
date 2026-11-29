# Better HEVC and VLC desktop playback

On this Windows 11 laptop, Better HEVC and VLC's Qt desktop player finished the same six-second phone video in effectively the same time. Better HEVC used less peak process memory in each matched trial. Both frontends used libVLC 3.0.24.

| Process measurement | Better HEVC median [min, max] | VLC desktop median [min, max] |
| --- | ---: | ---: |
| Launch to process exit | 7.352 s [7.150, 7.486] | 7.177 s [7.176, 7.264] |
| Total process CPU time | 1.703 s [1.688, 1.797] | 1.969 s [1.922, 2.297] |
| Peak process working set | 436.0 MiB [411.3, 436.9] | 859.1 MiB [858.9, 859.3] |

The elapsed-time ranges overlap. Better HEVC used 266 ms less median process CPU time and 423.1 MiB less median working set on this clip. Working set includes shared resident pages and excludes GPU VRAM. These figures describe one clip, graphics driver, display and pair of frontends. Battery energy, sustained playback behavior and decoder throughput require different measurements.

## Matched runs

The local phone recording contained 178 frames of HEVC Main 4:2:0 8-bit, 3840 × 2160, 30 fps, BT.709 SDR, with an AAC track. The duration was 5.932 seconds. The test machine ran Windows 11 Pro build 26300, with a Ryzen 7 5800H, Radeon integrated graphics, an RTX 3050 Laptop GPU, AC power and a 1920 × 1080 display at 144 Hz. Each fresh process played the original file through EOF in a visible window with zero audio gain. A separate direct VLC validation log recorded a first picture, D3D11VA hardware decoding and EOF. Better HEVC reported a displayed frame and EOF on every run.

The measured Better HEVC release binary's SHA-256 was `5269f7dedd7d27419f493b319e9e4927e1f78da1162053e45c9d0827efbdadd4`. The [playback audit](playback-audit.md) records the other clips and configurations evaluated during development.

The VLC executable and its two libVLC DLLs matched the installed DLLs and executable by SHA-256. Both programs used the same installed plugin directory and its 309,705-byte plugin cache. VLC ran with a private adjacent `portable` folder and its Qt window preferences stored there. Window client heights matched at 536 px. At the laptop's display scaling, Qt kept a 970 px client width and Better HEVC used 880 px. Each frontend managed its own video viewport. [VLC Windows profile selection](https://github.com/videolan/vlc/blob/3.0.x/src/win32/dirs.c) · [VLC Qt settings](https://github.com/videolan/vlc/blob/3.0.x/modules/gui/qt/qt.cpp)

| Order | Frontend | Launch to exit (ms) | Process CPU (ms) | Peak working set (MiB) |
| ---: | --- | ---: | ---: | ---: |
| 1 | VLC desktop | 7,264 | 2,297 | 859.3 |
| 2 | Better HEVC | 7,486 | 1,688 | 436.0 |
| 3 | Better HEVC | 7,150 | 1,703 | 436.9 |
| 4 | VLC desktop | 7,177 | 1,922 | 859.1 |
| 5 | VLC desktop | 7,176 | 1,969 | 858.9 |
| 6 | Better HEVC | 7,352 | 1,797 | 411.3 |

The observer started a monotonic timer before process creation, sampled the Windows process peak-working-set counter every 25 ms, and read final user plus kernel CPU time with `GetProcessTimes` after exit. Timing runs used warm filesystem caches and disabled verbose tracing. Better HEVC sampled its engine's first displayed-picture counter every 50 ms. Its three observations were 1,624, 1,301 and 1,465 ms after managed entry. VLC's validation log established first-picture delivery qualitatively. There is no matched first-frame latency result for VLC.

## Checking the software fallback

A separate instrumented run during development tested the same clip in both Better HEVC modes after the decoder-selection fix. The candidate's SHA-256 was `b9afeaf38040d0f5052b9455bbbbd917a6de071891f4e31e87cf1fcf59d8e7f3`. The observer sampled the Windows `GPU Engine` utilization counter approximately every 220 ms, kept instances belonging to the player PID whose engine type was `VideoDecode`, and calculated utilization from consecutive samples. The software run still had a visible window and used the GPU for presentation.

| Observation | Automatic | Forced software |
| --- | ---: | ---: |
| Scans with a matching video-decode engine instance | 26 of 29 | 28 of 35 |
| Positive video-decode intervals | 22 | 0 |
| Highest observed video-decode utilization | 39.21% | 0.00% |
| Process CPU time reported by the probe | 1.500 s | 16.937 s |
| First displayed-picture observation | 1.344 s | 2.792 s |

This check caught a real issue. In libVLC 3, binding a Windows video output handle resets the player's hardware-decoder variable. The earlier software setting applied during engine creation still allowed D3D11VA on the phone clip. Applying the decoder preference to the media item fixed the behavior. The WDDM result above verifies the corrected path on this hardware. Drivers can schedule work on different engine types. [libVLC HWND implementation](https://github.com/videolan/vlc/blob/3.0.x/lib/media_player.c) · [Microsoft's GPU engine accounting](https://devblogs.microsoft.com/directx/gpus-in-the-task-manager/)

## Audio in the benchmark

A generated nine-second HEVC + AAC file carried a quiet 330 Hz tone. A Windows Core Audio session meter sampled only the launched player's PID every 85 ms. Its interactive output peaked at 0.015134 on the normalized 0–1 meter before and after the probe. The probe decoded 725 audio blocks and reached a peak of 1.03 × 10⁻⁹. All 76 probe samples were below −120 dBFS. The app session's mute flag remained off during the probe and during the subsequent interactive run. Zero gain therefore exercised audio decoding while preserving the application's Windows mixer state. This measurement covers the process audio session; acoustic output through the laptop speakers was outside its scope. [Windows audio sessions](https://learn.microsoft.com/en-us/windows/win32/medfound/managing-the-audio-session) · [Windows peak metering](https://learn.microsoft.com/en-us/windows/win32/coreaudio/peak-meters)

## Reproducing the comparison

Use an interactive Windows desktop, 64-bit Python and a configured Better HEVC player. Select a local video shorter than six seconds. Leave both player windows visible on the same display. The optional comparison tool uses the Python package psutil to read the child process working set and identify the engine loaded by Better HEVC. [Comparison tool](../tools/compare_vlc.py)

```powershell
python -m pip install psutil
python .\tools\compare_vlc.py 'C:\Videos\short.mov' --player .\dist\BetterHevc.exe --repeats 3 --output .\desktop-audit.json
```

The tool verifies Better HEVC's EOF result in an untimed run, checks that both frontends share a plugin cache, and validates VLC's first-picture and EOF messages in a separate warmup. It copies VLC's launcher and DLLs into a temporary Qt profile and reads plugins from the actual engine directory. Timed trials alternate frontend order. The JSON includes the release hash, clip duration, client dimensions, raw trials and median/range summaries. The output filename must be new. Use `--vlc-dir` to require a particular runtime directory. The [PowerShell player benchmark](../tools/Measure-Player.ps1) compares Better HEVC's automatic and software modes and accepts longer videos.

**Private Qt process.** The published six measurements used the publisher's executable name, `vlc.exe`. During validation on this laptop, launching that name under a fresh portable profile advanced the ordinary VLC preferences file's modification time. Its SHA-256 stayed the same. The reusable tool gives its temporary, byte-identical launcher the name `VlcDesktopAudit.exe` and supplies an explicit private config path. This preserved both the timestamp and contents in a fresh launch here. Per-application graphics policies can depend on the executable name, so the JSON records the name and whether the Qt validation log reported D3D11VA.
