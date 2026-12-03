using OPLFleetAgent.Core;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Runtime.InteropServices;

namespace OPLFleetAgent.WindowsApp;

internal static class UiFonts
{
    public static string IconGlyphFamily { get; } = ResolveFamily(
        "Segoe Fluent Icons",
        "Segoe MDL2 Assets");

    public static string NumericDisplayFamily { get; } = ResolveFamily(
        "Segoe UI Variable Display",
        "Segoe UI Semibold",
        "Segoe UI");

    public static string UiTextFamily { get; } = ResolveFamily(
        "Microsoft YaHei UI",
        "Segoe UI Variable Text",
        "Segoe UI");

    private static string ResolveFamily(params string[] candidates)
    {
        using var collection = new InstalledFontCollection();
        var available = new HashSet<string>(
            collection.Families.Select(family => family.Name),
            StringComparer.OrdinalIgnoreCase);
        foreach (var candidate in candidates)
        {
            if (available.Contains(candidate))
            {
                return candidate;
            }
        }
        return candidates[^1];
    }
}

internal static class ModernContextMenu
{
    public static void Apply(ContextMenuStrip menu)
    {
        menu.ShowImageMargin = false;
        menu.ShowCheckMargin = false;
        menu.BackColor = Color.White;
        menu.ForeColor = Color.FromArgb(30, 32, 36);
        menu.Font = new Font(UiFonts.UiTextFamily, 9.25f, FontStyle.Regular);
        menu.Padding = new Padding(5);
        menu.Renderer = new Windows11MenuRenderer();
        foreach (ToolStripItem item in menu.Items)
        {
            StyleItem(item);
        }
        menu.ItemAdded += (_, eventArgs) =>
        {
            if (eventArgs.Item is not null)
            {
                StyleItem(eventArgs.Item);
            }
        };
    }

    private static void StyleItem(ToolStripItem item)
    {
        if (item is ToolStripMenuItem menuItem)
        {
            menuItem.Padding = new Padding(10, 5, 12, 5);
            menuItem.ForeColor = Color.FromArgb(30, 32, 36);
        }
        else if (item is ToolStripSeparator separator)
        {
            separator.Margin = new Padding(6, 3, 6, 3);
        }
    }

    private sealed class Windows11MenuRenderer() : ToolStripProfessionalRenderer(new FluentMenuColors())
    {
        protected override void OnRenderToolStripBorder(ToolStripRenderEventArgs e)
        {
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            using var borderPen = new Pen(Color.FromArgb(218, 222, 230));
            e.Graphics.DrawRectangle(
                borderPen,
                new Rectangle(0, 0, e.ToolStrip.Width - 1, e.ToolStrip.Height - 1));
        }

        protected override void OnRenderMenuItemBackground(ToolStripItemRenderEventArgs e)
        {
            if (!e.Item.Selected || !e.Item.Enabled)
            {
                return;
            }

            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            var bounds = new Rectangle(2, 1, e.Item.Width - 4, e.Item.Height - 2);
            using var path = RoundedPopupForm.RoundedRectangle(bounds, 5f);
            using var fill = new SolidBrush(Color.FromArgb(238, 243, 250));
            e.Graphics.FillPath(fill, path);
        }

        protected override void OnRenderSeparator(ToolStripSeparatorRenderEventArgs e)
        {
            var y = e.Item.Height / 2;
            using var pen = new Pen(Color.FromArgb(232, 234, 238));
            e.Graphics.DrawLine(pen, 8, y, e.Item.Width - 8, y);
        }
    }

    private sealed class FluentMenuColors : ProfessionalColorTable
    {
        public override Color ToolStripDropDownBackground => Color.White;
        public override Color MenuBorder => Color.FromArgb(218, 222, 230);
        public override Color MenuItemBorder => Color.Transparent;
        public override Color MenuItemSelected => Color.FromArgb(238, 243, 250);
        public override Color ImageMarginGradientBegin => Color.White;
        public override Color ImageMarginGradientMiddle => Color.White;
        public override Color ImageMarginGradientEnd => Color.White;
    }
}

