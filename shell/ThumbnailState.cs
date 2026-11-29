using Microsoft.Win32;
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;

namespace BetterHevc.Shell
{
    // HKCU's Classes view overlays machine handlers. Removing an overlay exposes
    // the current machine registration, including any later Windows update.
    internal sealed class ThumbnailState
    {
        internal const string ClassId = "{8119A163-FC83-4D02-B110-8CCCE6ABAFD5}";
        const string Handler = "{E357FCCD-A995-4576-B01F-234630154E96}";
        const string Server = @"CLSID\" + ClassId + @"\InprocServer32";
        const string StatePath = @"Software\BetterHEVC\ExplorerThumbnails";
        internal static readonly string[] PhoneTypes = { ".mov", ".mp4", ".m4v", ".hevc", ".h265" };
        [DllImport("shell32.dll")]
        static extern void SHChangeNotify(int change, uint flags, IntPtr item1, IntPtr item2);
        readonly RegistryKey classes;
        readonly RegistryKey state;

        internal ThumbnailState(RegistryKey classesKey, RegistryKey stateKey)
        {
            classes = classesKey;
            state = stateKey;
        }
        static string Shell(string ext) { return ext + @"\ShellEx"; }
        static string Slot(string ext) { return Shell(ext) + @"\" + Handler; }
        static bool Same(string a, string b) { return String.Equals(a, b, StringComparison.OrdinalIgnoreCase); }
        static string Text(RegistryKey key, string name)
        {
            return key == null ? null : key.GetValue(name, null, RegistryValueOptions.DoNotExpandEnvironmentNames) as string;
        }
        internal static bool HasRegistration()
        {
            using (var stateKey = Registry.CurrentUser.OpenSubKey(StatePath))
                return stateKey != null && stateKey.GetValueNames().Length != 0;
        }
        internal static void Apply(bool enable, string bridge)
        {
            using (var classesKey = Registry.CurrentUser.CreateSubKey(@"Software\Classes"))
            using (var stateKey = Registry.CurrentUser.CreateSubKey(StatePath))
            {
                var data = new ThumbnailState(classesKey, stateKey);
                try
                {
                    if (enable) data.Enable(PhoneTypes, bridge);
                    else data.Remove(PhoneTypes);
                }
                finally { SHChangeNotify(0x08000000, 0, IntPtr.Zero, IntPtr.Zero); }
            }
        }
        string[] Backup(string ext)
        {
            int missing = 0;
            foreach (var path in new[] { ext, Shell(ext), Slot(ext) })
                using (var key = classes.OpenSubKey(path)) if (key == null) ++missing;
            using (var slot = classes.OpenSubKey(Slot(ext)))
            {
                object value = slot == null ? null : slot.GetValue("", null, RegistryValueOptions.DoNotExpandEnvironmentNames);
                if (value != null && !(value is string)) throw new IOException("Unexpected thumbnail registration for " + ext);
                return new[] { missing.ToString(CultureInfo.InvariantCulture),
                    value == null ? "none" : slot.GetValueKind("").ToString(), "v" + ((string)value ?? "") };
            }
        }
        static bool MatchesBackup(string[] current, string[] saved)
        {
            return current[1] == saved[1] && Same(current[2], saved[2]);
        }
        void DropIfEmpty(string path)
        {
            using (var key = classes.OpenSubKey(path))
                if (key == null || key.ValueCount != 0 || key.SubKeyCount != 0) return;
            classes.DeleteSubKey(path, false);
        }
        internal void Enable(string[] types, string bridge)
        {
            var newJournals = new List<string>();
            var ownedServer = Text(state, "Bridge");
            using (var current = classes.OpenSubKey(Server))
                if (current != null && !Same(Text(current, ""), ownedServer) && !Same(Text(current, ""), Text(state, "PreviousBridge")))
                    throw new IOException("The thumbnail class already has a different registration.");
            using (var current = classes.OpenSubKey(@"CLSID\" + ClassId))
                if (current != null && ownedServer == null)
                    throw new IOException("The thumbnail class is already registered by another setup.");
            if (ownedServer != null && !Same(ownedServer, bridge))
            {
                // Mark the new server before changing its path. A retry can recognize either value.
                state.SetValue("PreviousBridge", ownedServer);
            }
            state.SetValue("Bridge", bridge);
            try
            {
                using (var server = classes.CreateSubKey(Server))
                {
                    server.SetValue("", bridge);
                    server.SetValue("ThreadingModel", "Apartment");
                }
                state.DeleteValue("PreviousBridge", false);
                foreach (var ext in types)
                {
                    var current = Backup(ext);
                    var saved = state.GetValue(ext) as string[];
                    if (saved == null)
                    {
                        // A single value records the old data before the shell mapping changes.
                        state.SetValue(ext, current, RegistryValueKind.MultiString);
                        newJournals.Add(ext);
                    }
                    else if (Same(current[2], "v" + ClassId)) continue;
                    else if (saved.Length != 3 || !MatchesBackup(current, saved))
                        throw new IOException("Another application changed thumbnails for " + ext + ". Restore previous handlers before enabling again.");
                    using (var slot = classes.CreateSubKey(Slot(ext))) slot.SetValue("", ClassId);
                }
            }
            catch
            {
                Remove(newJournals.ToArray());
                throw;
            }
        }
        internal void Remove(string[] types)
        {
            foreach (var ext in types)
            {
                var saved = state.GetValue(ext) as string[];
                if (saved == null) continue;
                int missing;
                if (saved.Length != 3 || !saved[2].StartsWith("v", StringComparison.Ordinal) ||
                    !Int32.TryParse(saved[0], out missing) || missing < 0 || missing > 3)
                    throw new InvalidDataException("Cannot read the saved thumbnail settings for " + ext);
                using (var slot = classes.OpenSubKey(Slot(ext), true))
                {
                    if (Same(Text(slot, ""), ClassId))
                    {
                        if (saved[1] == "none") slot.DeleteValue("", false);
                        else if (saved[1] == "String" || saved[1] == "ExpandString")
                            slot.SetValue("", saved[2].Substring(1), (RegistryValueKind)Enum.Parse(typeof(RegistryValueKind), saved[1]));
                        else throw new InvalidDataException("Unexpected saved handler type.");
                    }
                }
                if (missing >= 1) DropIfEmpty(Slot(ext));
                if (missing >= 2) DropIfEmpty(Shell(ext));
                if (missing >= 3) DropIfEmpty(ext);
                state.DeleteValue(ext, false);
            }
            foreach (var name in state.GetValueNames()) if (name.StartsWith(".", StringComparison.Ordinal)) return;
            var expected = Text(state, "Bridge");
            var previous = Text(state, "PreviousBridge");
            using (var server = classes.OpenSubKey(Server, true))
            {
                var current = Text(server, "");
                if (server != null && current != null && (Same(current, expected) || Same(current, previous)))
                {
                    server.DeleteValue("", false);
                    if (Same(Text(server, "ThreadingModel"), "Apartment")) server.DeleteValue("ThreadingModel", false);
                }
            }
            if (expected != null)
            {
                DropIfEmpty(Server);
                DropIfEmpty(@"CLSID\" + ClassId);
            }
            state.DeleteValue("Bridge", false);
            state.DeleteValue("PreviousBridge", false);
        }
    }
}
