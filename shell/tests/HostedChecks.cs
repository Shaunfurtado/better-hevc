using Microsoft.Win32;
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading;
using System.Security.Principal;

namespace BetterHevc.Shell
{
    internal static class HostedChecks
    {
        const string slot = @"\ShellEx\{E357FCCD-A995-4576-B01F-234630154E96}";
        static void Require(bool condition,string detail) { if (!condition) throw new InvalidOperationException(detail); }

        static string Key(RegistryKey root,string path)
        {
            using (var key = root.OpenSubKey(path)) {
                if (key == null) return "(absent)";
                return "key|" + String.Join("|",key.GetValueNames().OrderBy(n => n).Select(n =>
                    n + ":" + key.GetValueKind(n) + ":" + key.GetValue(n,null,RegistryValueOptions.DoNotExpandEnvironmentNames)));
            }
        }
        static string OpenSettings(string ext) {
            return Key(Registry.CurrentUser,@"Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\" + ext + @"\UserChoice");
        }
        static string State(string ext) {
            return String.Join("\n",new[] {
                OpenSettings(ext),
                Key(Registry.CurrentUser,@"Software\Classes\" + ext),
                Key(Registry.CurrentUser,@"Software\Classes\" + ext + @"\ShellEx"),
                Key(Registry.CurrentUser,@"Software\Classes\" + ext + slot),
                Key(Registry.ClassesRoot,ext),
                Key(Registry.ClassesRoot,ext + slot)
            });
        }
        static int Run(string program, string arguments)
        {
            using (var child = Process.Start(new ProcessStartInfo(program,arguments) { UseShellExecute = false })) {
                if (!child.WaitForExit(45000)) { child.Kill(); throw new TimeoutException("Shell acceptance probe timed out."); }
                return child.ExitCode;
            }
        }
        static int Extract(string checker, string fixture, string mode)
        {
            string name = Guid.NewGuid().ToString("N") + Path.GetExtension(fixture);
            var scratch = Directory.CreateDirectory(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"Temp"));
            string file = Path.Combine(scratch.FullName,name);
            File.Copy(fixture,file);
            try {
                Console.WriteLine("{0} {1}",Path.GetFileName(fixture),mode);
                int code = Run(checker,"\"" + file + "\" " + mode);
                Require(code == 0 || code == 1 || code == 5, "Probe failed outside the thumbnail check, exit " + code);
                return code;
            } finally { File.Delete(file); }
        }
        static int Main(string[] args)
        {
            try {
                Require(Environment.GetEnvironmentVariable("GITHUB_ACTIONS") == "true" &&
                        Environment.GetEnvironmentVariable("BETTER_HEVC_HOSTED_THUMBNAILS") == "disposable" &&
                        Environment.GetEnvironmentVariable("BETTER_HEVC_RUNNER_ENVIRONMENT") == "github-hosted" &&
                        Environment.Is64BitProcess, "Requires an explicitly opted-in disposable hosted x64 runner.");
                Require(args.Length == 4,"Expected checker, HEVC MOV, HEVC MP4 and H.264 MP4.");
                using (var identity = WindowsIdentity.GetCurrent()) {
                    var elevated = new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator);
                    Console.WriteLine("Test profile has an enabled Administrators group: {0}",elevated);
                    Require(!elevated,"Per-user COM must be tested in a standard-user process.");
                }
                string checker = args[0];
                int inventory = Run(checker,"--clean-inventory");
                Require(inventory != 77,"This Windows image has no working Shell thumbnail cache.");
                Require(inventory == 0,"Clean baseline requires zero HEVC Media Foundation transforms.");
                Require(!ThumbnailState.HasRegistration(),"A pre-existing thumbnail setup owns this profile.");
                Require(Key(Registry.ClassesRoot,@"CLSID\" + ThumbnailState.ClassId) == "(absent)","Desktop thumbnail class already registered.");
                var settings = ThumbnailState.PhoneTypes.ToDictionary(e => e,State);
                var opening = ThumbnailState.PhoneTypes.ToDictionary(e => e,OpenSettings);
                Console.WriteLine("Before enabling:");
                var baseline = args.Skip(1).Select(file => Extract(checker,file,"--bars-force")).ToArray();
                Require(baseline[0] != 0 && baseline[1] != 0,"Original thumbnail provider already decodes HEVC on this image.");
                var bridge = ThumbnailEngine.Prepare(Console.WriteLine,CancellationToken.None);
                try {
                    ThumbnailState.Apply(true,bridge);
                    foreach (string ext in ThumbnailState.PhoneTypes) {
                        using (var key = Registry.ClassesRoot.OpenSubKey(ext + slot)) {
                            Require(key != null && (string)key.GetValue("") == ThumbnailState.ClassId,"Merged provider mapping missing for " + ext);
                        }
                        Require(OpenSettings(ext) == opening[ext],"Open-with choice changed for " + ext);
                    }
                    Console.WriteLine("Provider enabled:");
                    foreach (string file in args.Skip(1))
                        foreach (string mode in new[] {"--bars","--bars-force"})
                            Require(Extract(checker,file,mode) == 0,"Shell failed to return the expected five-color video thumbnail for " + Path.GetFileName(file));
                } finally {
                    ThumbnailState.Apply(false,null);
                    foreach (string ext in ThumbnailState.PhoneTypes)
                        Require(settings[ext] == State(ext),"Initial association snapshot differs after removal for " + ext);
                    Require(!ThumbnailState.HasRegistration() && Key(Registry.ClassesRoot,@"CLSID\"+ThumbnailState.ClassId) == "(absent)",
                        "Registration or journal still present after removal.");
                    Console.WriteLine("Per-user and merged thumbnail bindings, class ownership and open-with settings match the baseline.");
                }
                Console.WriteLine("After removal, fresh fixture copies:");
                for (int i=0;i<baseline.Length;++i)
                    Require(Extract(checker,args[i+1],"--bars-force") == baseline[i],"Baseline extraction changed after removal.");
                Console.WriteLine("Ordinary-extension video pixels, open-with settings and handler restoration passed.");
                return 0;
            } catch(Exception ex) { Console.Error.WriteLine(ex); return 1; }
        }
    }
}