internal sealed class AppLogoControl : Control
{
    private readonly Image image;

    public AppLogoControl(Image logoImage)
    {
        image = logoImage;
        Size = new Size(36, 36);
        TabStop = false;
        SetStyle(
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw |
            ControlStyles.UserPaint |
            ControlStyles.SupportsTransparentBackColor,
            true);
        BackColor = Color.Transparent;
    }

    protected override void OnPaint(PaintEventArgs eventArgs)
    {
        base.OnPaint(eventArgs);
        eventArgs.Graphics.SmoothingMode = SmoothingMode.HighQuality;
        eventArgs.Graphics.InterpolationMode = InterpolationMode.HighQualityBicubic;
        eventArgs.Graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;
        var side = Math.Min(Width, Height);
        var x = (Width - side) / 2;
        var y = (Height - side) / 2;
        eventArgs.Graphics.DrawImage(image, new Rectangle(x, y, side, side));
    }
}

internal sealed class StatusDotControl : Control
{
    private Color dotColor;

    public StatusDotControl(Color initialColor, int diameter = 7)
    {
        dotColor = initialColor;
        Size = new Size(diameter, diameter);
        TabStop = false;
        SetStyle(
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw |
            ControlStyles.UserPaint |
            ControlStyles.SupportsTransparentBackColor,
            true);
        BackColor = Color.Transparent;
    }

    public Color DotColor
    {
        get => dotColor;
        set
        {
            if (dotColor == value)
            {
                return;
            }
            dotColor = value;
            Invalidate();
        }
    }

    protected override void OnPaint(PaintEventArgs eventArgs)
    {
        base.OnPaint(eventArgs);
        eventArgs.Graphics.SmoothingMode = SmoothingMode.HighQuality;
        eventArgs.Graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;
        var side = Math.Max(4f, Math.Min(Width, Height) - 1f);
        var x = (Width - side) / 2f;
        var y = (Height - side) / 2f;
        using var brush = new SolidBrush(dotColor);
        eventArgs.Graphics.FillEllipse(brush, x, y, side, side);
    }
}

internal abstract class RoundedPopupForm : Form
{
    private const int CsDropShadow = 0x00020000;
    private const int WmNcLButtonDown = 0x00A1;
    private const int HtCaption = 0x0002;

    protected RoundedPopupForm()
    {
        FormBorderStyle = FormBorderStyle.None;
        Padding = new Padding(1);
        DoubleBuffered = true;
        AutoScaleMode = AutoScaleMode.None;
    }

    protected override CreateParams CreateParams
    {
        get
        {
            var parameters = base.CreateParams;
            parameters.ClassStyle |= CsDropShadow;
            return parameters;
        }
    }

    protected void EnableWindowDrag(Control control)
    {
        control.MouseDown += (_, eventArgs) =>
        {
            if (eventArgs.Button != MouseButtons.Left)
            {
                return;
            }
            ReleaseCapture();
            SendMessage(Handle, WmNcLButtonDown, HtCaption, 0);
        };
    }

    protected float ApplyInitialDpiScale(float maximumScale = float.PositiveInfinity)
    {
        _ = Handle;
        var nativeScale = DeviceDpi / 96f;
        var scale = Math.Min(nativeScale, maximumScale);
        if (scale == 1f)
        {
            return 1f;
        }

        SuspendLayout();
        try
        {
            var logicalClientSize = ClientSize;
            ScaleLayoutTree(
                this,
                scale,
                fontScale: scale / nativeScale,
                scaleBounds: false);
            ClientSize = ScaleSize(logicalClientSize, scale);
        }
        finally
        {
            ResumeLayout(performLayout: true);
        }

        return scale;
    }

