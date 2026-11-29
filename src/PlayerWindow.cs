using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Threading;
using System.Windows.Forms;

namespace BetterHevc
{
    internal sealed class PlayerWindow : Form
    {
        const string AppName = "Better HEVC";
        const string VideoFilter = "Video files|*.mov;*.mp4;*.m4v;*.mkv;*.hevc;*.h265;*.265;*.ts;*.mts;*.m2ts;*.avi;*.webm;*.3gp|All files|*.*";
        readonly Probe probe;
        readonly string[] launchFiles;
        readonly List<string> files = new List<string>();
        readonly Panel video = new Panel(), welcome = new Panel();
        readonly TableLayoutPanel footer = new TableLayoutPanel();
        readonly TrackBar seek = new TrackBar();
        readonly Label headline = new Label(), description = new Label(), time = new Label(), status = new Label();
        readonly MenuStrip menu = new MenuStrip();
        readonly Button primary, pause, mute, previous, next;
        readonly ToolStripMenuItem softMenu;
        readonly ToolStripMenuItem offlineMenu;
        readonly System.Windows.Forms.Timer tick = new System.Windows.Forms.Timer();
        readonly Stopwatch sincePlay = new Stopwatch();
        readonly CancellationTokenSource shutdown = new CancellationTokenSource();
        Engine engine;
        string runtime, dimensions = "";
        int index = -1, displayed, lost, decoded, decodedAudio;
        bool soft, muted, dragging, full, terminal, installing, resumePaused, pauseRequested, recovery;
        bool SoftwareMode { get { return soft || recovery; } }
        long resumeAt, latestTime, latestDuration;
        Rectangle savedBounds;
        FormWindowState savedState;

        public PlayerWindow(string[] initial, Probe probe)
        {
            launchFiles = initial; this.probe = probe;
            soft = probe != null && probe.Software; muted = probe != null;
            Text = AppName; Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); StartPosition = FormStartPosition.CenterScreen;
            Font = new Font("Segoe UI", 10); AutoScaleMode = AutoScaleMode.Dpi;
            ClientSize = new Size(880, 536); MinimumSize = new Size(600, 400);
            AllowDrop = true;
            var fileMenu = new ToolStripMenuItem("&File");
            ((ToolStripMenuItem)fileMenu.DropDownItems.Add("Open videos…", null, (s,e) => Choose())).ShortcutKeyDisplayString = "Ctrl+O";
            var sendTo = new ToolStripMenuItem();
            fileMenu.DropDownOpening += (s,e) => sendTo.Text = File.Exists(ExplorerLink.Shortcut) ?
                "Remove Explorer’s Send to shortcut" : "Add to Explorer’s Send to menu";
            sendTo.Click += (s,e) =>
            {
                try { ExplorerLink.Change(ExplorerLink.Shortcut, Application.ExecutablePath, !File.Exists(ExplorerLink.Shortcut)); }
                catch (Exception ex) { MessageBox.Show(this,ex.Message,AppName); }
            };
            fileMenu.DropDownItems.Add(sendTo);
            offlineMenu = new ToolStripMenuItem("Prepare engine for offline use…",null,(s,e) => DownloadEngine(true));
            fileMenu.DropDownItems.Add(offlineMenu);
            fileMenu.DropDownItems.Add("Close player", null, (s,e) => Close());
            var playback = new ToolStripMenuItem("&Playback");
            softMenu = new ToolStripMenuItem("Use software decoding", null, (s,e) => ChangeMode());
            playback.DropDownItems.Add(softMenu);
            ((ToolStripMenuItem)playback.DropDownItems.Add("Full screen", null, (s,e) => FullScreen())).ShortcutKeyDisplayString = "F11";
            playback.DropDownItems.Add("Playback details", null, (s,e) => Details());
            menu.Items.AddRange(new ToolStripItem[] { fileMenu, playback }); MainMenuStrip = menu;

