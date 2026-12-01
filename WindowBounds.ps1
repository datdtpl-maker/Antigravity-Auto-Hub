if(-not ('HubWindowBounds' -as [type])){
    Add-Type -AssemblyName System.Xaml
    Add-Type -ReferencedAssemblies @([Windows.Window].Assembly.Location,[Windows.Interop.HwndSource].Assembly.Location,[Windows.Point].Assembly.Location,[Windows.Markup.IQueryAmbient].Assembly.Location) -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;

public static class HubWindowBounds
{
    [StructLayout(LayoutKind.Sequential)]
    public struct Point { public int X; public int Y; }

    [StructLayout(LayoutKind.Sequential)]
    public struct Rect { public int Left; public int Top; public int Right; public int Bottom; }

    [StructLayout(LayoutKind.Sequential)]
    public struct MinMaxInfo
    {
        public Point Reserved;
        public Point MaxSize;
        public Point MaxPosition;
        public Point MinTrackSize;
        public Point MaxTrackSize;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MonitorInfo
    {
        public int Size;
        public Rect Monitor;
        public Rect Work;
        public uint Flags;
    }

    [DllImport("user32.dll")]
    private static extern IntPtr MonitorFromWindow(IntPtr window, uint flags);

    [DllImport("user32.dll", CharSet = CharSet.Auto)]
    private static extern bool GetMonitorInfo(IntPtr monitor, ref MonitorInfo info);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool SetProcessDpiAwarenessContext(IntPtr value);

    [DllImport("shcore.dll")]
    private static extern int SetProcessDpiAwareness(int awareness);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);

    [DllImport("user32.dll")]
    private static extern bool IsZoomed(IntPtr hWnd);

    private static bool dpiInitialized;

    public static void EnablePerMonitorDpi()
    {
        if (dpiInitialized) return;
        dpiInitialized = true;
        try
        {
            // DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = -4
            if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return;
        }
        catch { }
        try
        {
            // PROCESS_PER_MONITOR_DPI_AWARE = 2
            SetProcessDpiAwareness(2);
        }
        catch { }
    }

    public static MinMaxInfo Constrain(MinMaxInfo limits, Rect monitor, Rect work)
    {
        limits.MaxPosition.X = work.Left - monitor.Left;
        limits.MaxPosition.Y = work.Top - monitor.Top;
        limits.MaxSize.X = work.Right - work.Left;
        limits.MaxSize.Y = work.Bottom - work.Top;
        if (limits.MaxTrackSize.X < limits.MaxSize.X) limits.MaxTrackSize.X = limits.MaxSize.X;
        if (limits.MaxTrackSize.Y < limits.MaxSize.Y) limits.MaxTrackSize.Y = limits.MaxSize.Y;
        return limits;
    }

    public static void Attach(Window window)
    {
        window.SourceInitialized += delegate
        {
            HwndSource source = HwndSource.FromHwnd(new WindowInteropHelper(window).Handle);
            source.AddHook(HandleMessage);
        };
    }

    private static IntPtr HandleMessage(IntPtr window, int message, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (message == 0x0024)
        {
            IntPtr monitor = MonitorFromWindow(window, 2);
            MonitorInfo info = new MonitorInfo();
            info.Size = Marshal.SizeOf(typeof(MonitorInfo));
            if (monitor != IntPtr.Zero && GetMonitorInfo(monitor, ref info))
            {
                MinMaxInfo limits = (MinMaxInfo)Marshal.PtrToStructure(lParam, typeof(MinMaxInfo));
                limits = Constrain(limits, info.Monitor, info.Work);
                Marshal.StructureToPtr(limits, lParam, false);
                handled = true;
            }
        }
        else if (message == 0x02E0)
        {
            // WM_DPICHANGED: keep maximized window snapped cleanly to the target monitor's work area.
            if (IsZoomed(window))
            {
                IntPtr monitor = MonitorFromWindow(window, 2);
                MonitorInfo info = new MonitorInfo();
                info.Size = Marshal.SizeOf(typeof(MonitorInfo));
                if (monitor != IntPtr.Zero && GetMonitorInfo(monitor, ref info))
                {
                    SetWindowPos(
                        window,
                        IntPtr.Zero,
                        info.Work.Left,
                        info.Work.Top,
                        info.Work.Right - info.Work.Left,
                        info.Work.Bottom - info.Work.Top,
                        0x0014); // SWP_NOZORDER | SWP_NOACTIVATE
                    handled = true;
                }
            }
        }
        return IntPtr.Zero;
    }
}
'@
}