    private static void ScaleLayoutTree(
        Control control,
        float scale,
        float fontScale,
        bool scaleBounds)
    {
        control.Padding = ScalePadding(control.Padding, scale);
        control.Margin = ScalePadding(control.Margin, scale);
        if (scaleBounds && !control.AutoSize && control.Dock == DockStyle.None)
        {
            control.Size = ScaleSize(control.Size, scale);
        }
        if (!control.MinimumSize.IsEmpty)
        {
            control.MinimumSize = ScaleSize(control.MinimumSize, scale);
        }
        if (!control.MaximumSize.IsEmpty)
        {
            control.MaximumSize = ScaleSize(control.MaximumSize, scale);
        }

        if (control is TableLayoutPanel table)
        {
            foreach (RowStyle row in table.RowStyles)
            {
                if (row.SizeType == SizeType.Absolute)
                {
                    row.Height = ScaleValue(row.Height, scale);
                }
            }
            foreach (ColumnStyle column in table.ColumnStyles)
            {
                if (column.SizeType == SizeType.Absolute)
                {
                    column.Width = ScaleValue(column.Width, scale);
                }
            }
        }

        foreach (Control child in control.Controls)
        {
            ScaleLayoutTree(child, scale, fontScale, scaleBounds: true);
        }

        // Walk children before changing an inherited font so every control is
        // compacted exactly once when the screen cannot fit native DPI scaling.
        if (Math.Abs(fontScale - 1f) >= 0.01f)
        {
            control.Font = new Font(
                control.Font.FontFamily,
                Math.Max(1f, control.Font.Size * fontScale),
                control.Font.Style,
                control.Font.Unit,
                control.Font.GdiCharSet,
                control.Font.GdiVerticalFont);
        }
    }

    private static Padding ScalePadding(Padding padding, float factor) => new(
        ScaleValue(padding.Left, factor),
        ScaleValue(padding.Top, factor),
        ScaleValue(padding.Right, factor),
        ScaleValue(padding.Bottom, factor));

    private static Size ScaleSize(Size size, float factor) => new(
        ScaleValue(size.Width, factor),
        ScaleValue(size.Height, factor));

    private static float ScaleValue(float value, float factor) => value * factor;

    private static int ScaleValue(int value, float factor) =>
        (int)Math.Round(value * factor, MidpointRounding.AwayFromZero);

    protected override void OnSizeChanged(EventArgs eventArgs)
    {
        base.OnSizeChanged(eventArgs);
        if (Width <= 0 || Height <= 0)
        {
            return;
        }
        var radius = Math.Max(10, 12 * DeviceDpi / 96);
        using var path = RoundedRectangle(
            new Rectangle(0, 0, Width, Height),
            radius);
        var previous = Region;
        Region = new Region(path);
        previous?.Dispose();
    }

    protected override void OnPaint(PaintEventArgs eventArgs)
    {
        base.OnPaint(eventArgs);
        eventArgs.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
        using var pen = new Pen(Color.FromArgb(218, 218, 220));
        var radius = Math.Max(10, 12 * DeviceDpi / 96);
        using var path = RoundedRectangle(
            new Rectangle(0, 0, Width - 1, Height - 1),
            radius);
        eventArgs.Graphics.DrawPath(pen, path);
    }

    internal static GraphicsPath RoundedRectangle(Rectangle rectangle, float radius)
    {
        var diameter = Math.Min(radius * 2f, Math.Min(rectangle.Width, rectangle.Height));
        var path = new GraphicsPath();
        path.AddArc(rectangle.Left, rectangle.Top, diameter, diameter, 180, 90);
        path.AddArc(rectangle.Right - diameter, rectangle.Top, diameter, diameter, 270, 90);
        path.AddArc(
            rectangle.Right - diameter,
            rectangle.Bottom - diameter,
            diameter,
            diameter,
            0,
            90);
        path.AddArc(rectangle.Left, rectangle.Bottom - diameter, diameter, diameter, 90, 90);
        path.CloseFigure();
        return path;
    }

