# Native HEVC integration on Windows

The support kit tests a selected file, can restore eligible OEM codec registration and offers an independent Explorer thumbnail provider. The experimental decoder uses the same source-built libde265 core in a classic desktop Media Foundation transform and a Windows app service. Neither integration changes the user's default player.

| Path | Test | Result |
| --- | --- | --- |
| Explorer | Ask Windows for an uncached 256-pixel thumbnail of a red/blue HEVC 4:4:4 clip, before installation, with the isolated provider, and after restoring the original binding. | The stock thumbnail call failed at baseline. The provider returned a 256 × 144 bitmap with both expected colors. The original result returned after removal. [Shell test](../shell/README.md) |
| Photos and modern Media Player | Open uniquely named original MOVs through the app's registered Shell handler. Check advancing playback and rendered colors. Test Main, Main 10 and a 4:4:4 control on Windows 11 build 26300. | Both apps opened and played recordings on the OEM-equipped test laptop. Even the 4:4:4 control rendered after the independent package was removed. A failed Source Reader request for NV12 does not identify every output format an app can use. [Native app checks](../native/windows-support.md) |
| Independent software decoder | Give compressed access units directly to the new transform. Compare every visible output pixel in presentation order with FFmpeg. | All 218 frames of an original 1080p phone recording and all 178 frames of an original 4K recording matched. The 1080p comparison preserved full-range YUV, excluded eight coded padding lines and retained the container's encoded orientation. Raw pixel comparisons measure decoding before display rotation and tone mapping. |
| Windows codec app service | Activate the installed Better HEVC transform by name through Media Foundation, across a process boundary. | Windows returned 48 matching Main frames, 48 matching Main 10 frames and all 72 frames of a separate 4:4:4 sample. Ordinary enumeration on the test laptop omitted this service. Explicit enumeration with the untrusted Store MFT flag discovered it. [Packaged codec and benchmark](../codec/package/README.md) |
| Desktop Media Foundation | On a clean Windows Server x64 runner, register the classic transform and let a new Source Reader choose its decoder. Inspect the module implementing the chosen transform. | Windows initially enumerated zero matching HEVC activations. After setup it enumerated one and decoded three advancing 96 × 64 frames through the installed BetterHevcDesktop.dll. Repeated removal returned the catalog to zero. [Desktop integration and test](../codec/desktop/README.md) · [Runner record](https://github.com/Shaunfurtado/better-hevc/actions/runs/46288974552/job/141427987143) |
| Default Windows playback API | Request the original Main MOV through `Windows.Media.Playback.MediaPlayer` in a new x64 client. It uses normal codec selection. Read back real D3D11 pictures and measure progression on the playback clock. | On the clean x64 runner, the initial test returned codec-not-found (0xC00D5212) and zero frames. After the desktop setup, three distinct pictures arrived and the playback position advanced from 0.381 s to 0.516 s. This exercises the default Windows playback API without launching either inbox application's UI. [Before-and-after run](https://github.com/Shaunfurtado/better-hevc/actions/runs/46289774657) |
| Actual inbox apps on extension-free Windows 11 | Remove the Microsoft HEVC SKUs only from a disposable ARM64 VM. Test Photos 26.26090.24001.0 and Media Player 11.2609.11.0 in its interactive user session before and after installing a native ARM64 build of the desktop transform. | Both apps advanced through the H.264 control. Both reported a missing codec for HEVC and made zero playback progress with the desktop transform installed. Neither app process loaded the custom DLL. The hosted screen capture could not read the color bars even on H.264. On the same clean configuration, the default Windows playback API did produce three distinct HEVC pictures after installation. We have no extension-free retail-app pass on x64. [Stock-app observations](https://github.com/Shaunfurtado/better-hevc/actions/runs/46292015760/job/141437895017) |

On the OEM-equipped laptop, the Shell returned a 144 × 256 thumbnail for the 1080p original and a 256 × 144 thumbnail for the 4K original. Each original also opened in both Photos and modern Media Player. The selected-file identity matched and the timeline advanced in all four runs. Private video content and filenames were excluded from the tests' published output.

## What the installed Microsoft package identifies

Microsoft's catalog assigns `Microsoft.HEVCVideoExtension` to **HEVC Video Extensions from Device Manufacturer** (9N4WGH0Z6VHQ). The retail product (9NMZLZ57R3T7) has the plural identity `Microsoft.HEVCVideoExtensions`. The test laptop had the singular x64 package, version 2.5.48.0. Store provisioning and sideloading can leave the same installed package identity. The surviving local evidence did not establish the installation route. [Manufacturer catalog](https://displaycatalog.mp.microsoft.com/v7.0/products?bigIds=9N4WGH0Z6VHQ&market=US&languages=en-us) · [Retail catalog](https://displaycatalog.mp.microsoft.com/v7.0/products?bigIds=9NMZLZ57R3T7&market=US&languages=en-us)

## Performance and supported inputs

Without the frame-hashing pass, the in-process software transform decoded the original 1080p Main recording at a median 96.6 fps and the 4K Main recording at 28.2 fps. The synthetic 4K Main 10 input reached 26.1 fps. The two 4K inputs were recorded or generated at 30 fps. The [direct decoder audit](../codec/decoder/README.md) includes latency to first frame, CPU time, peak working set and run ranges.

On a Ryzen 7 5800H, the packaged software transform took a median 1.10 s for 60 frames of 1080p Main, 1.86 s for 60 frames of 1080p Main 10 and 3.98 s for 30 frames of 4K Main 10. The corresponding direct calls took 0.56 s, 1.05 s and 2.48 s. Timings include starting the client, parsing, decode, output transfer and hashing all pixels. The package path fell short of real time at 4K Main 10 on this computer. The [performance report](../codec/package/README.md) includes ranges, repeat counts and reproduction commands.

The preview accepts progressive 8- and 10-bit 4:2:0 and 4:4:4 HEVC access units. It handles Annex B and configured length-prefixed streams, keeps B-frames in presentation order, and copies timing, color and display aperture metadata supplied by the demuxer. For 4:4:4 it downsamples chroma for Windows NV12 or P010 surfaces. The output size limit is 4,096 × 2,304 pixels by area. Windows' demuxer must recognize the container. This version uses software decoding. Dolby Vision rendering, HDR display calibration, hardware decoding by this transform, interlaced input and full long-session audio/video sync have not been validated.

## Reproduction

The decoder build downloads a digest-pinned source archive and links libde265 dynamically. The three small fixtures in this repository are synthetic. Original phone files and their paths stay on the test machine.

```powershell
.\codec\decoder\build.ps1
.\codec\decoder\Test-Pixels.ps1
.\build\codec-decoder\DecoderCheck.exe "D:\Videos\phone.mov" --visible
```

Pass `--p010` for native 10-bit output. The visible-area test handles a zero-origin crop. Compare it with FFmpeg using `-noautorotate`, the original color range, and `-fps_mode passthrough`. For a PC-range 8-bit phone clip, the full-reference command is below.

```powershell
ffmpeg -noautorotate -i "D:\Videos\phone.mov" -map 0:v:0 -vf "scale=in_range=full:out_range=full,format=nv12" -fps_mode passthrough -f hash -hash sha256 -
```

Microsoft documents separate registration and discovery mechanisms for packaged codecs and desktop transforms. Host applications control enumeration and media-type negotiation. [Packaged codec declaration](https://learn.microsoft.com/en-us/uwp/schemas/appxpackage/uapmanifestschema/element-uap4-mediacodec) · [App-service registration](https://learn.microsoft.com/en-us/uwp/api/windows.media.mediaextensionmanager.registermediaextensionforappservice) · [Desktop MFT registration](https://learn.microsoft.com/en-us/windows/win32/api/mfapi/nf-mfapi-mftregister) · [Enumeration flags](https://learn.microsoft.com/en-us/windows/win32/api/mfapi/ne-mfapi-_mft_enum_flag)
