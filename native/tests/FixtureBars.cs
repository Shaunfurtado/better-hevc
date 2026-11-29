using System;
using System.Runtime.InteropServices;

// Reads sparse points from the verified fixture window. No desktop images are saved.
public static class FixtureBars
{
    [StructLayout(LayoutKind.Sequential)]
    struct Point { public int X, Y; }
    [DllImport("user32")] static extern IntPtr GetDC(IntPtr window);
    [DllImport("user32")] static extern int ReleaseDC(IntPtr window, IntPtr dc);
    [DllImport("user32")] static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("gdi32")] static extern uint GetPixel(IntPtr dc, int x, int y);
    [DllImport("user32")] public static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32")] public static extern bool SetProcessDPIAware();

    static int Color(uint color)
    {
        int r = (int)(color & 255), g = (int)((color >> 8) & 255), b = (int)((color >> 16) & 255);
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
        try
        {
            foreach (int yPercent in new[] {45, 55, 35, 65})
            {
                int previous = 0, run = 0, direction = 0, matched = 0;
                for (int xPercent = 2; xPercent < 99; ++xPercent)
                {
                    var p = new Point { X = (int)(left + width * xPercent / 100), Y = (int)(top + height * yPercent / 100) };
                    uint owner;
                    GetWindowThreadProcessId(WindowFromPoint(p), out owner);
                    if (owner != app && owner != host) { matched = direction = previous = run = 0; continue; }
                    int color = Color(GetPixel(dc, p.X, p.Y));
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
        finally { ReleaseDC(IntPtr.Zero, dc); }
    }
}