    [DllImport("user32.dll")]
    private static extern bool ReleaseCapture();

    [DllImport("user32.dll")]
    private static extern IntPtr SendMessage(
        IntPtr window,
        int message,
        int parameter,
        int data);
}

internal sealed class MacIconButton : Button
{
    protected override bool ShowFocusCues => false;
}

internal sealed class HeroMetricsControl : Control
{
    private string rateText = "--";
    private string requestsText = "0.0";

    public HeroMetricsControl()
    {
        AccessibleName = "吞吐量与每分钟请求";
        DoubleBuffered = true;
    }

    public void SetValues(string rate, string requests)
    {
        rateText = rate;
        requestsText = requests;
        AccessibleDescription = $"{rate} token/s，{requests} 请求/分钟";
        Invalidate();
    }

    protected override void OnPaint(PaintEventArgs eventArgs)
    {
        base.OnPaint(eventArgs);
        eventArgs.Graphics.Clear(Color.White);
        var primary = Color.FromArgb(26, 28, 32);
        var secondary = Color.FromArgb(118, 122, 130);
        var leftWidth = Width * 72 / 100;
        using var unitFont = new Font(UiFonts.NumericDisplayFamily, Height * 0.21f, FontStyle.Regular, GraphicsUnit.Pixel);
        using var requestFont = new Font(UiFonts.NumericDisplayFamily, Height * 0.31f, FontStyle.Bold, GraphicsUnit.Pixel);
        using var captionFont = new Font(UiFonts.UiTextFamily, Height * 0.19f, FontStyle.Regular, GraphicsUnit.Pixel);
        var unitWidth = TextRenderer.MeasureText(
            "token/s",
            unitFont,
            Size.Empty,
            TextFormatFlags.NoPadding | TextFormatFlags.SingleLine).Width;
        var maximumValueWidth = Math.Max(1, leftWidth - unitWidth - 10);
        var mainSize = Height * 0.56f;
        Font mainFont;
        int valueWidth;
        do
        {
            mainFont = new Font("Segoe UI Semibold", mainSize, FontStyle.Bold, GraphicsUnit.Pixel);
            valueWidth = TextRenderer.MeasureText(
                rateText,
                mainFont,
                Size.Empty,
                TextFormatFlags.NoPadding | TextFormatFlags.SingleLine).Width;
            if (valueWidth <= maximumValueWidth || mainSize <= 12f)
            {
                break;
            }
            mainFont.Dispose();
            mainSize -= 1f;
        } while (true);
        using (mainFont)
        {
            TextRenderer.DrawText(
                eventArgs.Graphics,
                rateText,
                mainFont,
                new Rectangle(0, 0, maximumValueWidth, Height),
                primary,
                TextFormatFlags.Left |
                TextFormatFlags.VerticalCenter |
                TextFormatFlags.NoPadding |
                TextFormatFlags.SingleLine);
        }
        TextRenderer.DrawText(
            eventArgs.Graphics,
            "token/s",
            unitFont,
            new Rectangle(
                Math.Min(maximumValueWidth + 7, valueWidth + 7),
                Height / 6,
                unitWidth + 4,
                Height * 3 / 4),
            secondary,
            TextFormatFlags.Left |
            TextFormatFlags.VerticalCenter |
            TextFormatFlags.NoPadding |
            TextFormatFlags.SingleLine);

        TextRenderer.DrawText(
            eventArgs.Graphics,
            requestsText,
            requestFont,
            new Rectangle(leftWidth, 0, Width - leftWidth, Height * 58 / 100),
            primary,
            TextFormatFlags.Right |
            TextFormatFlags.Bottom |
            TextFormatFlags.NoPadding |
            TextFormatFlags.SingleLine);
        TextRenderer.DrawText(
            eventArgs.Graphics,
            "请求/分钟",
            captionFont,
            new Rectangle(leftWidth, Height * 60 / 100, Width - leftWidth, Height * 40 / 100),
            secondary,
            TextFormatFlags.Right |
            TextFormatFlags.Top |
            TextFormatFlags.NoPadding |
            TextFormatFlags.SingleLine);
    }
}

