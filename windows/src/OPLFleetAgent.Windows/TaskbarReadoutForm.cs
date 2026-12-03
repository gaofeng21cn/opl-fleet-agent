using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace OPLFleetAgent.WindowsApp;

internal sealed class TaskbarReadoutForm : Form
{
    private const int WsExNoActivate = 0x08000000;
    private const int WsExLayered = 0x00080000;
    private const int WsExToolWindow = 0x00000080;
    private const uint AbmGetState = 0x00000004;
    private const uint AbsAutoHide = 0x00000001;
    private const uint MonitorDefaultToNearest = 0x00000002;
    private const uint SwpNoActivate = 0x0010;
    private const uint SwpShowWindow = 0x0040;
    private static readonly IntPtr HwndTopmost = new(-1);

    private readonly System.Windows.Forms.Timer placementTimer = new()
    {
        Interval = 1_000,
    };
    private TaskbarEdge edge = TaskbarEdge.Bottom;
    private Rectangle readoutBounds;
    private int taskbarDpi = 96;
    private string rateText = "-- t/s";
    private bool activeRate;
    private bool hovered;

    public TaskbarReadoutForm(ContextMenuStrip contextMenu)
    {
        AccessibleName = "OPL Fleet Agent 任务栏读数";
        ContextMenuStrip = contextMenu;
        Cursor = Cursors.Hand;
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        StartPosition = FormStartPosition.Manual;
        TopMost = true;

        placementTimer.Tick += (_, _) => RefreshPlacement();
        SystemEvents.UserPreferenceChanged += OnUserPreferenceChanged;
    }

    public event EventHandler? OpenRequested;
    public event EventHandler? VisibilityStateChanged;

    public bool IsShowingOnTaskbar { get; private set; }

    protected override bool ShowWithoutActivation => true;

    protected override CreateParams CreateParams
    {
        get
        {
            var parameters = base.CreateParams;
            parameters.ExStyle |= WsExLayered | WsExNoActivate | WsExToolWindow;
            return parameters;
        }
    }

    public void Start()
    {
        RefreshPlacement();
        placementTimer.Start();
    }

    public void SetRate(double? tokensPerSecond)
    {
        var hasValue = tokensPerSecond.HasValue && double.IsFinite(tokensPerSecond.Value);
        var clamped = hasValue ? Math.Max(0, tokensPerSecond!.Value) : 0;
        var next = hasValue
            ? $"{Compact(clamped)} t/s"
            : "-- t/s";
        var nextActive = hasValue && clamped > 0.04;
        if (next == rateText && nextActive == activeRate)
        {
            return;
        }

        rateText = next;
        activeRate = nextActive;
        AccessibleDescription = $"当前吞吐率 {next}";
        RenderReadout();
    }

    protected override void OnMouseEnter(EventArgs eventArgs)
    {
        base.OnMouseEnter(eventArgs);
        if (!hovered)
        {
            hovered = true;
            RenderReadout();
        }
    }

    protected override void OnMouseLeave(EventArgs eventArgs)
    {
        base.OnMouseLeave(eventArgs);
        if (hovered)
        {
            hovered = false;
            RenderReadout();
        }
    }

