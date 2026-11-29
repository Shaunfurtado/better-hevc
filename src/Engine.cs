using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace BetterHevc
{
    // libvlc_media_stats_t from the libVLC 3.x public C ABI.
    [StructLayout(LayoutKind.Sequential)]
    internal struct MediaStats
    {
        public int ReadBytes;
        public float InputBitrate;
        public int DemuxReadBytes;
        public float DemuxBitrate;
        public int DemuxCorrupted, DemuxDiscontinuity, DecodedVideo, DecodedAudio;
        public int Displayed, Lost, PlayedAudioBuffers, LostAudioBuffers;
        public int SentPackets, SentBytes;
        public float SendBitrate;
    }

    internal enum PlaybackState { Idle, Opening, Buffering, Playing, Paused, Stopped, Ended, Error }

    internal static class Native
    {
        const string Lib = "libvlc.dll";
        const CallingConvention C = CallingConvention.Cdecl;
        [DllImport("kernel32", SetLastError=true)] static extern bool SetDefaultDllDirectories(uint flags);
        [DllImport("kernel32", CharSet=CharSet.Unicode, SetLastError=true)] static extern IntPtr AddDllDirectory(string path);
        [DllImport("kernel32", CharSet=CharSet.Unicode, SetLastError=true)] static extern IntPtr LoadLibraryEx(string file, IntPtr reserved, uint flags);
        [DllImport(Lib, CallingConvention=C)] public static extern IntPtr libvlc_get_version();
        [DllImport(Lib, CallingConvention=C)] public static extern IntPtr libvlc_new(int argc, IntPtr[] argv);
        [DllImport(Lib, CallingConvention=C)] public static extern void libvlc_release(IntPtr instance);
        [DllImport(Lib, CallingConvention=C)] public static extern IntPtr libvlc_media_player_new(IntPtr instance);
        [DllImport(Lib, CallingConvention=C)] public static extern void libvlc_media_player_release(IntPtr player);
        [DllImport(Lib, CallingConvention=C)] public static extern IntPtr libvlc_media_new_path(IntPtr instance, IntPtr utf8Path);
        [DllImport(Lib, CallingConvention=C, CharSet=CharSet.Ansi, ExactSpelling=true)] public static extern void libvlc_media_add_option(IntPtr media, string option);
        [DllImport(Lib, CallingConvention=C)] public static extern void libvlc_media_release(IntPtr media);
        [DllImport(Lib, CallingConvention=C)] public static extern void libvlc_media_player_set_media(IntPtr player, IntPtr media);
        [DllImport(Lib, CallingConvention=C)] public static extern void libvlc_media_player_set_hwnd(IntPtr player, IntPtr hwnd);
        [DllImport(Lib, CallingConvention=C)] public static extern void libvlc_video_set_mouse_input(IntPtr player, uint active);
        [DllImport(Lib, CallingConvention=C)] public static extern void libvlc_video_set_key_input(IntPtr player, uint active);
        [DllImport(Lib, CallingConvention=C)] public static extern int libvlc_media_player_play(IntPtr player);
        [DllImport(Lib, CallingConvention=C)] public static extern void libvlc_media_player_stop(IntPtr player);
        [DllImport(Lib, CallingConvention=C)] public static extern PlaybackState libvlc_media_player_get_state(IntPtr player);
        [DllImport(Lib, CallingConvention=C)] public static extern long libvlc_media_player_get_time(IntPtr player);
        [DllImport(Lib, CallingConvention=C)] public static extern long libvlc_media_player_get_length(IntPtr player);
        [DllImport(Lib, CallingConvention=C)] public static extern void libvlc_media_player_set_time(IntPtr player, long value);
        [DllImport(Lib, CallingConvention=C)] public static extern int libvlc_media_player_is_seekable(IntPtr player);
        [DllImport(Lib, CallingConvention=C)] public static extern void libvlc_media_player_set_pause(IntPtr player, int paused);
        [DllImport(Lib, CallingConvention=C)] public static extern void libvlc_audio_set_mute(IntPtr player, int mute);
        [DllImport(Lib, CallingConvention=C)] public static extern int libvlc_audio_get_mute(IntPtr player);
        [DllImport(Lib, CallingConvention=C)] public static extern int libvlc_media_get_stats(IntPtr media, out MediaStats stats);
        [DllImport(Lib, CallingConvention=C)] public static extern int libvlc_video_get_size(IntPtr player, uint index, out uint width, out uint height);

        private static bool loaded;
        public static string Version { get { return Marshal.PtrToStringAnsi(libvlc_get_version()); } }

        public static void Load(string directory)
        {
            if (loaded) return;
            // Exclude the working directory from the process DLL search path.
            const uint trustedDirectories = 0x800 | 0x400; // SYSTEM32 | USER_DIRS
            if (!SetDefaultDllDirectories(trustedDirectories) || AddDllDirectory(directory) == IntPtr.Zero)
                throw new System.ComponentModel.Win32Exception();
            // libvlccore already adds its own plugins directory. An explicit second
            // copy causes VLC 3 to enumerate the same tree twice on each startup.
            Environment.SetEnvironmentVariable("VLC_PLUGIN_PATH", null);
            Environment.SetEnvironmentVariable("VLC_DATA_PATH", directory);
            foreach (string file in new[] { "libvlccore.dll", Lib })
                if (LoadLibraryEx(Path.Combine(directory, file), IntPtr.Zero, trustedDirectories | 0x100) == IntPtr.Zero)
                    throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "Could not load the 64-bit VLC engine.");
            if (!Version.StartsWith("3.", StringComparison.Ordinal))
                throw new InvalidOperationException("This player requires the libVLC 3.x API.");
            loaded = true;
        }

        public static IntPtr Utf8(string value)
        {
            var bytes = Encoding.UTF8.GetBytes(value + "\0");
            var memory = Marshal.AllocHGlobal(bytes.Length);
            Marshal.Copy(bytes, 0, memory, bytes.Length);
            return memory;
        }
    }

    // Reuse the player and its plugin bank across files and decoder changes.
    internal sealed class Engine : IDisposable
    {
        private IntPtr instance, player, media;
        public Engine(IntPtr window, bool silentProbe)
        {
            var options = new List<string> { "--ignore-config", "--no-video-title-show", "--no-osd",
                "--no-media-library", "--no-snapshot-preview", "--stats",
                "--no-metadata-network-access" };
            if (silentProbe) options.Add("--gain=0");
            var args = Array.ConvertAll(options.ToArray(), Native.Utf8);
            try { instance = Native.libvlc_new(args.Length, args); }
            finally { foreach (var arg in args) Marshal.FreeHGlobal(arg); }
            if (instance == IntPtr.Zero) throw new InvalidOperationException("VLC could not initialize its plugins.");
            player = Native.libvlc_media_player_new(instance);
            if (player == IntPtr.Zero) { Dispose(); throw new InvalidOperationException("VLC could not create its player."); }
            Native.libvlc_media_player_set_hwnd(player, window);
            Native.libvlc_video_set_mouse_input(player, 0);
            Native.libvlc_video_set_key_input(player, 0);
        }

        public void Play(string path, bool software, long startMs)
        {
            if (media != IntPtr.Zero) { Native.libvlc_media_player_stop(player); Native.libvlc_media_release(media); media = IntPtr.Zero; }
            var name = Native.Utf8(path);
            try { media = Native.libvlc_media_new_path(instance, name); }
            finally { Marshal.FreeHGlobal(name); }
            if (media == IntPtr.Zero) throw new IOException("VLC could not open this file.");
            // libvlc_media_player_set_hwnd clears the player's avcodec-hw variable.
            // Apply fixed options to the input so a software retry really uses the CPU.
            Native.libvlc_media_add_option(media, software ? ":avcodec-hw=none" : ":avcodec-hw=any");
            if (startMs > 0)
                Native.libvlc_media_add_option(media, ":start-time=" + (startMs / 1000.0).ToString("0.###", CultureInfo.InvariantCulture));
            Native.libvlc_media_player_set_media(player, media);
            if (Native.libvlc_media_player_play(player) != 0) throw new IOException("VLC could not start playback.");
        }
        public PlaybackState State { get { return Native.libvlc_media_player_get_state(player); } }
        public long Time { get { return Native.libvlc_media_player_get_time(player); } }
        public long Duration { get { return Native.libvlc_media_player_get_length(player); } }
        public bool Seekable { get { return Native.libvlc_media_player_is_seekable(player) != 0; } }
        public void Seek(long ms) { if (Seekable) Native.libvlc_media_player_set_time(player, Math.Max(0, ms)); }
        public void Pause(bool paused) { Native.libvlc_media_player_set_pause(player, paused ? 1 : 0); }
        public void Mute(bool muted) { Native.libvlc_audio_set_mute(player, muted ? 1 : 0); }
        public bool IsMuted { get { return Native.libvlc_audio_get_mute(player) > 0; } }
        public MediaStats Stats { get { MediaStats stats = new MediaStats(); if (media != IntPtr.Zero) Native.libvlc_media_get_stats(media, out stats); return stats; } }
        public string Dimensions
        {
            get { uint w,h; return Native.libvlc_video_get_size(player, 0, out w, out h) == 0 && w > 0 ? w + " × " + h : ""; }
        }
        public void Dispose()
        {
            if (player != IntPtr.Zero) { Native.libvlc_media_player_stop(player); Native.libvlc_media_player_release(player); player = IntPtr.Zero; }
            if (media != IntPtr.Zero) { Native.libvlc_media_release(media); media = IntPtr.Zero; }
            if (instance != IntPtr.Zero) { Native.libvlc_release(instance); instance = IntPtr.Zero; }
        }
    }
}