internal sealed class AmbientStatusControl : Control
{
    private readonly Color secondary = Color.FromArgb(118, 122, 130);
    private string message = "正在连接";
    private Color statusColor = Color.FromArgb(255, 149, 0);
    private bool hovered;

    public AmbientStatusControl()
    {
        AccessibleName = $"{OplFleetAgentProtocol.GatewayShortName} 高级连接设置";
        AccessibleRole = AccessibleRole.PushButton;
        Cursor = Cursors.Hand;
        DoubleBuffered = true;
        TabStop = true;
    }

    public Uri? Endpoint { get; private set; }

    public void SetConnection(AmbientOpsConnectionStatus connection)
    {
        message = connection.Message;
        Endpoint = connection.Endpoint;
        statusColor = connection.Kind switch
        {
            AmbientOpsConnectionKind.Live => Color.FromArgb(52, 199, 89),
            AmbientOpsConnectionKind.Ready or AmbientOpsConnectionKind.NeedsToken or
                AmbientOpsConnectionKind.Pairing or AmbientOpsConnectionKind.Discovering or
                AmbientOpsConnectionKind.Pushing =>
                Color.FromArgb(255, 149, 0),
            AmbientOpsConnectionKind.Disabled => secondary,
            _ => Color.FromArgb(255, 59, 48),
        };
        AccessibleDescription = message;
        Invalidate();
    }

    protected override void OnMouseEnter(EventArgs eventArgs)
    {
        base.OnMouseEnter(eventArgs);
        hovered = true;
        Invalidate();
    }

    protected override void OnMouseLeave(EventArgs eventArgs)
    {
        base.OnMouseLeave(eventArgs);
        hovered = false;
        Invalidate();
    }

    protected override void OnPaint(PaintEventArgs eventArgs)
    {
        base.OnPaint(eventArgs);
        eventArgs.Graphics.Clear(hovered ? Color.FromArgb(247, 249, 252) : Color.White);
        eventArgs.Graphics.SmoothingMode = SmoothingMode.HighQuality;
        var scale = Height / 50f;
        using var iconFont = new Font(UiFonts.IconGlyphFamily, 13.5f * scale, GraphicsUnit.Pixel);
        using var titleFont = new Font("Segoe UI Semibold", 13 * scale, GraphicsUnit.Pixel);
        using var statusFont = new Font(UiFonts.UiTextFamily, 12 * scale, GraphicsUnit.Pixel);
        using var chevronFont = new Font(UiFonts.IconGlyphFamily, 11 * scale, GraphicsUnit.Pixel);
        var centerFlags = TextFormatFlags.VerticalCenter |
            TextFormatFlags.NoPadding |
            TextFormatFlags.SingleLine;
        TextRenderer.DrawText(
            eventArgs.Graphics,
            "\uE7F4",
            iconFont,
            new Rectangle((int)(16 * scale), 0, (int)(22 * scale), Height),
            secondary,
            centerFlags | TextFormatFlags.Left);
        TextRenderer.DrawText(
            eventArgs.Graphics,
            OplFleetAgentProtocol.GatewayShortName,
            titleFont,
            new Rectangle((int)(40 * scale), 0, (int)(92 * scale), Height),
            Color.FromArgb(26, 28, 32),
            centerFlags | TextFormatFlags.Left);

        var dotSize = Math.Max(6, (int)Math.Round(7 * scale));
        var dotX = (int)(134 * scale);
        var dotY = (Height - dotSize) / 2f;
        using var dotBrush = new SolidBrush(statusColor);
        eventArgs.Graphics.FillEllipse(dotBrush, dotX, dotY, dotSize, dotSize);
        var statusLeft = dotX + dotSize + Math.Max(6, (int)(6 * scale));
        var chevronWidth = Math.Max(24, (int)(28 * scale));
        TextRenderer.DrawText(
            eventArgs.Graphics,
            message,
            statusFont,
            new Rectangle(statusLeft, 0, Width - statusLeft - chevronWidth, Height),
            secondary,
            centerFlags | TextFormatFlags.Left | TextFormatFlags.EndEllipsis);
        TextRenderer.DrawText(
            eventArgs.Graphics,
            "\uE76C",
            chevronFont,
            new Rectangle(Width - chevronWidth, 0, chevronWidth, Height),
            secondary,
            centerFlags | TextFormatFlags.HorizontalCenter);

        if (Focused)
        {
            using var focusPen = new Pen(Color.FromArgb(0, 95, 184));
            eventArgs.Graphics.DrawRectangle(focusPen, 1, 1, Width - 3, Height - 3);
        }
    }