            video.Dock = DockStyle.Fill; video.BackColor = Color.Black;
            welcome.Dock = DockStyle.Fill; welcome.BackColor = Color.FromArgb(21,30,36);
            var intro = new TableLayoutPanel { AutoSize=true, ColumnCount=1, RowCount=3, BackColor=Color.Transparent };
            headline.Text = "Open a video"; headline.AutoSize = true; headline.ForeColor = Color.White;
            headline.Font = new Font("Segoe UI", 26, FontStyle.Regular);
            description.Text = "Drop phone videos here, or choose them from a folder.";
            description.ForeColor = Color.FromArgb(203,219,221); description.AutoSize = true;
            description.Margin = new Padding(5,6,3,18); description.MaximumSize = new Size(500,0);
            primary = MakeButton("Choose videos…", (s,e) => Primary()); primary.AutoSize = true;
            intro.Controls.Add(headline); intro.Controls.Add(description); intro.Controls.Add(primary); welcome.Controls.Add(intro);
            EventHandler center = (s,e) => intro.Location = new Point(Math.Max(12,(welcome.ClientSize.Width-intro.Width)/2),
                Math.Max(8,(welcome.ClientSize.Height-intro.Height)/2));
            welcome.Resize += center; intro.SizeChanged += center;
            video.Controls.Add(welcome);

