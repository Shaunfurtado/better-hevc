# Experimental Windows desktop HEVC decoder

This x64 COM server exposes the project's software HEVC decoder through the desktop Media Foundation transform catalog. Desktop applications that use this catalog can discover it. Windows chooses its own decoder when several are available. Photos and modern Media Player can use different activation paths. A Source Reader test alone cannot establish playback in either app.

The preview requires Windows x64 and administrator access. It registers one x64 decoder for the machine. It advertises HEVC input and NV12/P010 output for 8-bit and 10-bit 4:2:0 video. It uses libde265 in software and does not implement hardware decoding. The extracted payload includes the decoder, probes, notices, installer, and hashes. [Microsoft MFT registration](https://learn.microsoft.com/windows/win32/medfound/registering-and-enumerating-mfts) · [libde265](https://github.com/strukturag/libde265)

## Install or remove

Extract the complete preview. Close playback applications. In an elevated 64-bit PowerShell window opened in the extracted folder, run:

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

The acceptance script requires an initially absent test component. It builds the payload, installs twice, verifies ordinary enumeration and activation, tests automatic decode in a fresh process, removes the component, checks its absence and repeats removal. It never sets a preferred decoder. Interactive verification in specific Photos and Media Player versions requires a Windows desktop with those applications installed.
