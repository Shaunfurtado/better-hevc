# HEVC software decoder measurements

The in-process Media Foundation transform decoded the 1080p phone recording at a median **96.6 frames/s** on the test laptop. Its median on the 4K phone recording was **28.2 frames/s**, below the recording’s 30 frames/s. The 4K Main 10 synthetic clip also finished below real time. These results measure the x64 CPU implementation before display, audio playback and any out-of-process transport.

## Direct measurements

AMD Ryzen 7 5800H, 8 cores / 16 logical processors, Windows 11 x64 build 26300. Release build of libde265 1.1.3 with up to eight workers for 1080p and Main 10, and up to sixteen for 4K Main on AC. Values are **median (minimum–maximum)** over three measured runs per clip.

| Input, output and frame count | First frame (ms) | Complete decode (s) | Frames/s | Process CPU (s) | Peak process working set (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Phone, 1920×1080 Main → NV12, 218 frames | 64.5 (60.8–75.7) | 2.26 (2.20–2.75) | 96.6 (79.2–99.0) | 8.80 (8.00–11.13) | 63.1 (63.0–63.3) |
| Phone, 3840×2160 Main → NV12, 178 frames | 188.8 (168.2–190.3) | 6.31 (5.99–6.42) | 28.2 (27.7–29.7) | 43.73 (43.64–46.08) | 177.2 (177.1–177.4) |
| Synthetic, 3840×2160 Main 10 → P010, 30 frames | 127.5 (123.8–155.0) | 1.15 (1.10–1.25) | 26.1 (24.0–27.2) | 4.31 (4.25–4.58) | 271.8 (271.7–271.8) |

All three clips were 30 fps. The synthetic MOV contained one second of FFmpeg’s testsrc2 pattern encoded with libx265 ultrafast and the hvc1 sample entry. The phone clips were 8-bit 4:2:0 recordings selected by taking the first available file at each resolution in the local test inventory. The 1080p clip has 1,088 coded lines and a 1,080-line visible aperture.

Each run started a fresh process. One run per clip warmed the file cache before the three measured runs, with clip order rotated between rounds and no overlapping decoder tests. The timer starts immediately before creating the Media Foundation source reader and ends after the final drain. It includes file access, container parsing, codec negotiation, picture reordering and writing the complete NV12/P010 buffers. First-frame time ends when the first valid output sample is available. CPU time sums user and kernel time across the client’s threads. Peak working set is the process-lifetime high-water mark reported by Windows.

The timing check validates every sample’s exact byte length and nondecreasing presentation timestamp. All twelve runs, including warm-ups, returned the expected frame counts. The checker skips pixel hashing in timing mode. Wall-clock measurements include normal system and thermal variation. These data do not quantify GPU playback, battery consumption, seeking or the responsiveness of a specific Windows app.

## Worker-count experiment

On the same laptop on AC power, four otherwise identical x64 builds capped internal decode workers at 4, 8, 12 and 16. Each passed the Main, Main 10 and 4:4:4 reference hashes. Each combination got one warm-up and three measured runs, rotating the order of the builds each round. Each timed run decoded the full clip without hashing. The table gives median frames/s, with the observed minimum and maximum in parentheses.

| Maximum workers | Original 4K Main, 178 frames | Synthetic 4K Main 10, 30 frames |
| ---: | ---: | ---: |
| 4 | 23.7 (21.3–24.8) | 23.2 (21.8–23.9) |
| 8 | 25.0 (22.8–27.8) | 25.6 (22.1–26.8) |
| 12 | 27.5 (26.9–29.9) | 26.3 (24.3–26.8) |
| 16 | 29.2 (25.7–30.7) | 26.4 (25.8–26.7) |

For the ordinary 4K Main recording, the median first frame improved from 188 to 164 ms at 16 workers. Median process CPU time went from 34.3 to 44.1 s for the same clip, and peak working set changed from 176.2 to 177.0 MiB. The release permits up to 16 workers on AC for 4K-or-larger Main streams producing 8-bit output. Battery operation keeps the eight-worker cap. Main 10 also keeps eight workers because its small throughput increase cost an additional 1.9 CPU seconds for one second of video. The actual pool never exceeds the number of active logical processors. This comparison covers one processor and does not measure battery life.

## Reproduce

Build the decoder, run the regression hashes and time a local clip. Add `--p010` for the 10-bit output path. Successful timing runs emit one JSON object.

```powershell
.\codec\decoder\build.ps1
.\codec\decoder\Test-Pixels.ps1
& .\build\codec-decoder\DecoderCheck.exe C:\fixtures\main.mov --timing
& .\build\codec-decoder\DecoderCheck.exe C:\fixtures\main10.mov --timing --p010
```

The standalone reference-file check uses SHA-256 in its normal mode. The packaged Windows app-service measurements, which include transport overhead and output hashing, use a different method. [App-service performance measurements](../package/README.md#performance-on-the-test-laptop)