    protected override void OnMouseUp(MouseEventArgs eventArgs)
    {
        base.OnMouseUp(eventArgs);
        if (eventArgs.Button == MouseButtons.Left && ClientRectangle.Contains(eventArgs.Location))
        {
            OnClick(EventArgs.Empty);
        }
    }

    protected override void OnKeyDown(KeyEventArgs eventArgs)
    {
        base.OnKeyDown(eventArgs);
        if (eventArgs.KeyCode is Keys.Enter or Keys.Space)
        {
            OnClick(EventArgs.Empty);
            eventArgs.Handled = true;
        }
    }
}

internal sealed class MetricWindowSelector : Control
{
    private static readonly (string Label, int Seconds)[] Choices =
    [
        ("1 分钟", 60),
        ("5 分钟", 300),
        ("30 分钟", 1_800),
        ("1 小时", 3_600),
    ];

    private readonly Color surface = Color.FromArgb(240, 242, 246);
    private readonly Color selectedFill = Color.White;
    private readonly Color selectedBorder = Color.FromArgb(214, 220, 230);
    private readonly Color selectedText = Color.FromArgb(18, 92, 204);
    private readonly Color primary = Color.FromArgb(72, 76, 84);
    private readonly Color separator = Color.FromArgb(220, 223, 228);
    private int selectedSeconds = 60;

    public MetricWindowSelector()
    {
        AccessibleName = "统计窗口";
        AccessibleRole = AccessibleRole.PageTabList;
        Cursor = Cursors.Hand;
        DoubleBuffered = true;
        Font = new Font(UiFonts.UiTextFamily, 9f, FontStyle.Regular);
        Height = 28;
        MinimumSize = new Size(260, 26);
        TabStop = true;
    }

    public event Action<int>? SelectedSecondsChanged;

    public int SelectedSeconds
    {
        get => selectedSeconds;
        set
        {
            if (!Choices.Any(choice => choice.Seconds == value) || selectedSeconds == value)
            {
                return;
            }
            selectedSeconds = value;
            Invalidate();
        }
    }

