# Windows Media Foundation codec package

Better HEVC exposes its software HEVC decoder as a Windows app service. A client can ask Media Foundation to activate the decoder in a Windows background task host and get NV12 or P010 frames. The package declares no file associations. Installing it gives compatible clients another decoder.

## What Windows selected

On Windows 11 x64 build 26300 with Microsoft’s HEVC extension already installed, Windows listed both decoders. A client explicitly selecting **Better HEVC Service Decoder** decoded every frame in two 48-frame Main and Main 10 MOV fixtures. Frame hashes matched direct decoding. The service recorded a frame from each session.

Photos and modern Media Player played both fixtures with the Microsoft decoder loaded. The Better HEVC trace recorded no new frames in either host. Playback of an ordinary phone MOV in these apps on a machine without the Microsoft extension still needs a clean-machine test. Windows signing and successful OS registration alone do not establish which decoder an app selects.

A second GUI test used a 72-frame, 4:4:4 HEVC MOV with five color bars. The packaged transform explicitly decoded all frames, including samples 24, 48 and 72 at advancing presentation times. In separate instrumented GUI runs, Photos produced no decoder sessions. During the Media Player run two sessions reached their first frame, consistent with preview generation. Neither reached the 24th frame. After removing the package and confirming that only Microsoft's HEVC codec was listed, both apps played freshly named copies of the same MOV and displayed all five bars. Tests used Photos 2026.11090.22001.0 and Media Player 11.2609.11.0.

The verified packaged decoder preview targets **x64**. On a disposable Windows 11 ARM64 build 26200 without Microsoft's HEVC extension, the native ARM64 package registered and appeared in both codec inventories. A separate standard account at medium integrity could read the staged layout. Default WinRT playback changed from a missing-codec error (`0xC00D5212`) to a failed app-service connection (`0xC00DB3B0`). Independent named activation failed with the same connection error and a direct app-service open returned `Unknown`. No service frames were decoded. The ARM64 build remains a CI experiment. A second run reproduced both errors. The BackgroundTaskInfrastructure diagnostic channel recorded no event naming the codec. [Clean ARM64 run](https://github.com/Shaunfurtado/better-hevc/actions/runs/46291034494/job/141434955990), [ARM64 diagnostic repeat](https://github.com/Shaunfurtado/better-hevc/actions/runs/46291740875/job/141437043887)

| Query | Observed on this machine |
| --- | --- |
| WinRT `CodecQuery.FindAllAsync(Video, Decoder, "HEVC")` | Microsoft and Better HEVC; Better HEVC had `IsTrusted = false` |
| `MFTEnumEx(..., MFT_ENUM_FLAG_ALL, ...)` | Microsoft |
| `MFTEnumEx(..., MFT_ENUM_FLAG_UNTRUSTED_STOREMFT, ...)` | Microsoft and Better HEVC; explicit activation of Better HEVC succeeded |

