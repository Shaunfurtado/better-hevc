# Decoder regression files

These three original synthetic MOV files contain 12 frames of FFmpeg's testsrc2 pattern at 96 × 64 and 12 fps. Each uses B-frames. Both the software transform test and the OS activation tests can read them without downloading footage.

The Main and Main 10 reference hashes in [Test-Pixels.ps1](../decoder/Test-Pixels.ps1) cover FFmpeg's decoded NV12 and P010 output in presentation order. The Range Extensions fixture has 8-bit 4:4:4 input. For that reference, decode to planar yuv444p, keep luma, average each 2 × 2 chroma block with rounding to nearest, and interleave U and V. A mismatch in pixels or frame count fails the test.

To reproduce the Main fixture, run the command below. For the other two fixtures use `yuv420p10le` and `yuv444p` as the input format. Different encoder releases can generate different bitstreams.

```powershell
ffmpeg -f lavfi -i "testsrc2=size=96x64:rate=12:duration=1,format=yuv420p" -c:v libx265 -x265-params "log-level=error:pools=1:frame-threads=1:bframes=3:b-adapt=0:keyint=24:no-info=1" -tag:v hvc1 -an -map_metadata -1 main.mov
ffmpeg -i main.mov -pix_fmt nv12 -f hash -hash sha256 -
```
