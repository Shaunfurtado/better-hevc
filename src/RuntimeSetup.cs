using System;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Net;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.Win32;

namespace BetterHevc
{
    public static class RuntimeSetup
    {
        const string Release = "vlc-3.0.24";
        const string ArchiveUrl = "https://download.videolan.org/pub/videolan/vlc/3.0.24/win64/vlc-3.0.24-win64.zip";
        const string Digest = "fcf30850371ad10c9373cc4f0f4501e7dee49e3e9ae9f20c72fb2661a1ca6323";
        const int ArchiveSize = 82765861;
        const string OwnerFile = ".betterhevc-staging";
        static readonly string[] RequiredFiles = {
            "COPYING.txt", "vlc.exe", "libvlc.dll", "libvlccore.dll",
            @"plugins\access\libfilesystem_plugin.dll", @"plugins\codec\libavcodec_plugin.dll",
            @"plugins\codec\libd3d11va_plugin.dll", @"plugins\demux\libmp4_plugin.dll",
            @"plugins\demux\libmkv_plugin.dll", @"plugins\packetizer\libpacketizer_hevc_plugin.dll",
            @"plugins\video_output\libdirect3d11_plugin.dll", @"plugins\audio_output\libmmdevice_plugin.dll"
        };

        static string RuntimeRoot { get { return Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "runtime"); } }

