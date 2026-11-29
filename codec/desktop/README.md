# Experimental Windows desktop HEVC decoder

This x64 COM server exposes the project's software HEVC decoder through the desktop Media Foundation transform catalog. Desktop applications that use this catalog can discover it. Windows chooses its own decoder when several are available. Photos and modern Media Player can use different activation paths. A Source Reader test alone cannot establish playback in either app.

The preview requires Windows x64 and administrator access. It registers one x64 decoder for the machine. It advertises HEVC input and NV12/P010 output for 8-bit and 10-bit 4:2:0 video. It uses libde265 in software and does not implement hardware decoding. The extracted payload includes the decoder, probes, notices, installer, and hashes. [Microsoft MFT registration](https://learn.microsoft.com/windows/win32/medfound/registering-and-enumerating-mfts) · [libde265](https://github.com/strukturag/libde265)

## Install or remove

Extract the complete preview and open **BetterHevcDesktopSetup.exe**. Close playback applications. Choose **Install decoder** and approve the Windows administrator prompt. Reopen a desktop media application. To undo the change, open the same setup and choose **Remove decoder**. The unsigned preview shows an unknown publisher at the Windows prompt. Verify the archive digest published with the release.

Setup obtains administrator privileges only after you select an action. It checks the payload against hashes embedded in the launcher, stages verified files in an administrator-only location, and executes the bundled setup script. Removal also works from a copy of the original launcher without its companion files.

For command-line installation, open an elevated 64-bit PowerShell window in the extracted folder and run:

```powershell
.\DesktopCodec.ps1 Install
```

Run the following in an elevated 64-bit PowerShell window to remove the preview:

```powershell
& "$env:ProgramFiles\Better HEVC Desktop Codec\DesktopCodec.ps1" Remove
```

If Windows execution policy blocks the downloaded script, review its source and verify the archive hash from the release before using `Unblock-File -LiteralPath .\DesktopCodec.ps1` in the extracted folder. Machines with managed script policies may require administrator review.

Setup verifies payload hashes, copies its files into a protected Program Files directory, and registers the dedicated decoder CLSID `{A2FA982A-9062-4165-A820-A9AF823DD572}`. It checks the existing class binding before changing registration. Removal unregisters that transform and removes its files. If another process holds the DLL open, close the application and rerun removal from the extracted folder. The preview does not change file associations or codec preferences.

## Build and verification

From a checkout on Windows with Visual Studio 2022 C++ tools and the Windows SDK, run `./codec/desktop/build.ps1`. This builds the separate COM server and probe, runs a registration-free factory lifetime test, and assembles `build/codec-desktop/payload` for packaging. Supply `-CodecDirectory` to reuse an existing decoder build. `codec/decoder/build.ps1` builds the pinned dependency when required.

To exercise the ordinary Source Reader pipeline with process-only registration on a development machine, run:

```powershell
.\build\codec-desktop\DesktopProbe.exe local .\codec\fixtures\main.mov
.\build\codec-desktop\DesktopProbe.exe local .\codec\fixtures\main10.mov p010
```

The `local` test registers a factory for the lifetime of its own process. A separate `auto` command does no registration and checks the pipeline's actual transform module. Both commands require three advancing full-size frames and a decoder transform whose implementation belongs to BetterHevcDesktop.dll. A machine may select a different installed decoder, which the probe reports as an unproven result.

For a full machine-wide discovery and rollback test, use an elevated **disposable Windows x64 environment**:

```powershell
.\codec\desktop\Test-DesktopCodec.ps1 -Fixture .\codec\fixtures\main.mov
```

The acceptance script requires an initially absent test component. It builds the payload, checks the setup launcher's controls and hashes without requesting elevation, installs twice, verifies ordinary enumeration and activation, tests automatic decode in a fresh process, removes the component, checks its absence and repeats removal. On a disposable Windows Server 2022 runner the HEVC decoder count changed from zero to one, the Source Reader reported this DLL as the decoder and produced three 96 × 64 frames, and the decoder count returned to zero after removal. Interactive verification in specific Photos and Media Player versions requires a Windows desktop with those applications installed. [Recorded run](https://github.com/Shaunfurtado/better-hevc/actions/runs/46288974552)

## ARM64 CI payload

Run `codec/desktop/Stage-Arm64CI.ps1` on a machine with the Visual Studio ARM64 C++ tools and a Windows SDK. The script builds the shared library, transform, native default-player checker and registration probe into separate ARM64 directories. It verifies the machine type in each delivered binary and stages the CLI test files in `build/arm64-host-test`. Use Visual Studio 2022 or Visual Studio 2026 with CMake 4.2 or newer. The public desktop installer targets x64. ARM64 integration results require execution on an ARM64 Windows machine.
