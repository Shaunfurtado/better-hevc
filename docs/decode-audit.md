# HEVC decode audit on Windows 11

Two original iPhone recordings and one synthetic Main 10 clip were decoded in full on this laptop. On the 4K phone recording, median throughput was **65.9 frames/s** in software and **209.5 frames/s** with Direct3D 11 hardware decoding. Both paths processed every declared frame in all 30 timed runs, for 10,780 frames in total. These numbers measure an independent FFmpeg pipeline. The player probe measures user-facing playback separately.

## Machine and media

- Windows 11 x64 build 26300, AMD Ryzen 7 5800H (16 logical processors), 15.4 GiB installed physical memory reported to Windows.
- AMD Radeon integrated graphics driver 30.0.13044.14002 and NVIDIA GeForce RTX 3050 Laptop GPU driver 32.0.16.1656. Windows selected the default D3D11 adapter for FFmpeg. Its identity was not captured.
- High performance power scheme, AC online and battery at 100% when checked. The interactive desktop and background services remained active. Hardware temperatures, energy consumption and GPU memory use were not instrumented.
- Preinstalled FFmpeg build N-116344-g5c8523cef1-20240721 and its matching ffprobe. Build and driver versions affect comparisons.

| Input | Video | Frames | Duration | Features exercised |
| --- | --- | ---: | ---: | --- |
| 1. Phone, 1080p | Main, 1920×1080, 30 fps | 218 | 7.267 s | MOV, hvc1, full-range BT.709, −90° display matrix |
| 2. Phone, 4K | Main, 3840×2160, 29.976 fps average | 380 | 12.677 s | MOV, hvc1, video-range BT.709, −90° display matrix |
| 3. Test pattern | Main 10, 3840×2160, 60 fps | 480 | 8.000 s | MP4, hvc1, 10-bit 4:2:0, video range, AAC |

The test pattern exercises a higher frame rate and bit depth. Its complexity differs from phone footage. The decoded frames have no verified HDR transfer metadata. For the original recordings, the report contains technical stream fields. The videos, names, timestamps, coordinates and camera metadata stay out of the repository.

## Results

Each cell reports the median of five measured trials. Brackets give the minimum and maximum for throughput and seek latency. The adjacent JSON contains every trial and allows independent recalculation. [Raw measurements](decode-results.json)

| Input | Decoder | Frames/s [min–max] | Media seconds per wall second | CPU ms/frame | Peak commit, MiB | Seek process, ms [min–max] |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| 1080p phone | Software | 194.0 [180.4–210.2] | 6.47× | 40.78 | 176 | 390 [305–460] |
| 1080p phone | D3D11VA | 318.6 [253.0–343.1] | 10.62× | 1.00 | 381 | 491 [477–588] |
| 4K phone | Software | 65.9 [57.9–67.0] | 2.20× | 157.65 | 544 | 899 [848–1,035] |
| 4K phone | D3D11VA | 209.5 [173.0–261.0] | 6.99× | 3.25 | 1,060 | 710 [578–1,355] |
| 4K60 Main 10 | Software | 67.2 [65.3–72.3] | 1.12× | 153.97 | 746 | 486 [431–1,039] |
| 4K60 Main 10 | D3D11VA | 253.9 [191.6–264.6] | 4.23× | 3.09 | 1,430 | 609 [607–639] |

For the synthetic 4K60 clip, the software path finished only 12% faster than real time at the median, before adding presentation or audio. Hardware decoding delivered 4.23× real time in this decode test. The hardware run also reserved substantially more process memory. The 1080p and Main 10 inputs took longer to seek in fresh hardware processes. Reusing a decoder inside a player can change that result.

## Measurement procedure

1. ffprobe selects the first video stream, skipping cover art. FFmpeg reads a local file and decodes that same stream to the null muxer. Audio, subtitles, data tracks and automatic rotation are disabled. Stored pixel dimensions remain intact. Timestamp passthrough avoids frame duplication and rate conversion. [FFmpeg options](https://ffmpeg.org/ffmpeg.html) · [ffprobe options](https://ffmpeg.org/ffprobe.html)
2. The software baseline explicitly disables hardware acceleration. The hardware run explicitly requests D3D11VA and D3D11 output surfaces. The harness checks the emitted output pixel format. The timed hardware path avoids GPU-to-CPU frame downloads.
3. One untimed full decode and midpoint seek per mode prime the system. Each of five subsequent rounds launches fresh processes for both modes, reversing mode order each round. Every full decode is bounded to the first 15 media seconds. Each of these clips falls within that limit. Exit status, final progress marker, frame count and hardware output are checked. All 30 separately launched midpoint seeks produced one frame.
4. Frames/s divides the frame count by wall time from FFmpeg process creation through exit. The real-time multiplier divides the output media timeline by the same wall time. The seek measurement launches FFmpeg at the midpoint, decodes one frame and exits. It includes startup, file opening, seeking, decode and teardown.
5. CPU ms/frame sums FFmpeg's reported user and kernel CPU time for its processing loop, then divides by frames. Work accumulated across threads can exceed wall time. In the tested Windows build, FFmpeg's `maxrss` field reads `PeakPagefileUsage`, which Windows defines as process peak commit. The table reports this value in MiB. Peak commit has different units of meaning from a player's working set, VRAM or bytes paged to disk. [FFmpeg source for this build](https://github.com/FFmpeg/FFmpeg/blob/5c8523cef1/fftools/ffmpeg.c) · [Windows process memory counters](https://learn.microsoft.com/en-us/windows/win32/api/psapi/ns-psapi-process_memory_counters)
6. A separate untimed check downloaded GPU surfaces and compared the first second per input against the software decoder. Both paths were converted to the same planar format and range. SHA-256 hashes, frame times, durations and byte counts matched for **30/30, 30/30 and 60/60 frames** respectively. These checks cover decoded pixels before presentation. Only the comparison counts are stored.

## Reproduce

Use Python 3, ffprobe and an FFmpeg build with the Windows D3D11VA decoder on PATH. Run from the repository root. The JSON destination must be new. Unsupported hardware paths, incomplete runs and inconsistent frame counts produce a failure status with the per-mode result preserved.

```powershell
python .\tools\benchmark_decode.py --runs 5 --verify-pixels --output decode-audit.json 'D:\Videos\phone.mov' 'D:\Videos\4k.mov' '.\4k60-main10.mp4'
```

To recreate the eight-second synthetic fixture, run this command in a folder where the filename is free. libx265 and the AAC encoder must be available in FFmpeg. The cap on encoder worker threads limits system load during fixture generation.

```powershell
ffmpeg -nostdin -hide_banner -loglevel error -n -f lavfi -i 'testsrc2=size=3840x2160:rate=60:duration=8,format=yuv420p10le' -f lavfi -i 'sine=frequency=440:sample_rate=48000:duration=8,volume=0.05' -c:v libx265 -preset ultrafast -x265-params 'pools=4:frame-threads=2:keyint=60:min-keyint=60:scenecut=0:log-level=error' -crf 24 -tag:v hvc1 -colorspace bt709 -color_primaries bt709 -color_trc bt709 -c:a aac -movflags +faststart '.\4k60-main10.mp4'
```

Direct comparisons across players require the same input, resolution, audio path, monitor, rendering settings and measurement interval. This audit establishes decoder capacity on one machine. Long sessions, battery runtime, Dolby Vision, HDR display output and other GPU drivers require separate measurements.
