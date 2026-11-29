using System;
using System.Diagnostics;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace BetterHevc.Shell
{
    internal sealed class ThumbnailSetup : Form
    {
        [DllImport("kernel32.dll",SetLastError=true)]
        static extern bool IsWow64Process2(IntPtr process,out ushort processMachine,out ushort nativeMachine);
        readonly Button enable = new Button(), restore = new Button();
        readonly Label status = new Label();
        readonly CancellationTokenSource closing = new CancellationTokenSource();
        bool busy;

        ThumbnailSetup()
        {
            Text = "Explorer video thumbnails";
            Font = SystemFonts.MessageBoxFont;
            StartPosition = FormStartPosition.CenterScreen;
            AutoScaleMode = AutoScaleMode.Dpi;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            ClientSize = new Size(480, 223);
            var text = new Label { Left = 18, Top = 16, Width = 444, Height = 52,
                Text = "Use Icaros to show video frames for MOV, MP4, M4V, HEVC and H265 files in File Explorer. This changes thumbnail handling for these file types in your account." };
            var source = new LinkLabel { Left = 18, Top = 74, Width = 444, Height = 25,
                Text = "Icaros 3.3.6 · 11.6 MB (+2.4 MB when needed) · publisher and license" };
            source.LinkClicked += delegate { Process.Start(new ProcessStartInfo(ThumbnailEngine.HomePage) { UseShellExecute = true }); };
            enable.Text = "Enable thumbnails";
            enable.SetBounds(18, 110, 145, 34);
            enable.Click += async delegate { await Change(true); };
            restore.Text = "Restore previous handlers";
            restore.SetBounds(172, 110, 185, 34);
            restore.Click += async delegate { await Change(false); };
            status.SetBounds(18, 160, 444, 57);
            Controls.AddRange(new Control[] { text, source, enable, restore, status });
            RefreshButtons();
            FormClosing += delegate(object sender, FormClosingEventArgs e)
            {
                if (!busy) return;
                e.Cancel = true;
                closing.Cancel();
                status.Text = "Finishing the current operation…";
            };
        }
        void RefreshButtons()
        {
            enable.Enabled = !busy;
            restore.Enabled = !busy && ThumbnailState.HasRegistration();
        }
        async Task Change(bool install)
        {
            busy = true;
            RefreshButtons();
            try
            {
                var progress = new Progress<string>(message => status.Text = message);
                await Task.Run(() =>
                {
                    using (var gate = new Mutex(false, @"Local\BetterHEVC.ThumbnailSetup.8119A163"))
                    {
                        bool held;
                        try { held = gate.WaitOne(0); } catch (AbandonedMutexException) { held = true; }
                        if (!held) throw new InvalidOperationException("Another thumbnail setup is running.");
                        try
                        {
                            var bridge = install ? ThumbnailEngine.Prepare(((IProgress<string>)progress).Report, closing.Token) : null;
                            closing.Token.ThrowIfCancellationRequested();
                            ThumbnailState.Apply(install, bridge);
                        }
                        finally { gate.ReleaseMutex(); }
                    }
                });
                status.Text = install ? "Enabled. Open a video folder in an Explorer view with large icons."
                    : "Previous handlers restored. The downloaded engine remains available for reactivation.";
            }
            catch (Exception e)
            {
                if (!closing.IsCancellationRequested) MessageBox.Show(this, e.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Error);
                status.Text = "Setup did not finish.";
            }
            finally
            {
                busy = false;
                RefreshButtons();
                if (closing.IsCancellationRequested) Close();
            }
        }
        [STAThread]
        static void Main()
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            ushort processMachine, nativeMachine;
            if (!IsWow64Process2(new IntPtr(-1),out processMachine,out nativeMachine) || nativeMachine != 0x8664) {
                MessageBox.Show("This thumbnail provider requires x64 Windows on an Intel or AMD processor.",
                    "Explorer video thumbnails",MessageBoxButtons.OK,MessageBoxIcon.Information);
                return;
            }
            Application.Run(new ThumbnailSetup());
        }
    }
}