    protected override void OnPaint(PaintEventArgs eventArgs)
    {
        base.OnPaint(eventArgs);
        eventArgs.Graphics.SmoothingMode = SmoothingMode.HighQuality;
        eventArgs.Graphics.TextRenderingHint =
            System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
        using var backgroundPath = RoundedPopupForm.RoundedRectangle(
            new Rectangle(0, 0, Width - 1, Height - 1),
            Math.Max(7, Height * 0.27f));
        using var backgroundBrush = new SolidBrush(surface);
        eventArgs.Graphics.FillPath(backgroundBrush, backgroundPath);

        var pad = Math.Max(2, Height / 13);
        var itemWidth = Width / Choices.Length;
        using var activeFont = new Font(Font.FontFamily, Font.Size, FontStyle.Bold, Font.Unit);

        for (var index = 0; index < Choices.Length; index++)
        {
            var choice = Choices[index];
            var left = index * itemWidth;
            var right = index == Choices.Length - 1 ? Width : (index + 1) * itemWidth;
            var itemRectangle = new Rectangle(left, 0, right - left, Height);
            var isSelected = choice.Seconds == selectedSeconds;
            if (isSelected)
            {
                var pillBounds = new Rectangle(
                    left + pad,
                    pad,
                    Math.Max(4, right - left - pad * 2 - (index == Choices.Length - 1 ? 1 : 0)),
                    Math.Max(4, Height - pad * 2 - 1));
                using var selectedPath = RoundedPopupForm.RoundedRectangle(
                    pillBounds,
                    Math.Max(5, pillBounds.Height * 0.25f));
                using var selectedBrush = new SolidBrush(selectedFill);
                using var borderPen = new Pen(selectedBorder);
                eventArgs.Graphics.FillPath(selectedBrush, selectedPath);
                eventArgs.Graphics.DrawPath(borderPen, selectedPath);
            }
            else if (index > 0 && Choices[index - 1].Seconds != selectedSeconds)
            {
                using var separatorPen = new Pen(separator);
                eventArgs.Graphics.DrawLine(
                    separatorPen,
                    left,
                    Math.Max(5, Height * 0.26f),
                    left,
                    Height - Math.Max(6, Height * 0.28f));
            }

            TextRenderer.DrawText(
                eventArgs.Graphics,
                choice.Label,
                isSelected ? activeFont : Font,
                itemRectangle,
                isSelected ? selectedText : primary,
                TextFormatFlags.HorizontalCenter |
                TextFormatFlags.VerticalCenter |
                TextFormatFlags.NoPadding |
                TextFormatFlags.SingleLine);
        }

        if (Focused)
        {
            using var focusPen = new Pen(Color.FromArgb(0, 95, 184));
            eventArgs.Graphics.DrawPath(focusPen, backgroundPath);
        }
    }

    protected override void OnMouseUp(MouseEventArgs eventArgs)
    {
        base.OnMouseUp(eventArgs);
        if (eventArgs.Button != MouseButtons.Left || !ClientRectangle.Contains(eventArgs.Location))
        {
            return;
        }
        var index = Math.Min(Choices.Length - 1, eventArgs.X * Choices.Length / Width);
        SelectChoice(index);
    }

    protected override bool IsInputKey(Keys keyData) =>
        keyData is Keys.Left or Keys.Right || base.IsInputKey(keyData);

    protected override void OnKeyDown(KeyEventArgs eventArgs)
    {
        base.OnKeyDown(eventArgs);
        var current = Array.FindIndex(Choices, choice => choice.Seconds == selectedSeconds);
        if (eventArgs.KeyCode == Keys.Left)
        {
            SelectChoice(Math.Max(0, current - 1));
            eventArgs.Handled = true;
        }
        else if (eventArgs.KeyCode == Keys.Right)
        {
            SelectChoice(Math.Min(Choices.Length - 1, current + 1));
            eventArgs.Handled = true;
        }
    }

    private void SelectChoice(int index)
    {
        var next = Choices[index].Seconds;
        if (next == selectedSeconds)
        {
            return;
        }
        selectedSeconds = next;
        Invalidate();
        SelectedSecondsChanged?.Invoke(next);
    }
}

internal sealed class RefreshCadenceButton : Control
{
    private static readonly (string Label, int Seconds)[] Choices =
    [
        ("5 秒", 5),
        ("15 秒", 15),
        ("30 秒", 30),
        ("1 分钟", 60),
    ];

    private readonly ContextMenuStrip menu = new();
    private int seconds = 5;
    private bool hovered;

