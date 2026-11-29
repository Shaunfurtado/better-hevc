using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows.Forms;

namespace BetterHevc.WindowsSupport
{
    internal sealed class Report
    {
        public bool hevc { get; set; }
        public int hevcProfile { get; set; }
        public bool thumbnail { get; set; }
        public bool decoded { get; set; }
        public int thumbnailWidth { get; set; }
        public int thumbnailHeight { get; set; }
        public int frameWidth { get; set; }
        public int frameHeight { get; set; }
        public string pixelFormat { get; set; }
        public string thumbnailStatus { get; set; }
        public string decodeStatus { get; set; }
        public string thumbnailHresult { get; set; }
        public string decodeHresult { get; set; }
        public bool registered { get; set; }
        public bool launched { get; set; }
        public string hresult { get; set; }
    }

    internal sealed class Window : Form
    {
        readonly Label file = new Label(), thumbnail = new Label(), decoder = new Label(), message = new Label();
        readonly Button choose, recheck, photos, player, register, store;
        readonly CancellationTokenSource closing = new CancellationTokenSource();
        readonly string directory = AppDomain.CurrentDomain.BaseDirectory;
        string selected;
        bool busy;
        bool offerOem;

        static Button Action(string text, EventHandler click)
        {
            var button = new Button { Text = text, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink,
                Padding = new Padding(9, 3, 9, 3), UseVisualStyleBackColor = true, Margin = new Padding(0, 2, 8, 3) };
            button.Click += click;
            return button;
        }

        static FlowLayoutPanel Row(params Control[] items)
        {
            var row = new FlowLayoutPanel { AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink,
                Dock = DockStyle.Fill, Margin = new Padding(0, 3, 0, 8) };
            row.Controls.AddRange(items);
            return row;
        }

        static void AddRow(TableLayoutPanel layout, Control control)
        {
            int row = layout.RowCount++;
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.Controls.Add(control, 0, row);
        }

        public Window(string input)
        {
            Text = "Better HEVC • Windows support";
            Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
            Font = new Font("Segoe UI", 10);
            AutoScaleDimensions = new SizeF(96, 96);
            AutoScaleMode = AutoScaleMode.Dpi;
            StartPosition = FormStartPosition.CenterScreen;
            ClientSize = new Size(660, 456);
            MinimumSize = new Size(560, 430);
            AutoScroll = true;

            var layout = new TableLayoutPanel { Dock = DockStyle.Top, AutoSize = true, ColumnCount = 1,
                Padding = new Padding(22, 16, 22, 12) };
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            var title = new Label { Text = "Windows video support", AutoSize = true, Font = new Font(Font.FontFamily, 19),
                Margin = new Padding(0, 0, 0, 7) };
            AddRow(layout, title);
            file.AutoSize = true; file.MaximumSize = new Size(560, 0); file.Text = "Choose a phone video, or drop one into this window.";
            AddRow(layout, file);
            choose = Action("Choose video…", delegate { Choose(); });
            recheck = Action("Check again", async delegate { await Check(); });
            AddRow(layout, Row(choose, recheck));
            thumbnail.AutoSize = decoder.AutoSize = true;
            thumbnail.Margin = decoder.Margin = new Padding(0, 4, 0, 4);
            thumbnail.Text = "Explorer thumbnail    Waiting for a file";
            decoder.Text = "Windows HEVC decoder    Waiting for a file";
            AddRow(layout, thumbnail); AddRow(layout, decoder);
            photos = Action("Open in Photos", async delegate { await OpenWith("--photos"); });
            player = Action("Open in Media Player", async delegate { await OpenWith("--media-player"); });
            AddRow(layout, Row(photos, player));
            register = Action("Register device codec", async delegate { await Register(); });
            store = Action("Device codec in Store", delegate { Launch("ms-windows-store://pdp/?ProductId=9N4WGH0Z6VHQ"); });
            AddRow(layout, Row(register, store));
            var thumbnails = Action("Thumbnail setup…", delegate { Launch(Path.Combine(directory, "BetterHevcThumbnails.exe")); });
            thumbnails.Visible = File.Exists(Path.Combine(directory, "BetterHevcThumbnails.exe"));
            var desktopSetup = Path.Combine(directory, "Desktop decoder preview", "BetterHevcDesktopSetup.exe");
            var desktop = Action("Desktop decoder preview…", delegate { Launch(desktopSetup); });
            desktop.Visible = File.Exists(desktopSetup);
            var defaults = Action("Windows default apps…", delegate { Launch("ms-settings:defaultapps"); });
            AddRow(layout, Row(thumbnails, desktop, defaults));
            message.AutoSize = true; message.MaximumSize = new Size(570, 0);
            AddRow(layout, message); Controls.Add(layout);
            AllowDrop = true;
            DragEnter += delegate(object s, DragEventArgs e) {
                if (!busy && e.Data.GetDataPresent(DataFormats.FileDrop)) e.Effect = DragDropEffects.Copy;
            };
            DragDrop += async delegate(object s, DragEventArgs e) {
                string[] paths = e.Data.GetData(DataFormats.FileDrop) as string[];
                if (!busy && paths != null && paths.Length == 1) await SelectFile(paths[0]);
                else if (!busy) message.Text = "Drop one video to check its Windows support.";
            };
            FormClosing += delegate { closing.Cancel(); };
            RefreshButtons();
            if (input != null) Shown += async delegate { await SelectFile(input); };
        }

        void RefreshButtons()
        {
            choose.Enabled = !busy;
            recheck.Enabled = player.Enabled = photos.Enabled = !busy && selected != null;
            register.Visible = store.Visible = offerOem;
            register.Enabled = store.Enabled = !busy;
        }

