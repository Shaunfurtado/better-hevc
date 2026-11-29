using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Forms;

internal sealed class DesktopSetup : Form
{
    const string NameOfTool = "Experimental HEVC desktop decoder";
    const int Cancelled = 1223;
    readonly Button install = new Button(), remove = new Button();
    readonly Label status = new Label();
    bool busy;

    DesktopSetup()
    {
        Text = NameOfTool;
        Font = SystemFonts.MessageBoxFont;
        AutoScaleMode = AutoScaleMode.Dpi;
        StartPosition = FormStartPosition.CenterScreen;
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        ClientSize = new Size(503, 185);
        var description = new Label { Text = "Install an experimental HEVC software decoder for desktop Media Foundation apps on this PC. Windows may select a different decoder. Photos and Media Player support depends on the app.", Left = 16, Top = 16, Width = 471, Height = 60 };
        install.Text = "Install decoder";
        remove.Text = "Remove decoder";
        install.SetBounds(16, 85, 146, 34);
        remove.SetBounds(170, 85, 146, 34);
        install.Click += async delegate { await Change("Install"); };
        remove.Click += async delegate { await Change("Remove"); };
        status.SetBounds(16, 134, 471, 44);
        status.Text = "Windows asks for administrator approval when you choose an action.";
        Controls.AddRange(new Control[] { description, install, remove, status });
        FormClosing += delegate(object sender, FormClosingEventArgs e) { if (busy) e.Cancel = true; };
    }

    async Task Change(string action)
    {
        busy = true;
        install.Enabled = remove.Enabled = false;
        status.Text = "Waiting for administrator approval and setup…";
        try
        {
            int code = await Task.Run(delegate {
                var start = new ProcessStartInfo(Application.ExecutablePath, "--apply " + action);
                start.UseShellExecute = true;
                start.Verb = "runas";
                using (var child = Process.Start(start)) { child.WaitForExit(); return child.ExitCode; }
            });
            status.Text = code == 0 ? (action == "Install" ? "Installed. Reopen your desktop media application." : "Desktop decoder removed.")
                : "Setup did not finish. See the setup error for details.";
        }
        catch (Win32Exception ex) { status.Text = ex.NativeErrorCode == Cancelled ? "Administrator approval was cancelled." : ex.Message; }
        catch (Exception ex) { status.Text = ex.Message; }
        finally { busy = false; install.Enabled = remove.Enabled = true; }
    }

    // SYSTEM_INFO is 48 bytes on x64. Only wProcessorArchitecture is needed.
    [StructLayout(LayoutKind.Explicit, Size=48)]
    struct SystemInfo { [FieldOffset(0)] internal ushort Architecture; }
    [DllImport("kernel32.dll")] static extern void GetNativeSystemInfo(out SystemInfo info);

    static byte[] Resource(string name)
    {
        using (var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream(name))
        using (var bytes = new MemoryStream())
        {
            if (stream == null) throw new InvalidDataException("Missing setup resource " + name);
            stream.CopyTo(bytes);
            return bytes.ToArray();
        }
    }

