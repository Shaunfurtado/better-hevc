using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using Microsoft.Win32;

namespace BetterHevc.Shell
{
    internal static class RegistrationChecks
    {
        const string Role = @"\ShellEx\{E357FCCD-A995-4576-B01F-234630154E96}";
        [DllImport("shell32.dll")]
        static extern void SHChangeNotify(int change, uint flags, IntPtr item1, IntPtr item2);
        static void Refresh() { SHChangeNotify(0x08000000, 0, IntPtr.Zero, IntPtr.Zero); }
        static void Check(bool ok, string message) { if (!ok) throw new InvalidOperationException(message); }
        static int Extract(string checker, string file, string mode)
        {
            using (var child = Process.Start(new ProcessStartInfo(checker, "\"" + file + "\" " + mode)
                { UseShellExecute = false }))
            {
                if (!child.WaitForExit(30000)) { child.Kill(); throw new TimeoutException("Shell test timed out."); }
                return child.ExitCode;
            }
        }
        static string FreshCopy(string root, string card, string ext)
        {
            var target = Path.Combine(root, Guid.NewGuid().ToString("N") + ext);
            File.Copy(card, target);
            return target;
        }
        static void RoundTrip(RegistryKey scratch, string bridge)
        {
            using (var classes = scratch.CreateSubKey("MockClasses"))
            using (var state = scratch.CreateSubKey("MockState"))
            {
                var setup = new ThumbnailState(classes, state);
                var types = new string[] { ".new", ".preexisting", ".changed" };
                using (var initial = classes.CreateSubKey(".preexisting" + Role))
                    initial.SetValue("", "%TEST_PRIOR%", RegistryValueKind.ExpandString);
                setup.Enable(types, bridge);
                setup.Enable(types, bridge);
                using (var changed = classes.CreateSubKey(".changed" + Role)) changed.SetValue("", "{later-provider}");
                setup.Remove(types);
                setup.Remove(types);
                using (var old = classes.OpenSubKey(".preexisting" + Role))
                {
                    Check((string)old.GetValue("", "", RegistryValueOptions.DoNotExpandEnvironmentNames) == "%TEST_PRIOR%", "Prior handler lost.");
                    Check(old.GetValueKind("") == RegistryValueKind.ExpandString, "Prior value type lost.");
                }
                using (var changed = classes.OpenSubKey(".changed" + Role))
                    Check((string)changed.GetValue("") == "{later-provider}", "Later handler overwritten.");
                Check(classes.OpenSubKey(".new") == null && state.GetValueNames().Length == 0, "Cleanup incomplete.");
            }
        }
        static int Main(string[] args)
        {
            if (args.Length != 3 && !(args.Length == 5 && args[3] == "--benchmark")) return 2;
            var work = Path.GetFullPath(args[0]);
            string key = Guid.NewGuid().ToString("N");
            string scratchPath = @"Software\BetterHevcThumbnailTest-" + key;
            var files = new System.Collections.Generic.List<string>();
            try
            {
                using (var existing = Registry.ClassesRoot.OpenSubKey(@"CLSID\" + ThumbnailState.ClassId))
                    Check(existing == null, "A thumbnail setup already owns this COM class. Use a fresh test account.");
                Directory.CreateDirectory(work);
                var bridge = ThumbnailEngine.PrepareAt(work, Console.WriteLine, CancellationToken.None);
                Check(ThumbnailEngine.PrepareAt(work, Console.WriteLine, CancellationToken.None) == bridge, "Offline reuse failed.");
                using (var privateKey = Registry.CurrentUser.CreateSubKey(scratchPath))
                {
                    RoundTrip(privateKey, bridge);
                    var ext = ".bhvt" + key;
                    var types = new[] { ext };
                    using (var live = Registry.CurrentUser.CreateSubKey(@"Software\Classes"))
                    using (var state = privateKey.CreateSubKey("IntegrationState"))
                    {
                        var setup = new ThumbnailState(live, state);
                        var before = FreshCopy(work, args[2], ext);
                        files.Add(before);
                        Check(Extract(args[1], before, "") != 0, "Unexpected matching thumbnail before registration.");
                        try
                        {
                            setup.Enable(types, bridge);
                            Refresh();
                            foreach (string mode in new[] { "", "--force" })
                            {
                                var path = FreshCopy(work, args[2], ext);
                                files.Add(path);
                                Check(Extract(args[1], path, mode) == 0, "Shell did not return the expected red / blue content.");
                            }
                            if (args.Length == 5) {
                                foreach (string fixture in new[] {args[2], args[4]}) {
                                    Console.WriteLine("Benchmark movie: " + Path.GetFileName(fixture));
                                    var path = FreshCopy(work, fixture, ext);
                                    files.Add(path);
                                    Check(Extract(args[1], path, "--benchmark") == 0, "Thumbnail benchmark failed.");
                                }
                            }
                        }
                        finally { setup.Remove(types); Refresh(); }
                        Check(live.OpenSubKey(ext) == null, "Test registration remains.");
                        var after = FreshCopy(work, args[2], ext);
                        files.Add(after);
                        Check(Extract(args[1], after, "") != 0, "Unexpected matching thumbnail after restoration.");
                    }
                }
                Console.WriteLine("Download integrity, offline reuse, handler restoration and Explorer content checks passed.");
                return 0;
            }
            catch (Exception e) { Console.Error.WriteLine(e.Message); return 1; }
            finally
            {
                Registry.CurrentUser.DeleteSubKeyTree(scratchPath, false);
                foreach (string f in files) File.Delete(f);
            }
        }
    }
}
