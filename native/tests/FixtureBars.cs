using System;
using System.Runtime.InteropServices;
using System.Text;

// Reads sparse points from the verified fixture window. No desktop images are saved.
public static class FixtureBars
{
    [ComImport, Guid("2E941141-7F97-4756-BA1D-9DECDE894A3D"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IActivationManager
    {
        [PreserveSig] int ActivateApplication([MarshalAs(UnmanagedType.LPWStr)] string id, [MarshalAs(UnmanagedType.LPWStr)] string args, uint options, out uint process);
    }
    public static string ActivateStartEntry(string id)
    {
        object manager = Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("45BA127D-10A8-46EA-8AB7-56EA9078943C")));
        try
        {
            uint process;
            int status = ((IActivationManager)manager).ActivateApplication(id, null, 0, out process);
            return String.Format("0x{0:X8}, process={1}", status, process);
        }
        finally { Marshal.FinalReleaseComObject(manager); }
    }
    [DllImport("kernel32")] static extern IntPtr OpenProcess(uint access, bool inherit, int process);
    [DllImport("kernel32")] static extern bool CloseHandle(IntPtr handle);
    [DllImport("kernel32", CharSet=CharSet.Unicode)] static extern int GetPackageFamilyName(IntPtr process, ref uint length, StringBuilder family);
    [DllImport("kernel32")] public static extern uint WTSGetActiveConsoleSessionId();
    [DllImport("user32")] static extern IntPtr GetProcessWindowStation();
    [DllImport("user32")] static extern IntPtr GetThreadDesktop(uint id);
    [DllImport("kernel32")] static extern uint GetCurrentThreadId();
    [DllImport("user32")] static extern IntPtr OpenInputDesktop(uint flags, bool inherit, uint access);
    [DllImport("user32")] static extern bool CloseDesktop(IntPtr desktop);
    [DllImport("user32", CharSet=CharSet.Unicode)] static extern bool GetUserObjectInformation(IntPtr obj, int index, StringBuilder name, int bytes, out int needed);

    static string ObjectName(IntPtr handle)
    {
        if (handle == IntPtr.Zero) return "unavailable";
        var name = new StringBuilder(256);
        int needed;
        return GetUserObjectInformation(handle, 2, name, 512, out needed) ? name.ToString() : "unavailable";
    }

    public static string Desktop()
    {
        var input = OpenInputDesktop(0, false, 1);
        try
        {
            return ObjectName(GetProcessWindowStation()) + "/" + ObjectName(GetThreadDesktop(GetCurrentThreadId()))
                + ", input=" + ObjectName(input);
        }
        finally { if (input != IntPtr.Zero) CloseDesktop(input); }
    }

    public static string PackageFamily(int pid)
    {
        var handle = OpenProcess(0x1000, false, pid);
        if (handle == IntPtr.Zero) return null;
        try
        {
            uint length = 256;
            var family = new StringBuilder((int)length);
            return GetPackageFamilyName(handle, ref length, family) == 0 ? family.ToString() : null;
        }
        finally { CloseHandle(handle); }
    }
    [StructLayout(LayoutKind.Sequential)]
    struct Point { public int X, Y; }
    [DllImport("user32")] static extern IntPtr GetDC(IntPtr window);
    [DllImport("user32")] static extern int ReleaseDC(IntPtr window, IntPtr dc);
    [DllImport("user32")] static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("gdi32")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32")] static extern bool DeleteDC(IntPtr dc);
    [DllImport("gdi32")] static extern IntPtr SelectObject(IntPtr dc, IntPtr bitmap);
    [DllImport("gdi32")] static extern bool DeleteObject(IntPtr obj);
    [DllImport("gdi32")] static extern IntPtr CreateDIBSection(IntPtr dc, ref BitmapInfo info, int usage, out IntPtr pixels, IntPtr section, int offset);
    [DllImport("gdi32")] static extern bool BitBlt(IntPtr to, int x, int y, int w, int h, IntPtr from, int sx, int sy, uint op);
    [DllImport("gdi32")] static extern bool GdiFlush();
    [StructLayout(LayoutKind.Sequential)]
    struct BitmapInfo
    {
        public int Size, Width, Height;
        public short Planes, Bits;
        public int Compression, Bytes, XResolution, YResolution, Colors, Important;
        public int Entry;
    }
    [DllImport("user32")] public static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32")] public static extern bool SetProcessDPIAware();

    static int Color(uint color)
    {
        int b = (int)(color & 255), g = (int)((color >> 8) & 255), r = (int)((color >> 16) & 255);
        if (r > 155 && g < 75 && b > 155) return 1; // magenta
        if (r < 75 && g < 75 && b > 155) return 2; // blue
        if (r > 155 && g > 155 && b < 85) return 3; // yellow
        if (r < 95 && g > 145 && b < 85) return 4; // lime
        if (r > 155 && g < 75 && b < 75) return 5; // red
        return 0;
    }

    public static int Pattern(double left, double top, double width, double height, int app, int host)
    {
        var dc = GetDC(IntPtr.Zero);
        if (dc == IntPtr.Zero) return 0;
        var memory = CreateCompatibleDC(dc);
        int pixelsWide = Math.Max(1, (int)Math.Ceiling(width));
        var info = new BitmapInfo { Size = 40, Width = pixelsWide, Height = -1, Bits = 32, Planes = 1 };
        IntPtr pixels;
        var row = CreateDIBSection(dc, ref info, 0, out pixels, IntPtr.Zero, 0);
        var original = memory == IntPtr.Zero || row == IntPtr.Zero ? IntPtr.Zero : SelectObject(memory, row);
        try
        {
            if (original == IntPtr.Zero || pixels == IntPtr.Zero) return 0;
            foreach (int yPercent in new[] {45, 55, 35, 65})
            {
                int y = (int)(top + height * yPercent / 100);
                if (!BitBlt(memory, 0, 0, pixelsWide, 1, dc, (int)left, y, 0x00CC0020)) continue;
                GdiFlush();
                int previous = 0, run = 0, direction = 0, matched = 0;
                for (int xPercent = 2; xPercent < 99; ++xPercent)
                {
                    int x = Math.Min(pixelsWide - 1, (int)(width * xPercent / 100));
                    var p = new Point { X = (int)left + x, Y = y };
                    uint owner;
                    GetWindowThreadProcessId(WindowFromPoint(p), out owner);
                    if (owner != app && owner != host) { matched = direction = previous = run = 0; continue; }
                    int color = Color(unchecked((uint)Marshal.ReadInt32(pixels, 4 * x)));
                    run = color == previous ? run + 1 : 1;
                    previous = color;
                    if (run != 3 || color == 0) continue;
                    if (direction != 0 && color == (direction == 1 ? matched + 1 : 5 - matched)) ++matched;
                    else { direction = color == 1 ? 1 : color == 5 ? -1 : 0; matched = direction == 0 ? 0 : 1; }
                    if (matched == 5) return direction;
                }
            }
            return 0;
        }
        finally
        {
            if (original != IntPtr.Zero) SelectObject(memory, original);
            if (row != IntPtr.Zero) DeleteObject(row);
            if (memory != IntPtr.Zero) DeleteDC(memory);
            ReleaseDC(IntPtr.Zero, dc);
        }
    }
}
