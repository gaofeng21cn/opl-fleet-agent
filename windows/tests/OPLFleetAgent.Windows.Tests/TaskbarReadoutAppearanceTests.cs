using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using OPLFleetAgent.WindowsApp;

namespace OPLFleetAgent.Windows.Tests;

public sealed class TaskbarReadoutAppearanceTests
{
    [Theory]
    [InlineData((int)TaskbarEdge.Bottom, 96, 12)]
    [InlineData((int)TaskbarEdge.Bottom, 144, 18)]
    [InlineData((int)TaskbarEdge.Top, 192, 24)]
    [InlineData((int)TaskbarEdge.Left, 96, 10)]
    [InlineData((int)TaskbarEdge.Right, 192, 20)]
    public void FontPixelSizeScalesWithTaskbarDpi(
        int edgeValue,
        int dpi,
        float expectedPixels)
    {
        Assert.Equal(
            expectedPixels,
            TaskbarReadoutAppearance.FontPixelSize((TaskbarEdge)edgeValue, dpi));
    }

    [Fact]
    public void InvalidDpiFallsBackToNinetySix()
    {
        Assert.Equal(
            12,
            TaskbarReadoutAppearance.FontPixelSize(TaskbarEdge.Bottom, 0));
    }

    [Fact]
    public void UsesWindowsTaskbarFontForNativeText()
    {
        Assert.Equal(FontStyle.Regular, TaskbarReadoutAppearance.TextFontStyle);
        Assert.Equal("Segoe UI Variable Text", TaskbarReadoutAppearance.TextFontFamily);
    }

    [Theory]
    [InlineData(true, 24, 26, 29)]
    [InlineData(false, 248, 250, 252)]
    public void TextColorTracksTaskbarTheme(
        bool lightTheme,
        int red,
        int green,
        int blue)
    {
        var color = TaskbarReadoutAppearance.TextColor(lightTheme);

        Assert.Equal(red, color.R);
        Assert.Equal(green, color.G);
        Assert.Equal(blue, color.B);
    }

    [Theory]
    [InlineData((int)TaskbarEdge.Bottom, "12.5K t/s")]
    [InlineData((int)TaskbarEdge.Left, "12.5K\nt/s")]
    public void DisplayTextKeepsReadoutCompact(int edgeValue, string expected)
    {
        Assert.Equal(
            expected.Replace("\n", Environment.NewLine, StringComparison.Ordinal),
            TaskbarReadoutAppearance.DisplayText(
                "12.5K t/s",
                (TaskbarEdge)edgeValue));
    }

    [Fact]
    public void RenderHasTransparentCornersAndPremultipliedAlphaIntegrity()
    {
        using var bitmap = TaskbarReadoutAppearance.Render(
            new Size(128, 32),
            "12.5K t/s",
            TaskbarEdge.Bottom,
            144,
            TaskbarReadoutAppearance.TextColor(lightTheme: true),
            lightTheme: true,
            hovered: true,
            active: true);

        Assert.Equal(PixelFormat.Format32bppPArgb, bitmap.PixelFormat);
        Assert.Equal(
            TaskbarReadoutAppearance.TransparentHitTestAlpha,
            bitmap.GetPixel(0, 0).A);

        var rect = new Rectangle(0, 0, bitmap.Width, bitmap.Height);
        var data = bitmap.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppPArgb);
        try
        {
            var bytes = new byte[Math.Abs(data.Stride) * bitmap.Height];
            Marshal.Copy(data.Scan0, bytes, 0, bytes.Length);
            var opaqueInkPixels = 0;
            for (var y = 0; y < bitmap.Height; y++)
            {
                var row = y * Math.Abs(data.Stride);
                for (var x = 0; x < bitmap.Width; x++)
                {
                    var idx = row + x * 4;
                    var b = bytes[idx + 0];
                    var g = bytes[idx + 1];
                    var r = bytes[idx + 2];
                    var a = bytes[idx + 3];
                    Assert.True(r <= a && g <= a && b <= a, $"Non-premultiplied pixel at ({x},{y}): RGBA=({r},{g},{b},{a})");
                    if (a >= 210)
                    {
                        opaqueInkPixels++;
                    }
                }
            }
            Assert.True(opaqueInkPixels >= 20, $"Expected crisp high-density strokes, got {opaqueInkPixels} opaque pixels.");
        }
        finally
        {
            bitmap.UnlockBits(data);
        }
    }

    [Theory]
    [InlineData(128, 32, (int)TaskbarEdge.Bottom, 96)]
    [InlineData(192, 48, (int)TaskbarEdge.Bottom, 144)]
    [InlineData(256, 64, (int)TaskbarEdge.Top, 192)]
    [InlineData(40, 52, (int)TaskbarEdge.Left, 96)]
    public void MaximumReadoutKeepsClearSpaceAtSupportedDpi(
        int width,
        int height,
        int edgeValue,
        int dpi)
    {
        using var bitmap = TaskbarReadoutAppearance.Render(
            new Size(width, height),
            "99.9M t/s",
            (TaskbarEdge)edgeValue,
            dpi,
            Color.Black);

        var ink = Enumerable.Range(0, bitmap.Height)
            .SelectMany(y => Enumerable.Range(0, bitmap.Width)
                .Where(x => bitmap.GetPixel(x, y).A >
                    TaskbarReadoutAppearance.TransparentHitTestAlpha)
                .Select(x => new Point(x, y)))
            .ToArray();

        Assert.NotEmpty(ink);
        Assert.InRange(ink.Min(point => point.X), 1, bitmap.Width - 2);
        Assert.InRange(ink.Max(point => point.X), 1, bitmap.Width - 2);
        Assert.InRange(ink.Min(point => point.Y), 1, bitmap.Height - 2);
        Assert.InRange(ink.Max(point => point.Y), 1, bitmap.Height - 2);
    }

    [Fact]
    public void EmbeddedIconsAndFallbackRateBadgeSupportHighDpiAndThemes()
    {
        using var smallIcon = AppIcons.CreateSmallIcon();
        using var windowIcon = AppIcons.CreateWindowIcon();
        using var lightBadge = TrayRateIcon.Create(12_400, lightTheme: true, targetPixels: 24);
        using var darkBadge = TrayRateIcon.Create(0, lightTheme: false, targetPixels: 32);

        Assert.True(smallIcon.Width >= 16);
        Assert.True(windowIcon.Width >= 16);
        Assert.Equal(24, lightBadge.Width);
        Assert.Equal(32, darkBadge.Width);
    }
}
