# Windows playback regression tests

The Windows GUI suite passed on release candidate SHA-256 `5269F7DEDD7D27419F493B319E9E4927E1F78DA1162053E45C9D0827EFBDADD4`. It launched the ordinary executable on an interactive Windows 11 desktop with libVLC 3.0.24. All media for these checks was generated locally. The rotation test read two pixels from the synthetic video window and checked their colours in memory.

| Action | Observed result |
| --- | --- |
| Open a missing file, then an invalid MP4 | Each produced visible feedback. The process remained responsive. |
| Play a 0.75-second HEVC clip and press Replay | Both plays reached the end. |
| Open two short clips together | The first advanced automatically and the second reached the end. |
| Open a playlist with spaces and non-ASCII characters in the first filename | The player opened the file and Previous/Next selected the expected titles. |
| Pause, seek forward five seconds, switch to software decoding | The player reopened the file, remained paused at the sought timestamp, then resumed on Play. |
| Toggle mute, then toggle again | The original app mute control state returned. |
| Enter and exit fullscreen | Window chrome disappeared and returned. |
| Play a MOV with a −90° display matrix | The stored left/right colour bands appeared at the correct top/bottom positions. The bands changed from green/yellow to red/blue while the player was borderless. |
| Add and remove the optional Explorer shortcut inside a temporary folder | The link pointed at the player and could be removed. Attempting removal of a different same-name link left its content intact. |

The paused decoder switch caught a regression while testing. libVLC initially reported the requested seek time before displaying frames from the new position. Pausing at that point returned the file to zero. The release opens the media at the saved offset and handles the seek on the paused input.

Run the suite from the repository root in Windows PowerShell 5.1 with FFmpeg on PATH and a configured player runtime. Test windows come to the front for the presentation check. Reports from timed phone playback and the independent decoder comparison cover different workloads. [Playback audit](playback-audit.md) · [Decoder measurements](decode-audit.md)

```powershell
.\tests\Gui-Smoke.ps1 -PlayerPath .\dist\BetterHevc.exe
```