    static SortedDictionary<string,string> ExpectedFiles()
    {
        var result = new SortedDictionary<string,string>(StringComparer.OrdinalIgnoreCase);
        using (var reader = new StringReader(Encoding.ASCII.GetString(Resource("SHA256SUMS.txt"))))
        {
            string line;
            while ((line = reader.ReadLine()) != null)
            {
                if (line.Length < 67 || line.Substring(64,2) != "  ") throw new InvalidDataException("Invalid setup manifest.");
                string name = line.Substring(66);
                if (name != Path.GetFileName(name)) throw new InvalidDataException("Invalid component name.");
                result.Add(name,line.Substring(0,64));
            }
        }
        return result;
    }
    static void CheckHash(string filename, string expected)
    {
        using (var stream = File.OpenRead(filename))
        using (var sha = SHA256.Create())
        {
            string hash = BitConverter.ToString(sha.ComputeHash(stream)).Replace("-","");
            if (!String.Equals(hash,expected,StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException("This file does not match the setup build: " + Path.GetFileName(filename));
        }
    }
    static SecurityIdentifier Sid(string id) { return new SecurityIdentifier(id); }
    static string NewAdminStage()
    {
        string parent = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        if ((File.GetAttributes(parent) & FileAttributes.ReparsePoint) != 0) throw new IOException("Program Files is redirected.");
        var acl = new DirectorySecurity();
        acl.SetOwner(Sid("S-1-5-32-544"));
        acl.SetAccessRuleProtection(true,false);
        foreach (var id in new[] {"S-1-5-32-544","S-1-5-18"})
            acl.AddAccessRule(new FileSystemAccessRule(Sid(id),FileSystemRights.FullControl,
                            InheritanceFlags.ObjectInherit | InheritanceFlags.ContainerInherit,PropagationFlags.None,AccessControlType.Allow));
        string stage = Path.Combine(parent,"Better HEVC Setup " + Guid.NewGuid().ToString("N"));
        if (Directory.Exists(stage)) throw new IOException("Unexpected existing setup directory.");
        Directory.CreateDirectory(stage,acl);
        return stage;
    }
    static void InvokeInstaller(string stage, string action)
    {
        string powershell = Path.Combine(Environment.SystemDirectory,@"WindowsPowerShell\v1.0\powershell.exe");
        var psi = new ProcessStartInfo(powershell, "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File \"" +
                Path.Combine(stage,"DesktopCodec.ps1") + "\" " + action);
        psi.WorkingDirectory = stage;
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        psi.RedirectStandardOutput = true;
        psi.RedirectStandardError = true;
        psi.EnvironmentVariables["PSModulePath"] = Path.Combine(Path.GetDirectoryName(powershell),"Modules");
        using (var child = Process.Start(psi))
        {
            var output = child.StandardOutput.ReadToEndAsync();
            var error = child.StandardError.ReadToEndAsync();
            child.WaitForExit();
            Task.WaitAll(output,error);
            if (child.ExitCode != 0)
            {
                string detail = String.IsNullOrWhiteSpace(error.Result) ? output.Result : error.Result;
                throw new InvalidOperationException("Windows setup returned " + child.ExitCode + ".\r\n" + detail.Trim());
            }
        }
    }
    static void Apply(string action)
    {
        using (var identity = WindowsIdentity.GetCurrent())
            if (!new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator))
                throw new UnauthorizedAccessException("Administrator approval is required.");
        var files = ExpectedFiles();
        string source = AppDomain.CurrentDomain.BaseDirectory;
        string stage = NewAdminStage();
        try
        {
            File.WriteAllBytes(Path.Combine(stage,"DesktopCodec.ps1"),Resource("DesktopCodec.ps1"));
            CheckHash(Path.Combine(stage,"DesktopCodec.ps1"),files["DesktopCodec.ps1"]);
            if (action == "Install")
            {
                foreach (var item in files)
                {
                    if (item.Key == "DesktopCodec.ps1") continue;
                    string target = Path.Combine(stage,item.Key);
                    // Copy data only. Retain the protected stage's ACL.
                    using (var original = File.OpenRead(Path.Combine(source,item.Key)))
                    using (var copy = new FileStream(target,FileMode.CreateNew,FileAccess.Write,FileShare.None))
                        original.CopyTo(copy);
                    CheckHash(target,item.Value);
                }
                File.WriteAllBytes(Path.Combine(stage,"SHA256SUMS.txt"),Resource("SHA256SUMS.txt"));
            }
            InvokeInstaller(stage,action);
        }
        finally
        {
            foreach (string file in files.Keys) File.Delete(Path.Combine(stage,file));
            File.Delete(Path.Combine(stage,"SHA256SUMS.txt"));
            Directory.Delete(stage,false);
        }
    }

    [STAThread]
    static int Main(string[] args)
    {
        bool testing = args.Length == 1 && args[0] == "--self-test";
        bool unattended = args.Length == 2 && args[0] == "--apply-quiet";
        try
        {
            SystemInfo info;
            GetNativeSystemInfo(out info);
            if (!Environment.Is64BitProcess || info.Architecture != 9) throw new PlatformNotSupportedException("This preview requires x64 Windows with an Intel or AMD processor.");
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            if (args.Length == 0) { Application.Run(new DesktopSetup()); return 0; }
            if (testing)
            {
                using (var form = new DesktopSetup())
                {
                    if (!form.install.Enabled || !form.remove.Enabled || form.Controls.Count != 4) return 1;
                    foreach (var item in ExpectedFiles()) CheckHash(Path.Combine(AppDomain.CurrentDomain.BaseDirectory,item.Key),item.Value);
                }
                return 0;
            }
            if (args.Length == 2 && (args[0] == "--apply" || unattended) && (args[1] == "Install" || args[1] == "Remove"))
                { Apply(args[1]); return 0; }
            return 2;
        }
        catch (Exception ex)
        {
            if (testing || unattended) Console.Error.WriteLine(ex);
            else MessageBox.Show(ex.Message,NameOfTool,MessageBoxButtons.OK,MessageBoxIcon.Error);
            return 1;
        }
    }
}