        // Use machine-owned installation metadata, then the app's explicit private directory.
        public static string Find()
        {
            string registered = null;
            try
            {
                using (var machine = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64))
                using (var vlc = machine.OpenSubKey(@"SOFTWARE\VideoLAN\VLC"))
                    if (vlc != null) registered = vlc.GetValue("InstallDir") as string;
            }
            catch (System.Security.SecurityException) { }
            catch (UnauthorizedAccessException) { }
            catch (IOException) { }
            string standard = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), @"VideoLAN\VLC");
            if (ValidRuntime(registered, false)) return Path.GetFullPath(registered);
            if (!String.Equals(registered, standard, StringComparison.OrdinalIgnoreCase) && ValidRuntime(standard, false)) return standard;
            return FindPrivate();
        }

        public static string FindPrivate()
        {
            string local = Path.Combine(RuntimeRoot, Release);
            if (!Directory.Exists(local)) return null;
            try { RejectLink(RuntimeRoot); RejectLink(local); }
            catch (IOException) { return null; }
            catch (UnauthorizedAccessException) { return null; }
            return ValidRuntime(local, true) ? local : null;
        }

        static bool ValidRuntime(string path, bool exactVersion)
        {
            try
            {
                if (String.IsNullOrWhiteSpace(path) || !Path.IsPathRooted(path) ||
                    !String.Equals(Path.GetFullPath(path).TrimEnd('\\'), path.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase))
                    return false;
                foreach (string file in RequiredFiles)
                {
                    var info = new FileInfo(Path.Combine(path, file));
                    if (!info.Exists || info.Length == 0) return false;
                }
                Version libraryVersion = null;
                foreach (string dll in new[] { "libvlc.dll", "libvlccore.dll" })
                {
                    string file = Path.Combine(path, dll);
                    if (!IsX64(file)) return false;
                    var version = FileVersionInfo.GetVersionInfo(file);
                    if (version.FileMajorPart != 3 || version.FileMinorPart != 0 || version.FileBuildPart < 24 ||
                        (exactVersion && (version.FileBuildPart != 24 || version.FilePrivatePart != 0))) return false;
                    var fixedVersion = new Version(version.FileMajorPart, version.FileMinorPart, version.FileBuildPart, version.FilePrivatePart);
                    if (libraryVersion != null && libraryVersion != fixedVersion) return false;
                    libraryVersion = fixedVersion;
                }
                return true;
            }
            catch (IOException) { return false; }
            catch (UnauthorizedAccessException) { return false; }
            catch (ArgumentException) { return false; }
            catch (NotSupportedException) { return false; }
            catch (System.Security.SecurityException) { return false; }
            catch (System.ComponentModel.Win32Exception) { return false; }
        }

        static bool IsX64(string file)
        {
            using (var reader = new BinaryReader(File.OpenRead(file)))
            {
                if (reader.BaseStream.Length < 64 || reader.ReadUInt16() != 0x5a4d) return false;
                reader.BaseStream.Position = 0x3c;
                int offset = reader.ReadInt32();
                if (offset < 64 || offset > reader.BaseStream.Length - 6) return false;
                reader.BaseStream.Position = offset;
                return reader.ReadUInt32() == 0x4550 && reader.ReadUInt16() == 0x8664;
            }
        }

        public static Task<string> DownloadAsync(IProgress<int> progress, CancellationToken cancel)
        {
            return Task.Run(() => Prepare(progress, cancel), cancel);
        }

        static string Prepare(IProgress<int> progress, CancellationToken cancel)
        {
            string root = RuntimeRoot;
            string target = Path.Combine(root, Release);
            string stage = Path.Combine(root, ".setup-pending");
            cancel.ThrowIfCancellationRequested();
            if (!Directory.Exists(stage) && FindPrivate() != null)
            {
                if (progress != null) progress.Report(100);
                return target;
            }
            Directory.CreateDirectory(root);
            RejectLink(root);
            using (AcquireLock(Path.Combine(root, ".setup.lock"), cancel))
            {
                cancel.ThrowIfCancellationRequested();
                if (File.Exists(target)) throw new IOException("A file already occupies the private VLC directory: " + target);
                if (Directory.Exists(target)) RejectLink(target);
                if (Directory.Exists(stage)) CleanPreviousStage(stage);
                if (ValidRuntime(target, true))
                {
                    if (progress != null) progress.Report(100);
                    return target;
                }
                Directory.CreateDirectory(stage);
                File.WriteAllText(Path.Combine(stage, OwnerFile), Release);
                try
                {
                    using (var archive = new FileStream(Path.Combine(stage, "download.zip"), FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None))
                    {
                        Download(archive, progress, cancel);
                        archive.Position = 0;
                        using (var hash = SHA256.Create())
                        {
                            string actual = BitConverter.ToString(hash.ComputeHash(archive)).Replace("-", "");
                            if (!actual.Equals(Digest, StringComparison.OrdinalIgnoreCase))
                                throw new InvalidDataException("The VLC archive did not match VideoLAN's SHA-256 checksum.");
                        }
                        archive.Position = 0;
                        Extract(archive, stage, progress, cancel);
                    }
                    string unpacked = Path.Combine(stage, Release);
                    if (!ValidRuntime(unpacked, true)) throw new InvalidDataException("The downloaded VLC runtime is incomplete.");
                    GeneratePluginCache(unpacked, cancel);
                    cancel.ThrowIfCancellationRequested();
                    // Same-volume directory moves prevent playback from observing a partial install.
                    if (Directory.Exists(target)) Directory.Move(target, target + ".previous-" + Guid.NewGuid().ToString("N"));
                    Directory.Move(unpacked, target);
                    if (progress != null) progress.Report(100);
                    return target;
                }
                finally
                {
                    // A locked temporary file can be cleaned on the next setup attempt.
                    try { CleanPreviousStage(stage); }
                    catch (IOException) { }
                    catch (UnauthorizedAccessException) { }
                }
            }
        }

        static FileStream AcquireLock(string path, CancellationToken cancel)
        {
            while (true)
            {
                cancel.ThrowIfCancellationRequested();
                try { return new FileStream(path, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None); }
                catch (IOException e)
                {
                    int code = e.HResult & 0xffff;
                    if (code != 32 && code != 33) throw;
                    cancel.WaitHandle.WaitOne(200);
                }
            }
        }

        // Only run the helper freshly extracted from the verified archive. libVLC can
        // discover plugins itself if cache generation is unavailable on this machine.
        static void GeneratePluginCache(string unpacked, CancellationToken cancel)
        {
            cancel.ThrowIfCancellationRequested();
            string plugins = Path.Combine(unpacked, "plugins");
            string portable = Path.Combine(unpacked, "portable");
            var start = new ProcessStartInfo(Path.Combine(unpacked, "vlc-cache-gen.exe"), "\"" + plugins + "\"");
            // VLC 3's Windows portable-directory probe uses a MAX_PATH buffer.
            if (start.FileName.Length >= 260 || portable.Length >= 260 || Directory.Exists(portable) || File.Exists(portable)) return;
            start.WorkingDirectory = unpacked;
            start.UseShellExecute = false;
            start.CreateNoWindow = true;
            start.EnvironmentVariables.Remove("VLC_PLUGIN_PATH");
            start.EnvironmentVariables.Remove("VLC_DATA_PATH");
            start.EnvironmentVariables["PATH"] = Environment.SystemDirectory;
            bool isolated = false;
            try
            {
                Directory.CreateDirectory(portable);
                isolated = true;
                using (var helper = Process.Start(start))
                {
                    var timer = Stopwatch.StartNew();
                    while (!helper.WaitForExit(100))
                    {
                        if (!cancel.IsCancellationRequested && timer.Elapsed < TimeSpan.FromSeconds(30)) continue;
                        helper.Kill();
                        helper.WaitForExit(2000);
                        break;
                    }
                    // VideoLAN atomically replaces plugins.dat after writing this scratch file.
                    try { File.Delete(Path.Combine(plugins, "plugins.dat." + helper.Id)); }
                    catch (IOException) { }
                    catch (UnauthorizedAccessException) { }
                }
            }
            catch (System.ComponentModel.Win32Exception) { }
            catch (InvalidOperationException) { }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
            finally
            {
                if (isolated)
                {
                    try { RejectLink(portable); DeleteStagedTree(portable, null); }
                    catch (IOException) { }
                    catch (UnauthorizedAccessException) { }
                }
            }
            cancel.ThrowIfCancellationRequested();
        }

        static void RejectLink(string path)
        {
            if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
                throw new IOException("Runtime setup encountered a linked directory: " + path);
        }

        static void CleanPreviousStage(string stage)
        {
            RejectLink(stage);
            string marker = Path.Combine(stage, OwnerFile);
            if (!File.Exists(marker) || File.ReadAllText(marker) != Release)
            {
                Directory.Move(stage, stage + ".previous-" + Guid.NewGuid().ToString("N"));
                return;
            }
            DeleteStagedTree(stage, marker);
        }

        static void DeleteStagedTree(string directory, string marker)
        {
            foreach (string file in Directory.GetFiles(directory))
                if (!String.Equals(file, marker, StringComparison.OrdinalIgnoreCase)) File.Delete(file);
            foreach (string subdir in Directory.GetDirectories(directory))
            {
                if ((File.GetAttributes(subdir) & FileAttributes.ReparsePoint) != 0) Directory.Delete(subdir, false);
                else DeleteStagedTree(subdir, null);
            }
            // Keep recovery ownership intact if removal stops at a locked file.
            if (marker != null) File.Delete(marker);
            Directory.Delete(directory, false);
        }

        static void Download(Stream output, IProgress<int> progress, CancellationToken cancel)
        {
            var request = (HttpWebRequest)WebRequest.Create(ArchiveUrl);
            request.AllowAutoRedirect = false;
            request.Timeout = 30000;
            request.ReadWriteTimeout = 30000;
            request.UserAgent = "BetterHEVC/1.0";
            int last = -1;
            using (cancel.Register(request.Abort))
            try
            {
                using (var response = (HttpWebResponse)request.GetResponse())
                using (var input = response.GetResponseStream())
                {
                    if (response.StatusCode != HttpStatusCode.OK || (response.ContentLength >= 0 && response.ContentLength != ArchiveSize))
                        throw new InvalidDataException("VideoLAN returned an unexpected response for this version of VLC.");
                    byte[] buffer = new byte[128 * 1024];
                    int read, total = 0;
                    while ((read = input.Read(buffer, 0, buffer.Length)) != 0)
                    {
                        cancel.ThrowIfCancellationRequested();
                        total += read;
                        if (total > ArchiveSize) throw new InvalidDataException("The VLC archive exceeded its expected size.");
                        output.Write(buffer, 0, read);
                        Report(progress, (int)(85L * total / ArchiveSize), ref last);
                    }
                    if (total != ArchiveSize) throw new EndOfStreamException("The VLC download ended early. Please retry.");
                }
            }
            catch (WebException) { cancel.ThrowIfCancellationRequested(); throw; }
            catch (IOException) { cancel.ThrowIfCancellationRequested(); throw; }
        }

        static void Extract(Stream stream, string stage, IProgress<int> progress, CancellationToken cancel)
        {
            using (var zip = new ZipArchive(stream, ZipArchiveMode.Read, true))
            {
                string basePath = Path.Combine(stage, Release) + Path.DirectorySeparatorChar;
                int count = 0, last = -1;
                byte[] buffer = new byte[128 * 1024];
                foreach (var entry in zip.Entries)
                {
                    cancel.ThrowIfCancellationRequested();
                    string name = entry.FullName.Replace('\\', '/');
                    if (!name.StartsWith(Release + "/", StringComparison.Ordinal) || name.IndexOf(':') >= 0)
                        throw new InvalidDataException("Unexpected path in the VLC archive.");
                    string path = Path.GetFullPath(Path.Combine(stage, name.Replace('/', Path.DirectorySeparatorChar)));
                    if (!path.StartsWith(basePath, StringComparison.OrdinalIgnoreCase))
                        throw new InvalidDataException("The VLC archive contains an out-of-bounds file.");
                    if (name.EndsWith("/", StringComparison.Ordinal)) Directory.CreateDirectory(path);
                    else
                    {
                        Directory.CreateDirectory(Path.GetDirectoryName(path));
                        using (var input = entry.Open())
                        using (var output = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                        {
                            int read;
                            while ((read = input.Read(buffer, 0, buffer.Length)) != 0)
                            {
                                cancel.ThrowIfCancellationRequested();
                                output.Write(buffer, 0, read);
                            }
                        }
                    }
                    Report(progress, 85 + 14 * ++count / zip.Entries.Count, ref last);
                }
            }
        }

        static void Report(IProgress<int> progress, int value, ref int last)
        {
            if (progress != null && value != last) progress.Report(value);
            last = value;
        }
    }
}
