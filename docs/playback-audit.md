# Playback in a Windows window

The app renders through a libVLC 3.0.24 player bound to a native window. Each timed process opened a local file, requested playback with audio muted, and sampled the same renderer and decoder used by the interactive player. See the [machine and media details](decode-audit.md) and the [matched comparison with VLC Desktop](player-comparison.md).

## Reading the measurements

- **First picture** measures elapsed time from entry into the managed program until libVLC's displayed-picture counter first becomes positive. The probe checks every 50 ms. libVLC publishes its counters periodically, so the result is an upper-bound observation of the first picture. It excludes Windows process creation and does not measure physical display latency.
- **CPU** is accumulated user and kernel CPU time across the process's threads through the final sample. It can exceed elapsed time in software mode. **Peak working set** is Windows' peak resident process memory through that point. Driver allocations, dedicated GPU memory and energy use have separate accounting.
- Each probe requests six media seconds or EOF, whichever comes first. The media clock can advance between polls. Decoded, displayed and lost are independent libVLC counters. They cannot establish a drop percentage against the source frame count. The [separate throughput harness](decode-audit.md) checks the complete input frame count and can compare software and hardware output pixels.
- Runs alternate decoder order between repetitions, each in a new process, on the same interactive AC-powered laptop. File and driver caches can stay warm. This protocol does not estimate a cold-boot startup percentile. Reports retain failures, use anonymous clip IDs, and contain no private filenames or paths.

## Changes tested

**Decoder selection.** In an early build the software option was applied to the libVLC instance. Binding the video window reset the player-level option. Both modes then used the GPU. Applying a fixed option to each media item produced activity on Windows' dedicated video-decode engine in automatic mode and zero measured video-decode utilization in the software control. Decoder changes now reuse the player and plugin bank. The native video output keeps decoded frames out of managed application buffers. [VLC 3 media-player source](https://github.com/videolan/vlc/blob/3.0.24/lib/media_player.c) · [Observed GPU counters](player-comparison.md)

**Plugin discovery.** libVLC already discovers the plugins beside its library. Removing a duplicate search path avoids a second enumeration. VideoLAN’s ZIP lacks the plugin index included in the installed desktop player. Private setup now builds the index once, before publishing the runtime. The generated index remained usable after renaming the staged folder. A control copy without the index failed the same cache-only initialization check. Normal playback still allows scanning if cache generation fails. [VLC module discovery](https://github.com/videolan/vlc/blob/3.0.24/src/modules/bank.c) · [Runtime setup](runtime.md)

**Local buffering.** Twelve automatic-mode launches compared libVLC's default 1,000 ms file cache with a 350 ms override on a fixed drive. Each cell is the median of three runs. Order reversed in round two. All twelve reached six seconds of playback.

| Source | Cache | First picture | Process CPU | Lost-picture counter range |
| --- | ---: | ---: | ---: | ---: |
| 1080p30 iPhone | 1,000 ms | 1,334 ms | 1,609 ms | 0–0 |
| 1080p30 iPhone | 350 ms | 1,274 ms | 2,359 ms | 0–0 |
| 4K30 iPhone | 1,000 ms | 2,077 ms | 1,953 ms | 0–6 |
| 4K30 iPhone | 350 ms | 1,513 ms | 2,453 ms | 4–6 |

The shorter buffer improved median first-picture observation on both inputs. It also increased median CPU consumption on both, and every short-buffer 4K run reported lost pictures. The release retains VLC’s default cache. The three-run samples and overlapping ranges do not establish the best buffer for other PCs.

## Reproduce

```powershell
.\build.ps1
.\tools\Measure-Player.ps1 -MediaPath 'C:\Videos\phone.mov','C:\Videos\4k.mov','C:\Videos\main10.mp4' -Repeats 3 -OutputPath .\my-audit.json
```

Use the same window size, display, power mode, media and application version to compare results. The optional FFmpeg benchmark has a different measurement interval and units. [Decode audit](decode-audit.md)
