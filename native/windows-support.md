# Windows support kit

Extract the kit to one folder and open **BetterHevc.Windows.exe**. Choose or drop one video. The app checks the selected original through the Windows Shell and Media Foundation in a separate, time-limited helper process. The two buttons below the results open that file in Microsoft's Photos or modern Media Player through its registered Explorer **Open with** handler. Selecting one opens the file once. To change what a future double-click does, choose **Windows default apps** and use Windows Settings.

**Explorer thumbnail** requests a 256-pixel image through `IShellItemImageFactory` with `SIIGBF_THUMBNAILONLY`. Windows may return a cached image or extract one and populate its normal thumbnail cache. The helper frees the returned bitmap. Explorer's folder view and its “Always show icons, never thumbnails” setting still control whether Explorer displays the available thumbnail. If the thumbnail installer is beside the GUI, **Thumbnail setup** opens it. [Microsoft Shell image API](https://learn.microsoft.com/windows/win32/api/shobjidl_core/nf-shobjidl_core-ishellitemimagefactory-getimage)

**Windows HEVC decoder** opens the first video stream with Media Foundation, verifies its HEVC subtype and asks for an uncompressed NV12 or P010 frame. Success requires a mapped buffer large enough for the negotiated pixel format. The dimensions describe coded storage, which can include padding beyond the visible picture. The helper discards pixels after inspection. Apps may choose a different decoder or add their own playback restrictions. [Media Foundation Source Reader](https://learn.microsoft.com/windows/win32/medfound/source-reader)

If Windows recognizes the HEVC track but cannot produce a frame, **Register device codec** calls Microsoft's `RegisterMediaExtensionPackage` for the pre-staged manufacturer package under the current user, then repeats the check on success. This option requires Windows 11 24H2 or later and the package already present on disk. **Device codec in Store** opens Microsoft's listing so the Store can determine availability for the device. A failed decode can also indicate a damaged file or unsupported HEVC profile. [Microsoft registration API](https://learn.microsoft.com/windows/win32/api/comppkgsup/nf-comppkgsup-registermediaextensionpackage) · [Device Manufacturer Store listing](https://apps.microsoft.com/detail/9n4wgh0z6vhq)

## Build and diagnose

From the repository root on a Windows x64 PC with Visual Studio C++ Build Tools, the Windows SDK and .NET Framework installed, run `native\build.ps1`. It produces `dist\BetterHevc.Windows.exe` and `dist\BetterHevc.Check.exe`. Users of the packaged executables only need the Windows runtime. Both components run as the current user.

| Helper command with `BetterHevc.Check.exe` | Result |
| --- | --- |
| `"D:\Videos\clip.mov"` | JSON with `hevc`, `thumbnail`, thumbnail dimensions/status/HRESULT, `decoded`, coded dimensions, pixel format and decode status/HRESULT. Exit 0 requires both checks to pass. |
| `--photos "D:\Videos\clip.mov"` | Windows Shell activates the installed Photos handler for this file type. |
| `--media-player "D:\Videos\clip.mov"` | Windows Shell activates the installed modern Media Player handler for this file type. |
| `--register-oem` | Explicitly requests current-user registration of the pre-staged OEM package. The JSON includes `registered` and `hresult`. |

The launch commands return `launched` and `hresult`. A successful launch records that the Shell accepted the file handoff. The result does not measure playback inside the target app. Exit 1 reports an unsuccessful operation. Exit 2 reports invalid command syntax. The GUI bounds each helper run to 30 seconds. The diagnostic produces no saved images, copied videos or path logs.

## Validation

The Windows 11 x64 test laptop had the Store-signed **HEVC Video Extensions from Device Manufacturer** package 2.5.48.0. Its package family matches the OEM catalogue entry. The purchased listing has a distinct family ending in `HEVCVideoExtensions` before the publisher suffix. This identifies the installed edition, while the Store, OEM provisioning and sideloading can leave the same package identity. [Microsoft OEM catalogue](https://displaycatalog.mp.microsoft.com/v7.0/products?bigIds=9N4WGH0Z6VHQ&market=US&languages=en-us) · [Microsoft retail catalogue](https://displaycatalog.mp.microsoft.com/v7.0/products?bigIds=9NMZLZ57R3T7&market=US&languages=en-us)

- A freshly generated 320 × 180 HEVC Main MOV produced a 256 × 144 Shell thumbnail and a complete 320 × 192 coded NV12 frame. An H.264 control produced a valid thumbnail and a `not-hevc` diagnostic. A malformed MP4 and a missing file returned failures.
- Photos 2026.11090.22001.0 and Media Player 11.2609.11.0 opened 8-bit Main and 10-bit Main 10 synthetic MOVs. Their timelines advanced with the original filenames in the respective windows. Both processes loaded Microsoft's Store decoder. Two changing color pairs in the rendered Photos window also matched the synthetic source.
- The GUI regression launched the extracted kit from a folder containing spaces, verified the idle state and opened a known-good HEVC file. Both result rows, the two native app buttons and optional thumbnail installer detection passed. The healthy file produced no codec-registration prompt. The laptop already had the OEM decoder, so installing a previously unregistered manufacturer package remains a separate test case.

Run `native\Test-WindowsSupport.ps1 -PackageDirectory .\dist -KnownGoodHevc "D:\Videos\clip.mov"` in Windows PowerShell 5.1 on an interactive desktop with working native HEVC and thumbnails to repeat the GUI regression.
