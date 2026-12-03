using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;

namespace OPLFleetAgent.WindowsApp;

internal static class AppIcons
{
    public static Icon CreateSmallIcon() => LoadEmbeddedIcon(SystemInformation.SmallIconSize);

    public static Icon CreateWindowIcon() => LoadEmbeddedIcon(SystemInformation.IconSize);

    private static Icon LoadEmbeddedIcon(Size desiredSize)
    {
        using var stream = typeof(AppIcons).Assembly.GetManifestResourceStream(
            "OPLFleetAgent.AppIcon.ico");
        if (stream is not null)
        {
            return new Icon(
                stream,
                Math.Max(16, desiredSize.Width),
                Math.Max(16, desiredSize.Height));
        }

        return Icon.ExtractAssociatedIcon(Application.ExecutablePath)
            ?? (Icon)SystemIcons.Application.Clone();
    }
}

internal static class TrayRateIcon
{
    public static Icon Create(double tokensPerSecond, bool? lightTheme = null, int? targetPixels = null)
    {
        var size = Math.Clamp(
            targetPixels ?? SystemInformation.SmallIconSize.Width,
            16,
            64);
        var useLight = lightTheme ?? TaskbarReadoutForm.TaskbarTheme.UsesLightTheme();
        var label = Format(tokensPerSecond);

        using var bitmap = new Bitmap(size, size);
        using var graphics = Graphics.FromImage(bitmap);
        graphics.Clear(Color.Transparent);
        graphics.SmoothingMode = SmoothingMode.HighQuality;
        graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;
        graphics.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;

        var inset = Math.Max(1f, size * 0.04f);
        var cardRect = new RectangleF(inset, inset, size - 2 * inset, size - 2 * inset);
        var radius = Math.Max(3.5f, size * 0.22f);

        var bgFill = useLight
            ? Color.FromArgb(246, 250, 255)
            : Color.FromArgb(20, 32, 54);
        var borderColor = useLight
            ? Color.FromArgb(176, 198, 228)
            : Color.FromArgb(62, 92, 138);
        var accentColor = useLight
            ? Color.FromArgb(13, 148, 136)
            : Color.FromArgb(45, 212, 191);
        var textColor = useLight
            ? Color.FromArgb(20, 30, 46)
            : Color.FromArgb(248, 250, 252);

        using (var cardPath = RoundedRectangle(cardRect, radius))
        using (var bgBrush = new SolidBrush(bgFill))
        using (var borderPen = new Pen(borderColor, Math.Max(1f, size / 24f)))
        {
            graphics.FillPath(bgBrush, cardPath);
            graphics.DrawPath(borderPen, cardPath);
        }

        // Clean top OPL accent bar instead of an off-center side dot that crowds digits
        var barHeight = Math.Max(2f, size * 0.11f);
        var barMargin = Math.Max(3f, size * 0.22f);
        using (var accentPen = new Pen(accentColor, barHeight)
        {
            StartCap = LineCap.Round,
            EndCap = LineCap.Round,
        })
        {
            var barY = cardRect.Top + barHeight * 1.15f;
            graphics.DrawLine(accentPen, cardRect.Left + barMargin, barY, cardRect.Right - barMargin, barY);
        }

        var fontScale = label.Length switch
        {
            >= 3 => 0.36f,
            2 => 0.43f,
            _ => 0.49f,
        };
        var fontPx = Math.Max(7.5f, size * fontScale);
        using var font = new Font("Segoe UI Semibold", fontPx, FontStyle.Bold, GraphicsUnit.Pixel);
        using var textBrush = new SolidBrush(textColor);
        using var format = (StringFormat)StringFormat.GenericTypographic.Clone();
        format.Alignment = StringAlignment.Center;
        format.LineAlignment = StringAlignment.Center;
        format.FormatFlags |= StringFormatFlags.NoWrap;

        var textBounds = new RectangleF(
            cardRect.Left,
            cardRect.Top + barHeight * 0.9f,
            cardRect.Width,
            cardRect.Height - barHeight * 0.7f);
        graphics.DrawString(label, font, textBrush, textBounds, format);

        var handle = bitmap.GetHicon();
        try
        {
            return (Icon)Icon.FromHandle(handle).Clone();
        }
        finally
        {
            DestroyIcon(handle);
        }
    }

    internal static string Format(double value)
    {
        var rate = double.IsFinite(value) ? Math.Max(0, value) : 0;
        if (rate >= 99_500_000)
        {
            return "99+";
        }
        if (rate >= 999_500)
        {
            return $"{Math.Round(rate / 1_000_000):0}M";
        }
        if (rate >= 99_500)
        {
            return "99+";
        }
        if (rate >= 999.5)
        {
            return $"{Math.Round(rate / 1_000):0}K";
        }
        return $"{Math.Min(999, Math.Round(rate)):0}";
    }

    private static GraphicsPath RoundedRectangle(RectangleF rectangle, float radius)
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
    private static extern bool DestroyIcon(IntPtr icon);
}