    protected override void OnMouseClick(MouseEventArgs eventArgs)
    {
        base.OnMouseClick(eventArgs);
        if (eventArgs.Button == MouseButtons.Left)
        {
            OpenRequested?.Invoke(this, EventArgs.Empty);
        }
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            SystemEvents.UserPreferenceChanged -= OnUserPreferenceChanged;
            placementTimer.Stop();
            placementTimer.Dispose();
            ContextMenuStrip = null;
        }
        base.Dispose(disposing);
    }

    private void OnUserPreferenceChanged(object sender, UserPreferenceChangedEventArgs eventArgs)
    {
        if (IsHandleCreated && !IsDisposed)
        {
            BeginInvoke(new Action(RenderReadout));
        }
    }

    private void RefreshPlacement()
    {
        if (!TaskbarNative.TryGetGeometry(out var geometry))
        {
            UpdateShowingState(false);
            Hide();
            return;
        }

        var placement = TaskbarPlacement.Calculate(geometry);
        edge = placement.Edge;
        taskbarDpi = geometry.Dpi > 0 ? geometry.Dpi : 96;
        if (!placement.IsVisible)
        {
            UpdateShowingState(false);
            Hide();
            return;
        }

        if (!Visible)
        {
            Show();
        }

        SetWindowPos(
            Handle,
            HwndTopmost,
            placement.Bounds.X,
            placement.Bounds.Y,
            placement.Bounds.Width,
            placement.Bounds.Height,
            SwpNoActivate | SwpShowWindow);
        readoutBounds = placement.Bounds;
        UpdateShowingState(true);
        RenderReadout();
    }

    private void UpdateShowingState(bool showing)
    {
        if (IsShowingOnTaskbar == showing)
        {
            return;
        }

        IsShowingOnTaskbar = showing;
        VisibilityStateChanged?.Invoke(this, EventArgs.Empty);
    }

    private void RenderReadout()
    {
        if (!IsHandleCreated || !Visible || readoutBounds.Width <= 0 || readoutBounds.Height <= 0)
        {
            return;
        }

        var lightTheme = TaskbarTheme.UsesLightTheme();
        var textColor = SystemInformation.HighContrast
            ? SystemColors.WindowText
            : TaskbarReadoutAppearance.TextColor(lightTheme);
        using var bitmap = TaskbarReadoutAppearance.Render(
            readoutBounds.Size,
            rateText,
            edge,
            taskbarDpi,
            textColor,
            SystemInformation.HighContrast,
            lightTheme,
            hovered,
            activeRate);
        LayeredWindow.Update(Handle, readoutBounds, bitmap);
    }

    private static string Compact(double value) => value switch
    {
        >= 1_000_000 => $"{value / 1_000_000:0.0}M",
        >= 1_000 => $"{value / 1_000:0.0}K",
        _ => $"{value:0.0}",
    };

    internal static class TaskbarTheme
    {
        private const string PersonalizeKey =
            @"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize";

        public static bool UsesLightTheme()
        {
            try
            {
                using var key = Registry.CurrentUser.OpenSubKey(PersonalizeKey);
                return key?.GetValue("SystemUsesLightTheme") is not int value || value != 0;
            }
            catch (Exception error) when (
                error is System.Security.SecurityException or UnauthorizedAccessException or IOException)
            {
                return true;
            }
        }
    }

    [DllImport("user32.dll")]
    private static extern bool SetWindowPos(
        IntPtr window,
        IntPtr insertAfter,
        int x,
        int y,
        int width,
        int height,
        uint flags);

    private static class TaskbarNative
    {
        public static bool TryGetGeometry(out TaskbarGeometry geometry)
        {
            geometry = default;
            var taskbar = FindWindow("Shell_TrayWnd", null);
            if (taskbar == IntPtr.Zero ||
                !IsWindowVisible(taskbar) ||
                !GetWindowRect(taskbar, out var taskbarRectangle))
            {
                return false;
            }

            var monitor = MonitorFromWindow(taskbar, MonitorDefaultToNearest);
            var monitorInfo = new MonitorInfo
            {
                Size = Marshal.SizeOf<MonitorInfo>(),
            };
            if (monitor == IntPtr.Zero || !GetMonitorInfo(monitor, ref monitorInfo))
            {
                return false;
            }

            var dpi = GetWindowDpi(taskbar);
            Rectangle? notificationBounds = null;
            var notification = FindWindowEx(taskbar, IntPtr.Zero, "TrayNotifyWnd", null);
            if (notification != IntPtr.Zero &&
                IsWindowVisible(notification) &&
                GetWindowRect(notification, out var notificationRectangle))
            {
                notificationBounds = TaskbarPlacement.IncludeAdjacentTaskbarContent(
                    taskbarRectangle.ToRectangle(),
                    notificationRectangle.ToRectangle(),
                    ChildWindowBounds(taskbar),
                    dpi);
            }

            var appBarData = new AppBarData
            {
                Size = (uint)Marshal.SizeOf<AppBarData>(),
                Window = taskbar,
            };
            var appBarState = SHAppBarMessage(AbmGetState, ref appBarData);
            geometry = new TaskbarGeometry(
                taskbarRectangle.ToRectangle(),
                monitorInfo.Monitor.ToRectangle(),
                notificationBounds,
                dpi,
                AutoHide: (appBarState & AbsAutoHide) != 0);
            return true;
        }

        private static IReadOnlyList<Rectangle> ChildWindowBounds(IntPtr parent)
        {
            var bounds = new List<Rectangle>();
            EnumChildWindows(parent, (window, _) =>
            {
                if (IsWindowVisible(window) &&
                    GetWindowRect(window, out var rectangle))
                {
                    bounds.Add(rectangle.ToRectangle());
                }
                return true;
            }, IntPtr.Zero);
            return bounds;
        }

        private static int GetWindowDpi(IntPtr window)
        {
            try
            {
                var dpi = GetDpiForWindow(window);
                return dpi > 0 ? (int)dpi : 96;
            }
            catch (EntryPointNotFoundException)
            {
                return 96;
            }
        }

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern IntPtr FindWindow(string className, string? windowName);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern IntPtr FindWindowEx(
            IntPtr parent,
            IntPtr childAfter,
            string className,
            string? windowName);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetWindowRect(IntPtr window, out NativeRectangle rectangle);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool IsWindowVisible(IntPtr window);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool EnumChildWindows(
            IntPtr parent,
            EnumWindowCallback callback,
            IntPtr parameter);

        [DllImport("user32.dll")]
        private static extern IntPtr MonitorFromWindow(IntPtr window, uint flags);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetMonitorInfo(IntPtr monitor, ref MonitorInfo monitorInfo);

        [DllImport("user32.dll")]
        private static extern uint GetDpiForWindow(IntPtr window);

        [DllImport("shell32.dll")]
        private static extern uint SHAppBarMessage(uint message, ref AppBarData data);

        private delegate bool EnumWindowCallback(IntPtr window, IntPtr parameter);

        [StructLayout(LayoutKind.Sequential)]
        private struct NativeRectangle
        {
            public int Left;
            public int Top;
            public int Right;
            public int Bottom;

            public readonly Rectangle ToRectangle() => Rectangle.FromLTRB(
                Left,
                Top,
                Right,
                Bottom);
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct MonitorInfo
        {
            public int Size;
            public NativeRectangle Monitor;
            public NativeRectangle WorkArea;
            public uint Flags;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct AppBarData
        {
            public uint Size;
            public IntPtr Window;
            public uint CallbackMessage;
            public uint Edge;
            public NativeRectangle Rectangle;
            public IntPtr Parameter;
        }
    }
}

internal static class TaskbarReadoutAppearance
{
    internal const byte TransparentHitTestAlpha = 1;
    private const float HorizontalFontLogicalPixels = 12f;
    private const float VerticalFontLogicalPixels = 10f;
    private const float IconSizeLogicalPixels = 15f;
    private const float IconGapLogicalPixels = 5f;
    private const float PillHorizontalPaddingLogicalPixels = 6f;
    private const float PillCornerRadiusLogicalPixels = 5f;
    private const double TextContrastGamma = 0.72;

    public static FontStyle TextFontStyle => FontStyle.Regular;

    public static string TextFontFamily => "Segoe UI Variable Text";

    public static float FontPixelSize(TaskbarEdge edge, int dpi)
    {
        var logicalPixels = edge is TaskbarEdge.Left or TaskbarEdge.Right
            ? VerticalFontLogicalPixels
            : HorizontalFontLogicalPixels;
        var effectiveDpi = dpi > 0 ? dpi : 96;
        return logicalPixels * effectiveDpi / 96f;
    }

    public static Color TextColor(bool lightTheme) => lightTheme
        ? Color.FromArgb(24, 26, 29)
        : Color.FromArgb(248, 250, 252);

    public static Color PulseGlyphColor(bool lightTheme, bool active) => lightTheme
        ? (active ? Color.FromArgb(11, 138, 124) : Color.FromArgb(22, 108, 178))
        : (active ? Color.FromArgb(52, 224, 198) : Color.FromArgb(96, 178, 255));

    public static string DisplayText(string rateText, TaskbarEdge edge)
    {
        if (edge is TaskbarEdge.Left or TaskbarEdge.Right)
        {
            return rateText.Replace(
                " ",
                Environment.NewLine,
                StringComparison.Ordinal);
        }

        return rateText;
    }

    public static Bitmap Render(
        Size size,
        string rateText,
        TaskbarEdge edge,
        int dpi,
        Color textColor,
        bool highContrast = false,
        bool lightTheme = true,
        bool hovered = false,
        bool active = false)
    {
        var width = Math.Max(1, size.Width);
        var height = Math.Max(1, size.Height);
        var effectiveDpi = dpi > 0 ? dpi : 96;
        var vertical = edge is TaskbarEdge.Left or TaskbarEdge.Right;
        var displayText = DisplayText(rateText, edge);
        var fontSize = FontPixelSize(edge, effectiveDpi);

        // 1. Render vector background pill (on hover) and OPL Fluent glyph at 4x supersampling
        //    in straight-alpha then convert directly into premultiplied PARGB bytes.
        const int ss = 4;
        var ssWidth = width * ss;
        var ssHeight = height * ss;
        using var vectorLayer = new Bitmap(ssWidth, ssHeight, PixelFormat.Format32bppArgb);
        Rectangle pillRectLogical;

        using var font = CreateTaskbarFont(fontSize);
        SizeF measuredText;
        using (var measureGraphics = Graphics.FromImage(vectorLayer))
        {
            measureGraphics.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
            using var format = CreateTypographicFormat(vertical);
            measuredText = measureGraphics.MeasureString(displayText, font, new PointF(0, 0), format);
        }

        PointF textOrigin;
        Rectangle verticalTextBounds = Rectangle.Empty;

        if (vertical)
        {
            verticalTextBounds = new Rectangle(2, 2, Math.Max(1, width - 4), Math.Max(1, height - 4));
            pillRectLogical = new Rectangle(1, 1, Math.Max(1, width - 2), Math.Max(1, height - 2));
            textOrigin = PointF.Empty;
        }
        else
        {
            var padX = Math.Max(3, Scale(PillHorizontalPaddingLogicalPixels, effectiveDpi));
            var iconSize = Math.Max(12, Scale(IconSizeLogicalPixels, effectiveDpi));
            var iconGap = Math.Max(3, Scale(IconGapLogicalPixels, effectiveDpi));
            var textWidth = (float)Math.Ceiling(measuredText.Width);
            var textHeight = measuredText.Height;
            var totalContentWidth = iconSize + iconGap + textWidth;

            // Keep at least 2px margin on both sides even on tightest maximum-rate bounds.
            var rightEdge = Math.Max(2, width - padX);
            var contentLeft = rightEdge - totalContentWidth;
            if (contentLeft < 2)
            {
                contentLeft = Math.Max(2f, (width - totalContentWidth) / 2f);
            }

            var iconX = contentLeft;
            var iconY = (height - iconSize) / 2f;
            var textX = iconX + iconSize + iconGap;
            // Digits and "t/s" have no descenders, so nudge up slightly to align optically
            // with the icon center and adjacent Windows 11 system tray glyphs.
            var textY = (height - textHeight) / 2f - (fontSize * 0.055f);
            textOrigin = new PointF(textX, textY);

            var pillLeft = Math.Max(1, (int)Math.Floor(iconX - padX));
            var pillRight = Math.Min(width - 1, (int)Math.Ceiling(textX + textWidth + padX));
            pillRectLogical = new Rectangle(
                pillLeft,
                1,
                Math.Max(1, pillRight - pillLeft),
                Math.Max(1, height - 2));

            using var vg = Graphics.FromImage(vectorLayer);
            vg.Clear(Color.Transparent);
            vg.SmoothingMode = SmoothingMode.HighQuality;
            vg.PixelOffsetMode = PixelOffsetMode.HighQuality;

            if (hovered && !highContrast && pillRectLogical.Width > 4 && pillRectLogical.Height > 4)
            {
                var hoverFill = lightTheme
                    ? Color.FromArgb(14, 0, 0, 0)
                    : Color.FromArgb(20, 255, 255, 255);
                var hoverBorder = lightTheme
                    ? Color.FromArgb(20, 0, 0, 0)
                    : Color.FromArgb(26, 255, 255, 255);
                var ssPill = new RectangleF(
                    pillRectLogical.X * ss,
                    pillRectLogical.Y * ss,
                    pillRectLogical.Width * ss,
                    pillRectLogical.Height * ss);
                var radius = Scale(PillCornerRadiusLogicalPixels, effectiveDpi) * ss;
                using var pillPath = CreateRoundedRect(ssPill, radius);
                using var fillBrush = new SolidBrush(hoverFill);
                using var borderPen = new Pen(hoverBorder, ss * 0.5f);
                vg.FillPath(fillBrush, pillPath);
                vg.DrawPath(borderPen, pillPath);
            }

            DrawFluentOplPulseGlyph(
                vg,
                new RectangleF(iconX * ss, iconY * ss, iconSize * ss, iconSize * ss),
                textColor,
                highContrast,
                lightTheme,
                active,
                effectiveDpi,
                ss);
        }

        if (vertical && hovered && !highContrast && pillRectLogical.Width > 4 && pillRectLogical.Height > 4)
        {
            using var vg = Graphics.FromImage(vectorLayer);
            vg.Clear(Color.Transparent);
            vg.SmoothingMode = SmoothingMode.HighQuality;
            vg.PixelOffsetMode = PixelOffsetMode.HighQuality;
            var hoverFill = lightTheme
                ? Color.FromArgb(14, 0, 0, 0)
                : Color.FromArgb(20, 255, 255, 255);
            var ssPill = new RectangleF(
                pillRectLogical.X * ss,
                pillRectLogical.Y * ss,
                pillRectLogical.Width * ss,
                pillRectLogical.Height * ss);
            var radius = Scale(PillCornerRadiusLogicalPixels, effectiveDpi) * ss;
            using var pillPath = CreateRoundedRect(ssPill, radius);
            using var fillBrush = new SolidBrush(hoverFill);
            vg.FillPath(fillBrush, pillPath);
        }

        // 2. Render text onto an opaque black luminance mask so GDI+ never corrupts alpha
        //    channels, then apply optical gamma curve to match Windows 11 DirectWrite crispness.
        using var textMask = new Bitmap(width, height, PixelFormat.Format32bppRgb);
        using (var mg = Graphics.FromImage(textMask))
        {
            mg.Clear(Color.Black);
            mg.SmoothingMode = SmoothingMode.AntiAlias;
            mg.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
            using var format = CreateTypographicFormat(vertical);
            if (vertical)
            {
                mg.DrawString(displayText, font, Brushes.White, verticalTextBounds, format);
            }
            else
            {
                mg.DrawString(displayText, font, Brushes.White, textOrigin, format);
            }
        }

        // 3. Composite downsampled 4x vector layer + gamma-boosted text mask into true
        //    Format32bppPArgb (exact premultiplied B, G, R, A with hit-test floor alpha=1).
        var output = new Bitmap(width, height, PixelFormat.Format32bppPArgb);
        ComposePremultiplied(vectorLayer, ss, textMask, textColor, output);
        return output;
    }

    private static Font CreateTaskbarFont(float pixelSize)
    {
        var font = new Font(TextFontFamily, pixelSize, TextFontStyle, GraphicsUnit.Pixel);
        if (!string.Equals(font.Name, TextFontFamily, StringComparison.OrdinalIgnoreCase))
        {
            font.Dispose();
            return new Font("Segoe UI", pixelSize, TextFontStyle, GraphicsUnit.Pixel);
        }
        return font;
    }

    private static StringFormat CreateTypographicFormat(bool centered)
    {
        var format = (StringFormat)StringFormat.GenericTypographic.Clone();
        format.FormatFlags |= StringFormatFlags.NoWrap | StringFormatFlags.MeasureTrailingSpaces;
        if (centered)
        {
            format.Alignment = StringAlignment.Center;
            format.LineAlignment = StringAlignment.Center;
        }
        else
        {
            format.Alignment = StringAlignment.Near;
            format.LineAlignment = StringAlignment.Near;
        }
        return format;
    }

    private static void DrawFluentOplPulseGlyph(
        Graphics graphics,
        RectangleF box,
        Color textColor,
        bool highContrast,
        bool lightTheme,
        bool active,
        int dpi,
        int ss)
    {
        // Matches Windows 11 native system-tray 1.3px crisp monochrome stroke grammar
        // combined with OPL's segmented orbital arc, central ECG pulse, and 3-o'clock accent jewel.
        var ringStroke = Math.Max(3.6f, 1.25f * dpi / 96f * ss);
        var pulseStroke = Math.Max(3.8f, 1.30f * dpi / 96f * ss);
        var x = box.X;
        var y = box.Y;
        var w = box.Width;
        var h = box.Height;

        var ringColor = highContrast
            ? textColor
            : Color.FromArgb(236, textColor.R, textColor.G, textColor.B);
        var pulseColor = highContrast
            ? textColor
            : (active ? PulseGlyphColor(lightTheme, active: true) : textColor);
        var jewelColor = highContrast
            ? textColor
            : (active
                ? Color.FromArgb(245, 158, 11)
                : (lightTheme ? Color.FromArgb(13, 148, 136) : Color.FromArgb(45, 212, 191)));

        var inset = w * 0.09f;
        var ringRect = new RectangleF(x + inset, y + inset, w - 2f * inset, h - 2f * inset);
        using (var ringPen = new Pen(ringColor, ringStroke)
        {
            StartCap = LineCap.Round,
            EndCap = LineCap.Round,
        })
        {
            graphics.DrawArc(ringPen, ringRect, 28f, 224f);
            graphics.DrawArc(ringPen, ringRect, 276f, 56f);
        }

        var jewelRadius = w * 0.105f;
        var jewelCx = ringRect.Right;
        var jewelCy = y + h * 0.50f;
        using (var jewelBrush = new SolidBrush(jewelColor))
        {
            graphics.FillEllipse(
                jewelBrush,
                jewelCx - jewelRadius,
                jewelCy - jewelRadius,
                jewelRadius * 2f,
                jewelRadius * 2f);
        }

        var midY = y + h * 0.51f;
        var points = new PointF[]
        {
            new(x + w * 0.25f, midY),
            new(x + w * 0.37f, midY),
            new(x + w * 0.45f, y + h * 0.29f),
            new(x + w * 0.54f, y + h * 0.73f),
            new(x + w * 0.62f, y + h * 0.42f),
            new(x + w * 0.68f, midY),
            new(x + w * 0.74f, midY),
        };

        using var pulsePen = new Pen(pulseColor, pulseStroke)
        {
            StartCap = LineCap.Round,
            EndCap = LineCap.Round,
            LineJoin = LineJoin.Round,
        };
        graphics.DrawLines(pulsePen, points);
    }

    private static GraphicsPath CreateRoundedRect(RectangleF rect, float radius)
    {
        var clamped = Math.Max(1f, Math.Min(radius, Math.Min(rect.Width, rect.Height) / 2f));
        var d = clamped * 2f;
        var path = new GraphicsPath();
        path.AddArc(rect.Left, rect.Top, d, d, 180, 90);
        path.AddArc(rect.Right - d, rect.Top, d, d, 270, 90);
        path.AddArc(rect.Right - d, rect.Bottom - d, d, d, 0, 90);
        path.AddArc(rect.Left, rect.Bottom - d, d, d, 90, 90);
        path.CloseFigure();
        return path;
    }

    private static void ComposePremultiplied(
        Bitmap vectorSupersampled,
        int ss,
        Bitmap textMask,
        Color textColor,
        Bitmap output)
    {
        var width = output.Width;
        var height = output.Height;
        var vRect = new Rectangle(0, 0, vectorSupersampled.Width, vectorSupersampled.Height);
        var mRect = new Rectangle(0, 0, width, height);

        var vData = vectorSupersampled.LockBits(vRect, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        var mData = textMask.LockBits(mRect, ImageLockMode.ReadOnly, PixelFormat.Format32bppRgb);
        var oData = output.LockBits(mRect, ImageLockMode.WriteOnly, PixelFormat.Format32bppPArgb);

        try
        {
            var vBytes = new byte[Math.Abs(vData.Stride) * vectorSupersampled.Height];
            var mBytes = new byte[Math.Abs(mData.Stride) * height];
            var oBytes = new byte[Math.Abs(oData.Stride) * height];

            Marshal.Copy(vData.Scan0, vBytes, 0, vBytes.Length);
            Marshal.Copy(mData.Scan0, mBytes, 0, mBytes.Length);

            var vStride = Math.Abs(vData.Stride);
            var mStride = Math.Abs(mData.Stride);
            var oStride = Math.Abs(oData.Stride);
            var invSamples = 1.0 / (ss * ss);

            var tr = textColor.R / 255.0;
            var tg = textColor.G / 255.0;
            var tb = textColor.B / 255.0;
            var textVisibility = textColor.A / 255.0;

            for (var y = 0; y < height; y++)
            {
                var mRow = y * mStride;
                var oRow = y * oStride;
                for (var x = 0; x < width; x++)
                {
                    double pr = 0, pg = 0, pb = 0, pa = 0;
                    for (var sy = 0; sy < ss; sy++)
                    {
                        var vRow = (y * ss + sy) * vStride;
                        for (var sx = 0; sx < ss; sx++)
                        {
                            var vIdx = vRow + (x * ss + sx) * 4;
                            var va = vBytes[vIdx + 3] / 255.0;
                            if (va > 0)
                            {
                                pb += (vBytes[vIdx + 0] / 255.0) * va;
                                pg += (vBytes[vIdx + 1] / 255.0) * va;
                                pr += (vBytes[vIdx + 2] / 255.0) * va;
                                pa += va;
                            }
                        }
                    }
                    pr *= invSamples;
                    pg *= invSamples;
                    pb *= invSamples;
                    pa *= invSamples;

                    var mIdx = mRow + x * 4;
                    var rawMask = (mBytes[mIdx + 0] + mBytes[mIdx + 1] + mBytes[mIdx + 2]) / (3.0 * 255.0);
                    if (rawMask > 0.004)
                    {
                        var ta = Math.Pow(rawMask, TextContrastGamma) * textVisibility;
                        var invTa = 1.0 - ta;
                        pr = tr * ta + pr * invTa;
                        pg = tg * ta + pg * invTa;
                        pb = tb * ta + pb * invTa;
                        pa = ta + pa * invTa;
                    }

                    var outIdx = oRow + x * 4;
                    var aByte = (byte)Math.Clamp((int)Math.Round(pa * 255.0), 0, 255);
                    if (aByte <= TransparentHitTestAlpha)
                    {
                        oBytes[outIdx + 0] = 0;
                        oBytes[outIdx + 1] = 0;
                        oBytes[outIdx + 2] = 0;
                        oBytes[outIdx + 3] = TransparentHitTestAlpha;
                    }
                    else
                    {
                        oBytes[outIdx + 0] = (byte)Math.Clamp((int)Math.Round(pb * 255.0), 0, aByte);
                        oBytes[outIdx + 1] = (byte)Math.Clamp((int)Math.Round(pg * 255.0), 0, aByte);
                        oBytes[outIdx + 2] = (byte)Math.Clamp((int)Math.Round(pr * 255.0), 0, aByte);
                        oBytes[outIdx + 3] = aByte;
                    }
                }
            }

            Marshal.Copy(oBytes, 0, oData.Scan0, oBytes.Length);
        }
        finally
        {
            vectorSupersampled.UnlockBits(vData);
            textMask.UnlockBits(mData);
            output.UnlockBits(oData);
        }
    }

    private static int Scale(float logicalPixels, int dpi)
    {
        var effectiveDpi = dpi > 0 ? dpi : 96;
        return (int)Math.Round(logicalPixels * effectiveDpi / 96d, MidpointRounding.AwayFromZero);
    }
}

internal static class LayeredWindow
{
    private const byte AcSrcOver = 0;
    private const byte AcSrcAlpha = 1;
    private const uint UlwAlpha = 0x00000002;
    private const uint DibRgbColors = 0;

    public static bool Update(IntPtr window, Rectangle bounds, Bitmap bitmap)
    {
        var screenDc = GetDC(IntPtr.Zero);
        if (screenDc == IntPtr.Zero)
        {
            return false;
        }

        var memoryDc = CreateCompatibleDC(screenDc);
        if (memoryDc == IntPtr.Zero)
        {
            ReleaseDC(IntPtr.Zero, screenDc);
            return false;
        }

        var bmi = new BitmapInfoHeader
        {
            BiSize = (uint)Marshal.SizeOf<BitmapInfoHeader>(),
            BiWidth = bitmap.Width,
            BiHeight = -bitmap.Height,
            BiPlanes = 1,
            BiBitCount = 32,
            BiCompression = 0,
        };
        var dibHandle = CreateDIBSection(screenDc, ref bmi, DibRgbColors, out var dibBits, IntPtr.Zero, 0);
        if (dibHandle == IntPtr.Zero || dibBits == IntPtr.Zero)
        {
            if (dibHandle != IntPtr.Zero)
            {
                DeleteObject(dibHandle);
            }
            DeleteDC(memoryDc);
            ReleaseDC(IntPtr.Zero, screenDc);
            return false;
        }

        var rect = new Rectangle(0, 0, bitmap.Width, bitmap.Height);
        var bmpData = bitmap.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppPArgb);
        try
        {
            var rowBytes = bitmap.Width * 4;
            var rowBuffer = new byte[rowBytes];
            for (var y = 0; y < bitmap.Height; y++)
            {
                Marshal.Copy(bmpData.Scan0 + y * bmpData.Stride, rowBuffer, 0, rowBytes);
                Marshal.Copy(rowBuffer, 0, dibBits + y * rowBytes, rowBytes);
            }
        }
        finally
        {
            bitmap.UnlockBits(bmpData);
        }

        var previousBitmap = SelectObject(memoryDc, dibHandle);
        try
        {
            var destination = new NativePoint(bounds.X, bounds.Y);
            var source = new NativePoint(0, 0);
            var size = new NativeSize(bounds.Width, bounds.Height);
            var blend = new BlendFunction
            {
                BlendOp = AcSrcOver,
                SourceConstantAlpha = byte.MaxValue,
                AlphaFormat = AcSrcAlpha,
            };
            return UpdateLayeredWindow(
                window,
                screenDc,
                ref destination,
                ref size,
                memoryDc,
                ref source,
                0,
                ref blend,
                UlwAlpha);
        }
        finally
        {
            SelectObject(memoryDc, previousBitmap);
            DeleteObject(dibHandle);
            DeleteDC(memoryDc);
            ReleaseDC(IntPtr.Zero, screenDc);
        }
    }

    [DllImport("user32.dll")]
    private static extern IntPtr GetDC(IntPtr window);

    [DllImport("user32.dll")]
    private static extern int ReleaseDC(IntPtr window, IntPtr deviceContext);

    [DllImport("gdi32.dll")]
    private static extern IntPtr CreateCompatibleDC(IntPtr deviceContext);

    [DllImport("gdi32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool DeleteDC(IntPtr deviceContext);

    [DllImport("gdi32.dll")]
    private static extern IntPtr CreateDIBSection(
        IntPtr hdc,
        ref BitmapInfoHeader pbmi,
        uint usage,
        out IntPtr ppvBits,
        IntPtr hSection,
        uint offset);

    [DllImport("gdi32.dll")]
    private static extern IntPtr SelectObject(IntPtr deviceContext, IntPtr value);

    [DllImport("gdi32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool DeleteObject(IntPtr value);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool UpdateLayeredWindow(
        IntPtr window,
        IntPtr destinationDc,
        ref NativePoint destination,
        ref NativeSize size,
        IntPtr sourceDc,
        ref NativePoint source,
        uint colorKey,
        ref BlendFunction blend,
        uint flags);

    [StructLayout(LayoutKind.Sequential)]
    private struct BitmapInfoHeader
    {
        public uint BiSize;
        public int BiWidth;
        public int BiHeight;
        public ushort BiPlanes;
        public ushort BiBitCount;
        public uint BiCompression;
        public uint BiSizeImage;
        public int BiXPelsPerMeter;
        public int BiYPelsPerMeter;
        public uint BiClrUsed;
        public uint BiClrImportant;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NativePoint(int x, int y)
    {
        public int X = x;
        public int Y = y;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NativeSize(int width, int height)
    {
        public int Width = width;
        public int Height = height;
    }

    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    private struct BlendFunction
    {
        public byte BlendOp;
        public byte BlendFlags;
        public byte SourceConstantAlpha;
        public byte AlphaFormat;
    }
}