            footer.Dock = DockStyle.Bottom; footer.Height = 90; footer.Padding = new Padding(10,2,10,4);
            footer.ColumnCount = 2; footer.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,100));
            footer.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            footer.RowCount = 2; footer.RowStyles.Add(new RowStyle(SizeType.Percent,44)); footer.RowStyles.Add(new RowStyle(SizeType.Percent,56));
            seek.AccessibleName = "Playback position"; seek.Maximum = 10000; seek.TickStyle = TickStyle.None;
            seek.AutoSize = false; seek.Dock = DockStyle.Fill; seek.Enabled = false;
            seek.MouseDown += (s,e) => dragging = true;
            seek.MouseUp += (s,e) => { if (dragging) SeekBar(); dragging = false; };
            seek.Scroll += (s,e) => { if (!dragging && Control.MouseButtons == MouseButtons.None) SeekBar(); };
            time.Text = "0:00 / 0:00"; time.Anchor = AnchorStyles.Right; time.AutoSize = true;
            var commands = new FlowLayoutPanel { Dock=DockStyle.Fill, WrapContents=false };
            previous = MakeButton("Previous", (s,e) => MoveTrack(-1));
            pause = MakeButton("Play", (s,e) => TogglePause());
            next = MakeButton("Next", (s,e) => MoveTrack(1));
            mute = MakeButton("Mute", (s,e) => ToggleMute());
            commands.Controls.AddRange(new Control[] {previous,pause,next,mute});
            status.AutoSize = true; status.Anchor = AnchorStyles.Right;
            footer.Controls.Add(seek,0,0); footer.Controls.Add(time,1,0);
            footer.Controls.Add(commands,0,1); footer.Controls.Add(status,1,1);
            Controls.Add(video); Controls.Add(footer); Controls.Add(menu);
            video.DoubleClick += (s,e) => FullScreen();
            DragEnter += (s,e) => { if (!installing && e.Data.GetDataPresent(DataFormats.FileDrop)) e.Effect = DragDropEffects.Copy; };
            DragDrop += (s,e) => ReplaceFiles((string[])e.Data.GetData(DataFormats.FileDrop));
            tick.Interval = probe == null ? 250 : 50; tick.Tick += (s,e) => UpdatePlayback();
            Shown += (s,e) => Initialize();
            FormClosing += (s,e) => { shutdown.Cancel(); tick.Stop(); };
        }

        static Button MakeButton(string label, EventHandler handler)
        {
            var button = new Button { Text=label, AutoSize=true, AutoSizeMode=AutoSizeMode.GrowAndShrink,
                Padding=new Padding(8,2,8,2), UseVisualStyleBackColor=true };
            button.Click += handler; return button;
        }
        void Initialize()
        {
            if (probe != null) probe.FormReady = Program.Clock.ElapsedMilliseconds;
            runtime = Program.PrivateEngineOnly ? RuntimeSetup.FindPrivate() : RuntimeSetup.Find();
            if (probe != null) probe.Discovered = Program.Clock.ElapsedMilliseconds;
            if (runtime == null && probe != null) { EndProbe(false,"runtime-missing"); return; }
            ShowWelcome();
            if (launchFiles.Length > 0) ReplaceFiles(launchFiles);
        }
        void ShowWelcome()
        {
            welcome.Visible = true;
            headline.Text = runtime == null ? "Set up playback" : "Open a video";
            description.Text = runtime == null ? "Download VideoLAN’s verified 83 MB playback engine into this player’s folder."
                : "Drop phone videos here, or choose them from a folder.";
            primary.Text = runtime == null ? "Download engine" : "Choose videos…";
            status.Text = runtime == null ? "Setup required" : "Ready"; ControlsState();
        }
        void Primary()
        {
            if (runtime != null) Choose(); else DownloadEngine(false);
        }
        async void DownloadEngine(bool offlineCopy)
        {
            if (installing) return;
            installing = true; primary.Enabled = offlineMenu.Enabled = false;
            try
            {
                var token = shutdown.Token;
                var local = await RuntimeSetup.DownloadAsync(new Progress<int>(n =>
                {
                    if (IsDisposed) return;
                    string text = n >= 100 ? "Preparing engine…" : "Preparing engine " + n + "%";
                    offlineMenu.Text = text;
                    if (!tick.Enabled) status.Text = text;
                }), token);
                if (token.IsCancellationRequested || IsDisposed) return;
                bool neededRuntime = runtime == null;
                if (neededRuntime) runtime = local;
                if (neededRuntime && index >= 0) StartTrack(0,false);
                else if (index < 0) ShowWelcome();
                if (offlineCopy) MessageBox.Show(this,"The offline engine is ready. Copy BetterHevc.exe and the runtime folder together to another Windows 11 x64 PC.",AppName);
            }
            catch (OperationCanceledException) { }
            catch (Exception error)
            {
                if (!IsDisposed && offlineCopy) MessageBox.Show(this,error.Message,"Couldn’t prepare engine");
                else if (!IsDisposed) { description.Text = error.Message; status.Text = "Setup interrupted"; primary.Text = "Retry download"; }
            }
            finally
            {
                installing = false;
                if (!IsDisposed) { primary.Enabled = offlineMenu.Enabled = true; offlineMenu.Text = "Prepare engine for offline use…"; }
            }
        }
        void Choose()
        {
            if (installing) return;
            using (var dialog = new OpenFileDialog { Multiselect=true, Filter=VideoFilter, Title="Open videos", RestoreDirectory=true })
                if (dialog.ShowDialog(this) == DialogResult.OK) ReplaceFiles(dialog.FileNames);
        }
        void ReplaceFiles(string[] paths)
        {
            var found = new List<string>();
            foreach (string value in paths ?? new string[0])
                if (File.Exists(value)) found.Add(Path.GetFullPath(value));
            if (found.Count == 0)
            {
                if (probe != null) EndProbe(false,"file-missing");
                else MessageBox.Show(this,"Choose an existing video file.", AppName);
                return;
            }
            files.Clear(); files.AddRange(found); index = 0; recovery = false;
            if (runtime == null) { ShowWelcome(); return; }
            StartTrack(0,false);
        }
        void StartTrack(long position, bool paused)
        {
            tick.Stop(); softMenu.Checked = SoftwareMode; terminal = false;
            displayed = lost = decoded = decodedAudio = 0; latestTime = latestDuration = 0; dimensions = "";
            resumeAt = position; resumePaused = paused; pauseRequested = false; dragging = false;
            try
            {
                if (engine == null)
                {
                    Native.Load(runtime); Program.EngineVersion = Native.Version;
                    if (probe != null) probe.LibraryReady = Program.Clock.ElapsedMilliseconds;
                    engine = new Engine(video.Handle, probe != null);
                    if (probe != null) probe.EngineReady = Program.Clock.ElapsedMilliseconds;
                }
                welcome.Visible = false; Text = Path.GetFileName(files[index]) + "  ·  " + AppName;
                sincePlay.Restart(); engine.Play(files[index], SoftwareMode, position);
                if (probe != null) probe.PlayRequest = Program.Clock.ElapsedMilliseconds;
                tick.Start(); ControlsState();
                status.Text = "Opening…";
            }
            catch (Exception ex) { Fail("open-error", ex.Message); }
        }
        void ReleaseEngine() { if (engine != null) { engine.Dispose(); engine = null; } }
        void MoveTrack(int delta)
        {
            if (index + delta < 0 || index + delta >= files.Count || runtime == null) return;
            index += delta; recovery = false; StartTrack(0,false);
        }
        void ControlsState()
        {
            bool active = index >= 0 && engine != null;
            pause.Enabled = active; mute.Enabled = active; previous.Enabled = runtime != null && index > 0; next.Enabled = runtime != null && index+1 < files.Count;
            softMenu.Checked = SoftwareMode; mute.Text = muted ? "Unmute" : "Mute";
            if (!active) seek.Enabled = false;
        }
        void TogglePause()
        {
            if (engine == null) return;
            if (terminal) { StartTrack(0,false); return; }
            engine.Pause(engine.State != PlaybackState.Paused);
        }
        void ToggleMute() { muted = !muted; if (engine != null) engine.Mute(muted); ControlsState(); }
        void ChangeMode()
        {
            soft = !SoftwareMode; recovery = false; softMenu.Checked = soft;
            if (index >= 0 && runtime != null) StartTrack(terminal ? 0 : latestTime, engine != null && engine.State == PlaybackState.Paused);
        }
        void SeekBar() { if (engine != null && !terminal && latestDuration > 0) engine.Seek(latestDuration * seek.Value / seek.Maximum); }
        void UpdatePlayback()
        {
            var state = engine.State; var stats = engine.Stats;
            displayed = Math.Max(displayed,stats.Displayed); lost = Math.Max(lost,stats.Lost);
            decoded = Math.Max(decoded,stats.DecodedVideo); decodedAudio = Math.Max(decodedAudio,stats.DecodedAudio);
            var t = engine.Time; if (t >= 0) latestTime = t;
            var d = engine.Duration; if (d > 0) latestDuration = d;
            if (dimensions.Length == 0) dimensions = engine.Dimensions;
            if (probe != null)
            {
                if (displayed > 0 && probe.First < 0) probe.First = Program.Clock.ElapsedMilliseconds;
                probe.Displayed = displayed; probe.Lost = lost; probe.Decoded = decoded; probe.DecodedAudio = decodedAudio;
                probe.MediaTime = latestTime; probe.Duration = latestDuration; probe.Dimensions = dimensions;
            }
            if (state == PlaybackState.Error) { Fail("decoder-error","VLC could not decode this file."); return; }
            if (state == PlaybackState.Ended)
            {
                if (displayed == 0) { Fail("no-video-frames","The engine reported no displayed video frames."); return; }
                if (probe != null) { EndProbe(true,"end-of-file"); return; }
                if (index+1 < files.Count) { MoveTrack(1); return; }
                terminal = true; tick.Stop(); seek.Enabled = false; seek.Value = seek.Maximum;
                pause.Text = "Replay"; status.Text = "Finished"; time.Text = Stamp(latestDuration) + " / " + Stamp(latestDuration); return;
            }
            if (state != PlaybackState.Paused && displayed == 0 && sincePlay.Elapsed.TotalSeconds > 12)
            { Fail("no-video-frames","No video frame was reported within 12 seconds."); return; }
            if (probe != null && sincePlay.Elapsed.TotalSeconds > 20) { EndProbe(false,"playback-timeout"); return; }
            if (probe != null && latestTime >= 6000 && displayed > 0) { EndProbe(true,"sample-complete"); return; }
            if (resumePaused)
            {
                // libVLC can echo a requested time before displaying the first
                // picture. Wait for an actual pause before positioning the still.
                if (!pauseRequested && state == PlaybackState.Playing && displayed > 0)
                {
                    engine.Pause(true);
                    pauseRequested = true;
                }
                else if (state == PlaybackState.Paused)
                {
                    if (resumeAt > 0) engine.Seek(resumeAt);
                    resumePaused = false;
                }
            }
            if (probe != null) return;
            bool actualMute = engine.IsMuted;
            if (actualMute != muted) { muted = actualMute; mute.Text = muted ? "Unmute" : "Mute"; }
            seek.Enabled = latestDuration > 0 && engine.Seekable;
            if (!dragging && latestDuration > 0) seek.Value = (int)Math.Min(seek.Maximum,latestTime * seek.Maximum / latestDuration);
            time.Text = Stamp(latestTime) + " / " + Stamp(latestDuration);
            pause.Text = state == PlaybackState.Paused ? "Play" : "Pause";
            status.Text = (files.Count > 1 ? (index+1) + "/" + files.Count + "   " : "") +
                (recovery ? "Software recovery" : soft ? "Software" : "Auto") + (dimensions.Length > 0 ? "   " + dimensions : "");
        }
        void Fail(string reason,string message)
        {
            tick.Stop();
            if (probe != null) { EndProbe(false,reason); return; }
            if (!SoftwareMode && engine != null)
            {
                recovery = true; StartTrack(latestTime,false); return;
            }
            terminal = true; ReleaseEngine(); ControlsState(); welcome.Visible = true;
            headline.Text = "Couldn’t play this video"; description.Text = message;
            primary.Text = "Choose another video…"; status.Text = "Playback stopped";
        }
        static string Stamp(long ms) { return TimeSpan.FromMilliseconds(Math.Max(0,ms)).ToString(ms >= 3600000 ? @"h\:mm\:ss" : @"m\:ss"); }
        void Details()
        {
            MessageBox.Show(this, "Engine   " + (Program.EngineVersion.Length > 0 ? Program.EngineVersion : "Idle") +
                "\nDecode preference   " + (SoftwareMode ? "Software" : "Automatic") +
                (recovery ? " (recovery)" : "") + "\nVideo output   " + dimensions +
                "\nDecoded frames   " + decoded + "\nDisplayed frames   " + displayed + "\nLost frames   " + lost +
                "\nDecoded audio blocks   " + decodedAudio, "Playback details", MessageBoxButtons.OK, MessageBoxIcon.Information);
        }
        void FullScreen()
        {
            if (full)
            {
                FormBorderStyle = FormBorderStyle.Sizable; Bounds = savedBounds; WindowState = savedState;
                menu.Visible = true; footer.Visible = true;
            }
            else
            {
                var screen = Screen.FromControl(this).Bounds; savedState = WindowState;
                savedBounds = WindowState == FormWindowState.Normal ? Bounds : RestoreBounds;
                WindowState = FormWindowState.Normal; menu.Visible = false; footer.Visible = false;
                FormBorderStyle = FormBorderStyle.None; Bounds = screen;
            }
            full = !full;
        }
        protected override bool ProcessCmdKey(ref Message msg, Keys key)
        {
            switch (key)
            {
                case Keys.Control | Keys.O: Choose(); return true;
                case Keys.Space: if (engine == null) break; TogglePause(); return true;
                case Keys.M: ToggleMute(); return true;
                case Keys.F11: FullScreen(); return true;
                case Keys.Escape: if (!full) break; FullScreen(); return true;
                case Keys.Left: case Keys.Right:
                    if (engine == null || terminal || !engine.Seekable) break;
                    long target = Math.Max(0,latestTime + (key == Keys.Left ? -5000 : 5000));
                    latestTime = latestDuration > 0 ? Math.Min(latestDuration,target) : target;
                    engine.Seek(latestTime); return true;
            }
            return base.ProcessCmdKey(ref msg,key);
        }
        void EndProbe(bool success, string reason)
        {
            tick.Stop();
            probe.Finish(success,reason);
            Close();
        }
        protected override void Dispose(bool disposing)
        {
            if (disposing) { tick.Dispose(); ReleaseEngine(); shutdown.Dispose(); }
            base.Dispose(disposing);
        }
    }

}
