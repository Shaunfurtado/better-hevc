using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Web.Script.Serialization;
using System.Windows.Forms;

namespace BetterHevc
{
    internal sealed class Probe
    {
        internal readonly string Output;
        internal readonly bool Software;
        internal bool Finished;
        internal long First = -1, MediaTime, Duration;
        internal long FormReady, Discovered, LibraryReady, EngineReady, PlayRequest;
        internal int Decoded, Displayed, Lost, DecodedAudio;
        internal string Dimensions = "";
        internal Probe(string output, bool software) { Output = output; Software = software; }

        internal void Finish(bool success, string reason)
        {
            if (Finished) return;
            Finished = true;
            var process = Process.GetCurrentProcess();
            var report = new { success, engineVersion = Program.EngineVersion, mode = Software ? "software" : "auto",
                elapsedMs = Program.Clock.ElapsedMilliseconds, firstFrameMs = First, decoded = Decoded, displayed = Displayed,
                lost = Lost, decodedAudio = DecodedAudio, dimensions = Dimensions, mediaTimeMs = MediaTime, durationMs = Duration,
                formReadyMs = FormReady, discoveryReadyMs = Discovered, libraryReadyMs = LibraryReady,
                engineReadyMs = EngineReady, playRequestedMs = PlayRequest,
                exitReason = reason, peakWorkingSetBytes = process.PeakWorkingSet64, cpuMs = (long)process.TotalProcessorTime.TotalMilliseconds };
            // CreateNew protects existing files and makes concurrent invocations fail independently.
            using (var stream = new FileStream(Output, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            using (var writer = new StreamWriter(stream, new UTF8Encoding(false)))
                writer.WriteLine(new JavaScriptSerializer().Serialize(report));
            Environment.ExitCode = success ? 0 : 1;
        }
    }

    internal static class Program
    {
        internal static readonly Stopwatch Clock = new Stopwatch();
        internal static string EngineVersion = "";
        internal static bool PrivateEngineOnly;
        [STAThread]
        static int Main(string[] args)
        {
            Clock.Start();
            PrivateEngineOnly = args.Length > 0 && args[0] == "--private-engine";
            if (PrivateEngineOnly) args = args.Skip(1).ToArray();
            Probe probe = null;
            bool testing = args.Length > 0 && args[0] == "--probe";
            try
            {
                if (testing)
                {
                    if ((args.Length != 3 && args.Length != 4) || (args.Length == 4 && args[3] != "--software"))
                        return 2;
                    probe = new Probe(Path.GetFullPath(args[2]), args.Length == 4);
                    if (File.Exists(probe.Output)) return 2;
                    args = new[] { args[1] };
                }
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.SetUnhandledExceptionMode(UnhandledExceptionMode.ThrowException);
                using (var form = new PlayerWindow(args, probe)) Application.Run(form);
                if (probe != null && !probe.Finished) probe.Finish(false, "closed");
            }
            catch (Exception error)
            {
                if (testing)
                {
                    try { if (probe != null) probe.Finish(false, "initialization-error"); }
                    catch (IOException) { }
                    catch (UnauthorizedAccessException) { }
                }
                else MessageBox.Show(error.Message, "Better HEVC", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 1;
            }
            return Environment.ExitCode;
        }
    }
}
