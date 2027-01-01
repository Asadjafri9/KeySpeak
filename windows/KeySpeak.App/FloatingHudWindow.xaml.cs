using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Threading;

namespace KeySpeak.App;

public enum HudState
{
    Hidden,
    Recording,
    Transcribing,
    Done,
    Error
}

public partial class FloatingHudWindow : Window
{
    private const int GWL_EXSTYLE = -20;
    private const int WS_EX_TRANSPARENT = 0x00000020;
    private const int WS_EX_TOOLWINDOW = 0x00000080;
    private const int WS_EX_NOACTIVATE = 0x08000000;
    private const uint MONITOR_DEFAULTTONEAREST = 2;

    private static readonly double[] BarMultipliers = [0.45, 0.75, 1.0, 0.8, 0.55];
    private readonly DispatcherTimer _hideTimer;

    public FloatingHudWindow()
    {
        InitializeComponent();
        _hideTimer = new DispatcherTimer();
        _hideTimer.Tick += (_, _) =>
        {
            _hideTimer.Stop();
            Hide();
        };
        SizeChanged += (_, _) => PositionOnActiveMonitor();
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        var hwnd = new WindowInteropHelper(this).Handle;
        var exStyle = GetWindowLongPtr(hwnd, GWL_EXSTYLE).ToInt64();
        SetWindowLongPtr(hwnd, GWL_EXSTYLE, new IntPtr(exStyle | WS_EX_TRANSPARENT | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE));
    }

    public void UpdateState(HudState state, string text = "")
    {
        _hideTimer.Stop();

        if (state == HudState.Hidden)
        {
            Hide();
            return;
        }

        RecordingPanel.Visibility = state == HudState.Recording ? Visibility.Visible : Visibility.Collapsed;
        TranscribingPanel.Visibility = state == HudState.Transcribing ? Visibility.Visible : Visibility.Collapsed;
        DonePanel.Visibility = state == HudState.Done ? Visibility.Visible : Visibility.Collapsed;
        ErrorPanel.Visibility = state == HudState.Error ? Visibility.Visible : Visibility.Collapsed;

        switch (state)
        {
            case HudState.Recording:
                RecordingHintText.Text = text;
                RecordingHintText.Visibility = string.IsNullOrWhiteSpace(text) ? Visibility.Collapsed : Visibility.Visible;
                break;
            case HudState.Done:
                DoneText.Text = text;
                _hideTimer.Interval = TimeSpan.FromSeconds(1.8);
                _hideTimer.Start();
                break;
            case HudState.Error:
                ErrorText.Text = text;
                _hideTimer.Interval = TimeSpan.FromSeconds(3.4);
                _hideTimer.Start();
                break;
        }

        if (!IsVisible)
        {
            Show();
        }
        UpdateLayout();
        PositionOnActiveMonitor();
    }

    public void UpdateAudioLevel(float level)
    {
        var normalized = Math.Clamp(level, 0.12f, 1.0f);
        var bars = new[] { Bar0, Bar1, Bar2, Bar3, Bar4 };
        for (var i = 0; i < bars.Length; i++)
        {
            bars[i].Height = Math.Max(4.0, 20.0 * normalized * BarMultipliers[i]);
        }
    }

    private void PositionOnActiveMonitor()
    {
        if (!IsVisible) return;

        var workAreaDip = GetActiveMonitorWorkAreaDip();
        var w = ActualWidth > 0 ? ActualWidth : Width;
        var h = ActualHeight > 0 ? ActualHeight : Height;
        if (double.IsNaN(w) || w <= 0) w = 340;
        if (double.IsNaN(h) || h <= 0) h = 64;

        Left = workAreaDip.Left + (workAreaDip.Width - w) / 2.0;
        Top = workAreaDip.Bottom - h - 32.0;
    }

    private Rect GetActiveMonitorWorkAreaDip()
    {
        if (!GetCursorPos(out var pt))
        {
            return SystemParameters.WorkArea;
        }

        var hMon = MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST);
        var mi = new MONITORINFO { cbSize = Marshal.SizeOf<MONITORINFO>() };
        if (hMon == IntPtr.Zero || !GetMonitorInfo(hMon, ref mi))
        {
            return SystemParameters.WorkArea;
        }

        var source = PresentationSource.FromVisual(this);
        var transform = source?.CompositionTarget?.TransformFromDevice ?? System.Windows.Media.Matrix.Identity;
        var topLeft = transform.Transform(new Point(mi.rcWork.Left, mi.rcWork.Top));
        var bottomRight = transform.Transform(new Point(mi.rcWork.Right, mi.rcWork.Bottom));
        return new Rect(topLeft, bottomRight);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct POINT
    {
        public int X;
        public int Y;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct RECT
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MONITORINFO
    {
        public int cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public uint dwFlags;
    }

    [DllImport("user32.dll")]
    private static extern bool GetCursorPos(out POINT lpPoint);

    [DllImport("user32.dll")]
    private static extern IntPtr MonitorFromPoint(POINT pt, uint dwFlags);

    [DllImport("user32.dll")]
    private static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFO lpmi);

    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtr")]
    private static extern IntPtr GetWindowLongPtr(IntPtr hWnd, int nIndex);

    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtr")]
    private static extern IntPtr SetWindowLongPtr(IntPtr hWnd, int nIndex, IntPtr dwNewLong);
}
