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
        const string ExtractorRelease = "https://github.com/ip7z/7zip/releases/download/26.06/";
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
            var path = Path.IsPathRooted(executable) ? executable : Path.Combine(Environment.SystemDirectory,executable);
            var info = new ProcessStartInfo(path, arguments);
            info.UseShellExecute = false;
            info.CreateNoWindow = true;
            info.WorkingDirectory = Environment.SystemDirectory;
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
        static void Download(string url, string file, long length, string hash, CancellationToken cancel)
        {
            RunTool("curl.exe","-q --fail --silent --show-error --location --proto =https --proto-redir =https " +
                "--connect-timeout 15 --max-time 90 --retry 1 --max-filesize " + length.ToString(System.Globalization.CultureInfo.InvariantCulture) +
                " --output \"" + file + "\" " + url,200,"Could not download " + Path.GetFileName(file) + " from its publisher",cancel);
            if (new FileInfo(file).Length != length || !Matches(file,hash))
                throw new InvalidDataException("The publisher download failed verification: " + Path.GetFileName(file));
        }
        static void Extract(string zip, string dest, Action<string> report, CancellationToken cancel)
        {
            if (File.Exists(Path.Combine(Environment.SystemDirectory,"tar.exe"))) {
                try {
                    RunTool("tar.exe","-xf \"" + zip + "\" -C \"" + dest + "\"",75,"Windows could not extract the verified archive",cancel);
                    return;
                } catch (IOException) { cancel.ThrowIfCancellationRequested(); }
            }
            ExtractPortable(zip,dest,report,cancel);
        }
        static void ExtractPortable(string zip, string dest, Action<string> report, CancellationToken cancel)
        {
            // Some inbox tar versions cannot unpack ZIP method 14 (LZMA). Get the
            // two official portable pieces only when needed; never search PATH.
            report("Downloading the verified 7-Zip extractor for this Windows version (2.4 MB)…");
            string temporary = Path.Combine(Path.GetDirectoryName(zip),"extract");
            Directory.CreateDirectory(temporary);
            string bootstrap = Path.Combine(temporary,"7zr.exe"), archive = Path.Combine(temporary,"7z2606-extra.7z");
            string exe = Path.Combine(temporary,"7za.exe");
            Download(ExtractorRelease+"7zr.exe",bootstrap,600064,"e80db2dad715a6c5adabe292d31ed54e11f4e9b99ca349827b50573b175891bc",cancel);
            Download(ExtractorRelease+"7z2606-extra.7z",archive,1758340,"396c180f12d2247c24b0b1fcd482c6fc2a2700f61211ffede1061dd971f5e104",cancel);
            RunTool(bootstrap,"e -y -bd -o\"" + temporary + "\" \"" + archive + "\" x64/7za.exe",60,"Could not extract the portable 7-Zip tool",cancel);
            if (!Matches(exe,"dd3757f31c97e33776f2590317d4fb12f2da075db3dbb1e3f94d0f2a01d84ffa"))
                throw new InvalidDataException("The portable extractor failed verification.");
            RunTool(exe,"x -y -bd -o\"" + dest + "\" \"" + zip + "\"",75,"Could not extract the verified Icaros archive",cancel);
            File.Delete(exe);
            File.Delete(archive);
            File.Delete(bootstrap);
            Directory.Delete(temporary,false);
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
                Download(ArchiveUrl,zip,ArchiveLength,ArchiveHash,cancel);
                report("Checking and preparing the thumbnail engine…");
                cancel.ThrowIfCancellationRequested();
                var upstream = Path.Combine(stage, "Icaros");
                Directory.CreateDirectory(upstream);
                Extract(zip,upstream,report,cancel);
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
