using System;
using System.IO;
using System.Runtime.InteropServices;

namespace BetterHevc
{
    internal static class ExplorerLink
    {
        const string Tag = "Open local videos with Better HEVC";
        internal static string Shortcut
        {
            get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.SendTo), "Better HEVC.lnk"); }
        }

        // Only the signed-in user's optional Send to shortcut is managed here.
        internal static void Change(string path, string executable, bool add)
        {
            var shell = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell", true));
            dynamic shortcut = null;
            string temp = null;
            try
            {
                if (File.Exists(path))
                {
                    shortcut = ((dynamic)shell).CreateShortcut(path);
                    if ((string)shortcut.Description != Tag ||
                        !String.Equals((string)shortcut.TargetPath, executable, StringComparison.OrdinalIgnoreCase) ||
                        (string)shortcut.Arguments != "")
                        throw new IOException("Another shortcut uses this name in Send to. Open the SendTo folder to review it.");
                    if (!add) File.Delete(path);
                    return;
                }
                if (!add) return;
                temp = Path.Combine(Path.GetDirectoryName(path), Guid.NewGuid().ToString("N") + ".lnk");
                shortcut = ((dynamic)shell).CreateShortcut(temp);
                shortcut.TargetPath = executable;
                shortcut.Description = Tag;
                shortcut.WorkingDirectory = Path.GetDirectoryName(executable);
                shortcut.Save();
                File.Move(temp,path);
            }
            finally
            {
                if (shortcut != null) Marshal.FinalReleaseComObject((object)shortcut);
                Marshal.FinalReleaseComObject(shell);
                if (temp != null && File.Exists(temp)) File.Delete(temp);
            }
        }
    }
}
