# Playback runtime

Better HEVC checks the 64-bit machine VLC installation recorded by VideoLAN, the standard Program Files location, and finally the private copy beside the player. It accepts VLC 3.0.24 and later 3.0.x machine installations. It verifies the AMD64 headers and versions of both libVLC libraries and checks for the demux, decode, audio and display plugins it uses. Opening a video also works offline with a compatible runtime present.

When asked to prepare a private runtime, the player downloads the official 64-bit VLC 3.0.24 ZIP over HTTPS. The archive is 82,765,861 bytes. The unpacked files occupy approximately 188 MiB, so allow at least 270 MiB of free space while installing. Setup checks the complete archive against the following SHA-256 before unpacking it. The package includes VideoLAN's license files. [Official archive](https://download.videolan.org/pub/videolan/vlc/3.0.24/win64/vlc-3.0.24-win64.zip) · [VideoLAN checksum](https://download.videolan.org/pub/videolan/vlc/3.0.24/win64/vlc-3.0.24-win64.zip.sha256)

~~~text
fcf30850371ad10c9373cc4f0f4501e7dee49e3e9ae9f20c72fb2661a1ca6323
~~~

Extract the app into a folder you can write to. If this machine already has VLC, use **File → Prepare engine for offline use** to create a transferable copy. Setup stages the download under its own temporary folder beside the executable. It publishes a checked runtime with a directory rename into `runtime\vlc-3.0.24`. Multiple launches share a file lock. After an interruption, run setup again to clear its staging files and retry. A damaged previous runtime is preserved in `runtime\vlc-3.0.24.previous-…` when replaced. Once the new copy works, you can delete that backup.

The app uses this private installation only for its own playback. To reclaim the space, close the app and remove its `runtime` directory. For runtime updates, install a supported newer VLC 3.0.x from VideoLAN or use a newer Better HEVC release with an updated pin. [VLC for Windows](https://www.videolan.org/vlc/download-windows.html)

Setup runs VideoLAN's included cache generator once in the verified staging directory, with a temporary portable VLC profile. Its plugin index lets the engine discover available modules quickly on later launches. If the helper cannot finish within 30 seconds or the path exceeds VLC's portable-profile limit, playback can discover plugins directly. [VideoLAN cache generator](https://github.com/videolan/vlc/blob/3.0.24/bin/cachegen.c) · [VideoLAN cache format](https://github.com/videolan/vlc/blob/3.0.24/src/modules/cache.c) · [VLC profile selection on Windows](https://github.com/videolan/vlc/blob/3.0.24/src/win32/dirs.c)
