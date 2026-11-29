using System;
using System.IO;
using System.Diagnostics;
using System.Reflection;
using System.Security.Cryptography;
using System.Threading;

namespace BetterHevc.Shell
{
    internal static class ThumbnailEngine
    {
        internal const string Release = "3.3.6";
        internal const string HomePage = "https://github.com/Xanashi/Icaros/releases/tag/v3.3.6";
        const string ArchiveUrl = "https://github.com/Xanashi/Icaros/releases/download/v3.3.6/Icaros_v3.3.6.zip";
        const string ArchiveHash = "18854b445420e7167b5f54696009c9ffbc0e7917da9d9a686eac71ea3c81d47a";
        const long ArchiveLength = 11554104;
        internal const string Bridge = "BetterHevcThumbnail.dll";
        static readonly string[,] EngineFiles = {
            {"avcodec-ics-62.dll", "4948B0BB55CA6A0F8A587AD901D99A565B7EF79C2140A6160BD792A0E8DECA33"},
            {"avformat-ics-62.dll", "DC9A1578798A2F542A21057539F64DF327BC9713BE5FAE4368F970F85235F07B"},
            {"avutil-ics-60.dll", "8AB7DD6469373B630A08BBBCDE1930736403E12AE4F35C74D6F99CC02C7122CB"},
            {"IcarosCache.dll", "C736D79AC24F9ADAA5E8350E772B258FD841354EC96F56E25EBA2E2E839E84B7"},
            {"IcarosPropertyHandler.dll", "7A93D1C28D1BFB276CB77B9AB37D507305240C2A9EF7FAE70728276FBE8A5453"},
            {"IcarosThumbnailProvider.dll", "7A8A3E54D320C0DB40554C0F77D64547961C42DCDF08930786C8DB850A877AE3"},
            {"libunarr-ics.dll", "B330E5F0A6799C740724969618E0D0A36A96549E4E1C40421CE2E63EB4688D02"},
            {"swscale-ics-9.dll", "A17D17960689DF4B2223BE2A24099E3697BF4610CB8FB51A457E83202B6FD987"}
        };
        internal static string Root { get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "BetterHEVC", "ExplorerThumbnails"); } }

        static string Hash(Stream stream)
        {
            using (var hash = SHA256.Create()) return BitConverter.ToString(hash.ComputeHash(stream)).Replace("-", "");
        }
        static bool Matches(string file, string expected)
        {
            if (!File.Exists(file)) return false;
            using (var stream = File.OpenRead(file)) return String.Equals(Hash(stream), expected, StringComparison.OrdinalIgnoreCase);
        }
        static bool Valid(string folder, string bridgeHash)
        {
            if (!Matches(Path.Combine(folder, Bridge), bridgeHash)) return false;
            if (!File.Exists(Path.Combine(folder, "Icaros", "Licenses", "Icaros License.txt"))) return false;
            for (int i = 0; i < EngineFiles.GetLength(0); ++i)
                if (!Matches(Path.Combine(folder, "Icaros", "64-bit", EngineFiles[i, 0]), EngineFiles[i, 1])) return false;
            return true;
        }
        static Stream OpenBridge()
        {
            var resource = Assembly.GetExecutingAssembly().GetManifestResourceStream(Bridge);
            if (resource == null) throw new InvalidDataException("The embedded thumbnail bridge is missing.");
            return resource;
        }
        static void RunTool(string executable, string arguments, int timeoutSeconds, string error, CancellationToken cancel)
        {
            var info = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, executable), arguments);
            info.UseShellExecute = false;
            info.CreateNoWindow = true;
            using (var child = Process.Start(info))
            {
                var clock = Stopwatch.StartNew();
                while (!child.WaitForExit(100))
                {
                    if (!cancel.IsCancellationRequested && clock.Elapsed.TotalSeconds < timeoutSeconds) continue;
                    child.Kill();
                    child.WaitForExit();
                    cancel.ThrowIfCancellationRequested();
                    throw new TimeoutException(error);
                }
                if (child.ExitCode != 0) throw new IOException(error + " (exit " + child.ExitCode + ")");
            }
        }

        internal static string Prepare(Action<string> report, CancellationToken cancel)
        {
            return PrepareAt(Root, report, cancel);
        }
        internal static string PrepareAt(string root, Action<string> report, CancellationToken cancel)
        {
            string bridgeHash;
            using (var source = OpenBridge()) bridgeHash = Hash(source);
            var folder = Path.Combine(root, "Icaros-" + Release + "-" + bridgeHash.Substring(0, 12));
            if (Valid(folder, bridgeHash)) return Path.Combine(folder, Bridge);
            Directory.CreateDirectory(root);
            var stage = Path.Combine(root, ".stage-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(stage);
            try
            {
                var zip = Path.Combine(stage, "upstream.zip");
                report("Downloading Icaros from its publisher…");
                RunTool("curl.exe", "-q --fail --silent --show-error --location --proto =https --proto-redir =https " +
                    "--connect-timeout 15 --max-time 90 --retry 1 --max-filesize 11554104 --output \"" + zip + "\" " + ArchiveUrl,
                    200, "Could not download the official Icaros ZIP. Check the connection and retry.", cancel);
                if (new FileInfo(zip).Length != ArchiveLength) throw new InvalidDataException("The download was incomplete.");
                report("Checking and preparing the thumbnail engine…");
                if (!Matches(zip, ArchiveHash)) throw new InvalidDataException("The archive failed its SHA-256 check.");
                cancel.ThrowIfCancellationRequested();
                var upstream = Path.Combine(stage, "Icaros");
                Directory.CreateDirectory(upstream);
                // Icaros uses LZMA ZIP entries; the Windows 11 inbox tar supports them.
                RunTool("tar.exe", "-xf \"" + zip + "\" -C \"" + upstream + "\"", 75,
                    "Windows could not extract the verified archive.", cancel);
                File.Delete(zip);
                using (var source = OpenBridge())
                using (var dest = File.Create(Path.Combine(stage, Bridge))) source.CopyTo(dest);
                if (!Valid(stage, bridgeHash)) throw new InvalidDataException("The prepared engine failed verification.");
                cancel.ThrowIfCancellationRequested();
                // An older copy may still be loaded by the shell. Preserve it if damaged.
                if (Directory.Exists(folder)) folder += "-" + Guid.NewGuid().ToString("N");
                Directory.Move(stage, folder);
                return Path.Combine(folder, Bridge);
            }
            finally
            {
                if (Directory.Exists(stage) && Path.GetDirectoryName(stage) == root &&
                    (File.GetAttributes(stage) & FileAttributes.ReparsePoint) == 0)
                {
                    try { Directory.Delete(stage, true); }
                    catch (IOException) { }
                    catch (UnauthorizedAccessException) { }
                }
            }
        }
    }
}
