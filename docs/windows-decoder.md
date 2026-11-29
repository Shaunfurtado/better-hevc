# Check the Windows HEVC decoder

The optional [Media Foundation probe](../tools/mf_probe.cpp) runs independently of Better HEVC and VLC. Choose a local video with HEVC as its first video stream and at least three frames after one second. The probe returns exit code 0 only after it maps three complete frames with advancing timestamps. Diagnostic failures return 1, and invalid command syntax returns 2.

From the repository root, create a `build` directory. For Visual Studio, use an x64 Developer PowerShell with the MSVC C++ build tools and Windows 10 or 11 SDK installed.

~~~powershell
New-Item -ItemType Directory -Force build | Out-Null
cl /nologo /EHsc /std:c++17 /O2 /W4 tools\mf_probe.cpp /Fo:build\mf_probe.obj /Fe:build\mf_probe.exe /link mfreadwrite.lib mfplat.lib mfuuid.lib ole32.lib uuid.lib
~~~

Alternatively, build the same source using a 64-bit MinGW-w64 toolchain with the Media Foundation import libraries and Windows Runtime Library headers.

~~~powershell
New-Item -ItemType Directory -Force build | Out-Null
x86_64-w64-mingw32-g++ -std=c++17 -O2 -Wall -Wextra -static -municode tools/mf_probe.cpp -o build/mf_probe.exe -lmfreadwrite -lmfplat -lmfuuid -lole32 -luuid
~~~

~~~powershell
.\build\mf_probe.exe "D:\Videos\phone.mov"
~~~

The probe selects NV12 for 8-bit material and P010 when the stream declares Main 10. Append `--p010` to request P010 explicitly if a container omits its profile. The probe rejects a non-HEVC first video stream before decoder negotiation.

| Failure at output negotiation | Interpretation |
| --- | --- |
| `0xC00D5212` (`MF_E_TOPO_CODEC_NOT_FOUND`) | Media Foundation could not find a decoder for this compressed stream. |
| `0xC00D36B4` (`MF_E_INVALIDMEDIATYPE`) | An available decoder rejected the requested media type. Check profile, chroma format and requested pixel format. |

Microsoft documents the native decoder's input and output constraints and the negotiation error codes. [HEVC profiles and output formats](https://learn.microsoft.com/en-us/windows/win32/medfound/h-265---hevc-video-decoder) · [Source Reader output negotiation](https://learn.microsoft.com/en-us/windows/win32/api/mfreadwrite/nf-mfreadwrite-imfsourcereader-setcurrentmediatype)

This check samples the Windows Media Foundation video path at one timestamp. A successful result establishes that Windows can decode that stream to raw frames. Playback timing, display orientation, HDR presentation, hardware acceleration and audio synchronization require separate measurements.