In this API, “untrusted” describes how the media engine isolates the component. The package declares `AppServiceName` in `uap4:MediaCodec`. Windows hosts the registered task DLL, and its `Run` method registers an `IMediaExtension`/`IMFTransform` pair with the incoming connection. The DLL handles separate connections concurrently. The decoder uses CPU memory and software decoding. [Media codec manifest](https://learn.microsoft.com/en-us/uwp/schemas/appxpackage/uapmanifestschema/element-uap4-mediacodec), [registering an app-service media extension](https://learn.microsoft.com/en-us/uwp/api/windows.media.mediaextensionmanager.registermediaextensionforappservice?view=winrt-26100), [MFT enumeration flags](https://learn.microsoft.com/en-us/windows/win32/api/mfapi/ne-mfapi-_mft_enum_flag)

## Build and verify

Run in x64 Windows PowerShell on Windows 11 with the Visual Studio C++ x64 build tools and Windows 11 SDK. Build the decoder first. The package builder requires `BetterHevcDecoder.lib`, `de265.lib`, `libde265.dll` and its license notices in `build/codec-decoder`.

```powershell
.\codec\decoder\build.ps1
$build = .\codec\package\build.ps1
$build
```

The builder validates the manifest with MakeAppx and returns the location of the unsigned MSIX, its unpacked layout, and three standalone diagnostics. Each build gets a fresh directory inside `build/codec-package`.

To exercise Windows' default `Windows.Media.Playback.MediaPlayer` pipeline, run the returned checker against a video with movement:

```powershell
& $build.CheckDefaultPlayer .\codec\fixtures\main.mov
```

This standalone WinRT host selects its own default decoder, subscribes to video frame events and reads back RGB pixels from an offscreen Direct3D 11 surface. It requires three distinct pictures with color variation and 100 ms of playback progress. Exit code 0 is a pass, 1 means playback was not demonstrated, and 2 indicates a harness or input setup error. Output includes the player and GPU capture HRESULTs. A graphics failure, missing GUI session, or a static fixture can also prevent this test passing. The actual Photos and Media Player applications may have different codec-selection policies.

Use a disposable Windows test account with Developer Mode already enabled to test the unpacked layout. Supply one **Main** and one **Main 10** HEVC video. The test registers only the development package for the current account, opens the app service by package family, decodes the clips through its exact OS activation object, prints frame counts and SHA-256 hashes, then removes its temporary registration.

```powershell
.\codec\package\Test-CodecPackage.ps1 -Layout $build.Layout `
    -MainVideo C:\fixtures\main.mov -Main10Video C:\fixtures\main10.mov
```

Run the app-service probes from a regular PowerShell window in the registered user's interactive desktop session. Windows SDK error `0xC00DB3B0` (`MF_E_MEDIA_EXTENSION_APPSERVICE_CONNECTION_FAILED`) means Media Foundation could not connect to the app service. An elevated caller can fail at this step. Re-run `ProbeService.exe` with the package family name from the regular session to see codec discovery, named activation and direct `OpenAsync` status separately. [Microsoft's app-service elevation discussion](https://github.com/microsoft/DesktopBridgeToUWP-Samples/issues/93)

For a longer-lived developer preview, extract the entire preview ZIP to a permanent folder and run the following commands there in Windows PowerShell. The helper requires Developer Mode to be enabled already. It records the unpacked path and version in the current account. Leave the unpacked files in place while registered. A pre-existing package installed by another tool is preserved.

```powershell
.\Manage-DevelopmentPackage.ps1 -Action Install
.\Manage-DevelopmentPackage.ps1 -Action Status
.\Manage-DevelopmentPackage.ps1 -Action Remove
```

When using the repository copy of the helper, add `-Layout $build.Layout` to the install command. The development layout and the unsigned MSIX are intended for evaluation.

For a built-in app acceptance test, use a clean Windows 11 profile/machine where the Microsoft HEVC package is absent. Record `Get-AppxPackage '*HEVC*'`, the OS build and app versions first. Register the test layout, then enable its local frame trace:

```powershell
Add-AppxPackage -Register (Join-Path $build.Layout 'AppxManifest.xml')
$p = Get-AppxPackage BetterHEVC.OpenDecoder
$local = Join-Path $env:LOCALAPPDATA "Packages\$($p.PackageFamilyName)\LocalState"
[void][IO.Directory]::CreateDirectory($local)
New-Item -ItemType File -Path (Join-Path $local 'trace.enable') | Out-Null
```

Open one clip at a time with **Open with → Photos** or **Media Player**. Verify that picture and playback time both advance. Check `codec-trace.txt` in `$local` before and after each run. A `frame count=1` event means the background decoder returned an actual sample. The third output and every 24th output also include their presentation timestamps. Use progressing timestamps in a single session to distinguish sustained decoding from a thumbnail request. A `registered` line alone shows activation. Another host can also request frames, so isolate these tests. The trace contains session IDs, caller package names when Windows supplies them, events and status codes. Diagnostics require the marker file and never record media names or video content. Remove the package from the test account after the run:

```powershell
Remove-AppxPackage -Package $p.PackageFullName
```

## Performance on the test laptop

Ryzen 7 5800H, Windows 11 build 26300, x64. These measurements time complete decode-and-SHA-256 runs in a fresh client process, including startup, container reads and output-buffer hashing. One warm-up pair per clip, then five timed pairs with alternating order. Both routes returned identical frame counts and hashes in all 60 runs (including warm-ups). The second route crosses the actual Windows app-service boundary. Power state, thermals and other desktop jobs were uncontrolled.

| Synthetic input | Frames | In-process median, range (ms) | Packaged median, range (ms) |
| --- | ---: | ---: | ---: |
| 320×192 Main → NV12 | 48 | 124 (117–126) | 527 (476–562) |
| 320×192 Main 10 → P010 | 48 | 160 (121–179) | 518 (473–617) |
| 1920×1080 Main → NV12 | 60 | 556 (546–864) | 1,101 (1,002–1,248) |
| 1920×1080 Main 10 → P010 | 60 | 1,047 (1,025–1,169) | 1,855 (1,570–2,493) |
| 3840×2160 Main 10 → P010 | 30 | 2,483 (1,654–3,231) | 3,984 (2,862–5,865) |

The 1080p input had 1,088 coded lines and a visible aperture of 1,080 lines. The 4K/30 packaged run processed roughly 7.5 frames/s including hashing. These numbers describe this software pipeline and machine. They do not measure hardware-assisted Microsoft playback, frame presentation, energy or seek latency. The 4K result is below real time in this test.

For a comparable run, register the matching layout in the test account and use a local clip. Add `-P010` to measure Main 10. Each run checks frame hashes before reporting millisecond timings. For synthetic 1080p and 2160p fixtures, the audit used FFmpeg's testsrc2 filter at 30 fps, libx265 ultrafast with `pools=4:frame-threads=2`, and hvc1-tagged MOV files.

```powershell
.\codec\package\Measure-Codec.ps1 -Layout $build.Layout -Video C:\fixtures\main.mov
```

## Signing and distributing

Use a production code-signing certificate already trusted by target PCs, or submit through Microsoft Store. Supply its exact subject as the manifest publisher when building. The publisher, package identity and version are part of Windows’ update relationship. Retain the same production publisher for subsequent releases and increment the four-part version. For example, in a signing environment with a suitable certificate selected:

```powershell
$build = .\codec\package\build.ps1 -Publisher $certificate.Subject -PackageVersion 0.2.0.0
signtool sign /fd SHA256 /sha1 $certificate.Thumbprint /tr $timestampUrl /td SHA256 $build.Package
signtool verify /pa /v $build.Package
```

Windows App Installer can open a correctly signed MSIX on a system that permits signed package installation. Developer Mode applies to the unpacked development workflow above. The build includes the libde265 shared DLL and license notices. When distributing it, also provide the exact library source and build instructions alongside the binary release. [Microsoft package signing](https://learn.microsoft.com/en-us/windows/msix/package/sign-app-package-using-signtool)