    public RefreshCadenceButton()
    {
        AccessibleName = "自动刷新间隔";
        AccessibleRole = AccessibleRole.ComboBox;
        Cursor = Cursors.Hand;
        DoubleBuffered = true;
        Font = new Font(UiFonts.UiTextFamily, 9f);
        Size = new Size(74, 26);
        TabStop = true;
        foreach (var choice in Choices)
        {
            var item = menu.Items.Add(choice.Label);
            item.Tag = choice.Seconds;
            item.Click += (_, _) => SetSeconds((int)item.Tag!, notify: true);
        }
        ModernContextMenu.Apply(menu);
    }

    public event Action<int>? SecondsChanged;

    public void SetSeconds(int value, bool notify = false)
    {
        if (!Choices.Any(choice => choice.Seconds == value))
        {
            value = 5;
        }
        if (seconds == value)
        {
            return;
        }
        seconds = value;
        Invalidate();
        if (notify)
        {
            SecondsChanged?.Invoke(value);
        }
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            menu.Dispose();
        }
        base.Dispose(disposing);
    }

    protected override void OnMouseEnter(EventArgs eventArgs)
    {
        base.OnMouseEnter(eventArgs);
        hovered = true;
        Invalidate();
    }

    protected override void OnMouseLeave(EventArgs eventArgs)
    {
        base.OnMouseLeave(eventArgs);
        hovered = false;
        Invalidate();
    }

    protected override void OnPaint(PaintEventArgs eventArgs)
    {
        base.OnPaint(eventArgs);
        eventArgs.Graphics.SmoothingMode = SmoothingMode.HighQuality;
        using var path = RoundedPopupForm.RoundedRectangle(
            new Rectangle(0, 0, Width - 1, Height - 1),
            Math.Max(6, Height * 0.25f));
        using var brush = new SolidBrush(
            hovered ? Color.FromArgb(232, 236, 242) : Color.FromArgb(240, 242, 246));
        using var borderPen = new Pen(Color.FromArgb(220, 224, 230));
        eventArgs.Graphics.FillPath(brush, path);
        eventArgs.Graphics.DrawPath(borderPen, path);

        var label = Choices.First(choice => choice.Seconds == seconds).Label;
        TextRenderer.DrawText(
            eventArgs.Graphics,
            label,
            Font,
            new Rectangle(
                Math.Max(9, Height * 5 / 14),
                0,
                Width - Math.Max(26, Height),
                Height),
            Color.FromArgb(30, 32, 36),
            TextFormatFlags.Left |
            TextFormatFlags.VerticalCenter |
            TextFormatFlags.NoPadding |
            TextFormatFlags.SingleLine);

        using var chevronFont = new Font(UiFonts.IconGlyphFamily, Math.Max(9f, Height * 0.38f), GraphicsUnit.Pixel);
        TextRenderer.DrawText(
            eventArgs.Graphics,
            "\uE70D",
            chevronFont,
            new Rectangle(Width - Math.Max(22, Height * 4 / 5), 0, Math.Max(20, Height * 3 / 4), Height),
            Color.FromArgb(90, 94, 102),
            TextFormatFlags.HorizontalCenter |
            TextFormatFlags.VerticalCenter |
            TextFormatFlags.NoPadding |
            TextFormatFlags.SingleLine);

        if (Focused)
        {
            using var focusPen = new Pen(Color.FromArgb(0, 95, 184));
            eventArgs.Graphics.DrawPath(focusPen, path);
        }
    }

    protected override void OnMouseUp(MouseEventArgs eventArgs)
    {
        base.OnMouseUp(eventArgs);
        if (eventArgs.Button == MouseButtons.Left && ClientRectangle.Contains(eventArgs.Location))
        {
            menu.Show(this, new Point(0, Height + 2));
        }
    }

    protected override void OnKeyDown(KeyEventArgs eventArgs)
    {
        base.OnKeyDown(eventArgs);
        if (eventArgs.KeyCode is Keys.Enter or Keys.Space)
        {
            menu.Show(this, new Point(0, Height + 2));
            eventArgs.Handled = true;
        }
    }
}