        async void Choose()
        {
            using (var dialog = new OpenFileDialog { Title = "Choose a video", Filter = "Video files|*.mov;*.mp4;*.m4v;*.mkv;*.hevc;*.h265;*.ts;*.m2ts|All files|*.*" })
                if (dialog.ShowDialog(this) == DialogResult.OK) await SelectFile(dialog.FileName);
        }

        async Task SelectFile(string path)
        {
            try { selected = Path.GetFullPath(path); }
            catch (Exception) { message.Text = "Choose an existing local file."; return; }
            file.Text = Path.GetFileName(selected);
            offerOem = false;
            await Check();
        }

        async Task<Report> Run(string command)
        {
            busy = true; RefreshButtons();
            var token = closing.Token;
            try
            {
                return await Task.Run(delegate {
                    string helper = Path.Combine(directory, "BetterHevc.Check.exe");
                    if (!File.Exists(helper)) throw new IOException("Extract the full Windows support ZIP so BetterHevc.Check.exe is beside this app.");
                    using (var child = new Process())
                    {
                        child.StartInfo = new ProcessStartInfo(helper, command) { UseShellExecute = false,
                            CreateNoWindow = true, RedirectStandardOutput = true, WorkingDirectory = directory };
                        token.ThrowIfCancellationRequested();
                        child.Start();
                        using (token.Register(delegate {
                            try { if (!child.HasExited) child.Kill(); } catch (InvalidOperationException) { }
                        }))
                        {
                            var output = child.StandardOutput.ReadToEndAsync();
                            if (!child.WaitForExit(30000))
                            {
                                try { child.Kill(); child.WaitForExit(2000); } catch (InvalidOperationException) { }
                                throw new TimeoutException("Windows took longer than 30 seconds. You can check the file again.");
                            }
                            token.ThrowIfCancellationRequested();
                            var report = new JavaScriptSerializer().Deserialize<Report>(output.GetAwaiter().GetResult());
                            if (report == null) throw new IOException("Windows returned an incomplete response.");
                            return report;
                        }
                    }
                }, token);
            }
            catch (Exception ex)
            {
                if (!token.IsCancellationRequested) message.Text = ex.Message;
                return null;
            }
            finally
            {
                busy = false;
                if (!token.IsCancellationRequested) RefreshButtons();
            }
        }

        string QuotedPath() { return "\"" + selected + "\""; }
        async Task Check()
        {
            if (busy || selected == null) return;
            offerOem = false;
            message.Text = "Checking this file with Windows…";
            thumbnail.Text = "Explorer thumbnail    Checking…";
            decoder.Text = "Windows HEVC decoder    Checking…";
            var report = await Run(QuotedPath());
            if (closing.IsCancellationRequested) return;
            if (report == null || report.decodeStatus == null)
            {
                thumbnail.Text = "Explorer thumbnail    Check incomplete";
                decoder.Text = "Windows HEVC decoder    Check incomplete";
                return;
            }
            thumbnail.Text = "Explorer thumbnail    " + (report.thumbnail ?
                String.Format("Available ({0} × {1})", report.thumbnailWidth, report.thumbnailHeight) : "Unavailable (" + report.thumbnailHresult + ")");
            string detail = report.decoded ? String.Format("Decoded {0} × {1} {2} frame", report.frameWidth, report.frameHeight, report.pixelFormat)
                : report.decodeStatus == "not-hevc" ? "The first video track uses another codec"
                : "No decoded frame (" + report.decodeHresult + ")";
            decoder.Text = "Windows HEVC decoder    " + detail;
            bool unsupportedProfile = report.hevc && !report.decoded && report.hevcProfile > 3;
            offerOem = report.hevc && !report.decoded && !unsupportedProfile;
            message.Text = unsupportedProfile ? "The Source Reader could not decode HEVC profile " + report.hevcProfile + ". Try opening the original in Photos or Media Player. These apps can support additional formats."
                : offerOem ? "Windows could read the HEVC track. Try registering a device codec already on this PC, or check device eligibility in Microsoft Store."
                : report.thumbnailStatus == "file-unavailable" ? "Windows could not access the selected file."
                : report.decoded && !report.thumbnail ? "Windows decoded the video. Check Explorer’s thumbnail settings or open Thumbnail setup."
                : report.decoded ? "Open the original in either app to check playback."
                : report.decodeStatus == "not-hevc" ? "" : "Check that the file is complete and available on this PC.";
            RefreshButtons();
        }

        async Task OpenWith(string flag)
        {
            if (busy || selected == null) return;
            message.Text = "Opening the original video…";
            var report = await Run(flag + " " + QuotedPath());
            if (report != null && !closing.IsCancellationRequested)
                message.Text = report.launched ? "Windows accepted the open request."
                    : "Windows could not open this file in the selected app (" + report.hresult + "). Check that the app is installed and handles this file type.";
        }

        async Task Register()
        {
            if (busy || !offerOem) return;
            message.Text = "Registering the Microsoft device codec for this user…";
            var report = await Run("--register-oem");
            if (report == null || closing.IsCancellationRequested) return;
            if (report.registered) await Check();
            else message.Text = "Windows could not register the staged device codec (" + report.hresult + "). This option requires Windows 11 24H2 or later and a package already on the PC.";
        }

        void Launch(string target)
        {
            try { Process.Start(new ProcessStartInfo(target) { UseShellExecute = true }); }
            catch (Exception ex) { message.Text = ex.Message; }
        }

        [STAThread]
        static void Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            using (var window = new Window(args.Length == 1 ? args[0] : null)) Application.Run(window);
        }
    }
}
