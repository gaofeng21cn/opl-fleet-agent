using OPLFleetAgent.Core;
using System.Globalization;

namespace OPLFleetAgent.WindowsApp;

internal sealed class DashboardForm : RoundedPopupForm
{
    private const int BaseClientHeight = 408;
    private const int UpdateRowHeight = 42;
    private const int WindowMargin = 12;
    private static readonly Color Background = Color.White;
    private static readonly Color Primary = Color.FromArgb(26, 28, 32);
    private static readonly Color Secondary = Color.FromArgb(118, 122, 130);
    private static readonly Color Tertiary = Color.FromArgb(164, 168, 176);
    private static readonly Color Border = Color.FromArgb(228, 230, 235);
    private static readonly Color Success = Color.FromArgb(52, 199, 89);
    private static readonly Color Warning = Color.FromArgb(255, 149, 0);
    private static readonly Color Failure = Color.FromArgb(255, 59, 48);
    private static readonly Color InputAccent = Color.FromArgb(0, 122, 255);
    private static readonly Color CacheAccent = Color.FromArgb(13, 148, 136);
    private static readonly Color OutputAccent = Color.FromArgb(245, 158, 11);
    private static readonly Color ReasoningAccent = Color.FromArgb(168, 85, 247);

    private readonly StatusDotControl statusDot = new(Success, diameter: 7);
    private readonly Label statusValue = TextLabel(8.75f, Secondary);
    private readonly HeroMetricsControl heroMetrics = new();
    private readonly Label inputValue = MetricValueLabel();
    private readonly Label cacheValue = MetricValueLabel();
    private readonly Label outputValue = MetricValueLabel();
    private readonly Label reasoningValue = MetricValueLabel();
    private readonly Label sessionValue = TextLabel(8.75f, Secondary);
    private readonly Label cacheRatioValue = TextLabel(8.75f, Secondary);
    private readonly AmbientStatusControl ambientStatus = new();
    private readonly MetricWindowSelector windowSelector = new();
    private readonly RefreshCadenceButton refreshCadence = new();
    private readonly ToggleSwitch startupToggle = new();
    private readonly Label updateStatusValue = TextLabel(8.75f, Secondary);
    private readonly Button updateHeaderButton = HeaderButton("\uE896", "检查更新");
    private readonly Button updateActionButton = CommandButton("立即更新");
    private readonly ToolTip toolTip = new();
    private readonly Image applicationImage;
    private readonly Control ambientRow;
    private readonly RowStyle updateRowStyle = new(SizeType.Absolute, 0);
    private readonly RowStyle updateSeparatorStyle = new(SizeType.Absolute, 0);
    private readonly TableLayoutPanel root;
    private readonly float layoutScale;
    private readonly int scaledBaseClientHeight;
    private readonly int scaledUpdateRowHeight;
    private UsageSnapshot lastSnapshot = UsageSnapshot.Empty(
        DateTimeOffset.Now,
        CollectionStatus.SessionsDirectoryMissing);
    private AmbientOpsConnectionStatus lastConnection = new(
        AmbientOpsConnectionKind.Discovering,
        "正在连接");
    private string sessionsRoot = string.Empty;
    private bool allowClose;
    private bool suppressFooterEvents;

    public DashboardForm(string sessionsRoot)
    {
        this.sessionsRoot = sessionsRoot;
        Text = "OPL Fleet Agent";
        AccessibleName = "OPL Fleet Agent";
        BackColor = Background;
        ForeColor = Primary;
        Font = new Font(UiFonts.UiTextFamily, 9f);
        ClientSize = new Size(380, BaseClientHeight);
        StartPosition = FormStartPosition.Manual;
        ShowInTaskbar = false;
        KeyPreview = true;

        using var iconStream = typeof(DashboardForm).Assembly.GetManifestResourceStream(
            "OPLFleetAgent.AppIcon.png") ?? throw new InvalidOperationException("App icon resource is missing.");
        using var sourceImage = Image.FromStream(iconStream);
        applicationImage = new Bitmap(sourceImage);
        Icon = AppIcons.CreateWindowIcon();

        root = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            ColumnCount = 1,
            RowCount = 9,
            BackColor = Background,
            Margin = Padding.Empty,
        };
        root.RowStyles.Add(new RowStyle(SizeType.Absolute, 66));
        root.RowStyles.Add(new RowStyle(SizeType.Absolute, 1));
        root.RowStyles.Add(new RowStyle(SizeType.Absolute, 236));
        root.RowStyles.Add(new RowStyle(SizeType.Absolute, 1));
        root.RowStyles.Add(new RowStyle(SizeType.Absolute, 50));
        root.RowStyles.Add(new RowStyle(SizeType.Absolute, 1));
        root.RowStyles.Add(updateRowStyle);
        root.RowStyles.Add(updateSeparatorStyle);
        root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        Controls.Add(root);

        root.Controls.Add(BuildHeader(), 0, 0);
        root.Controls.Add(Separator(), 0, 1);
        root.Controls.Add(BuildThroughput(), 0, 2);
        root.Controls.Add(Separator(), 0, 3);
        ambientRow = BuildAmbientRow();
        root.Controls.Add(ambientRow, 0, 4);
        root.Controls.Add(Separator(), 0, 5);
        root.Controls.Add(BuildUpdateRow(), 0, 6);
        root.Controls.Add(Separator(), 0, 7);
        root.Controls.Add(BuildFooter(), 0, 8);

        windowSelector.SelectedSecondsChanged += seconds =>
        {
            windowSelector.SelectedSeconds = seconds;
            UpdateSnapshot(lastSnapshot, lastConnection);
        };
        refreshCadence.SecondsChanged += seconds =>
        {
            if (!suppressFooterEvents)
            {
                RefreshCadenceChanged?.Invoke(seconds);
            }
        };
        startupToggle.CheckedChanged += (_, _) =>
        {
            if (!suppressFooterEvents)
            {
                StartupChanged?.Invoke(startupToggle.Checked);
            }
        };

        toolTip.SetToolTip(
            ambientRow,
            $"{OplFleetAgentProtocol.GatewayProductName} 连接设置");
        FormClosing += OnFormClosing;
        KeyDown += (_, eventArgs) =>
        {
            if (eventArgs.Control && eventArgs.KeyCode == Keys.Oemcomma)
            {
                SettingsRequested?.Invoke(this, EventArgs.Empty);
                eventArgs.Handled = true;
            }
            else if (eventArgs.KeyCode == Keys.Escape)
            {
                HideToTray();
                eventArgs.Handled = true;
            }
        };
        var workingArea = Screen.FromPoint(Cursor.Position).WorkingArea;
        layoutScale = ApplyInitialDpiScale(CalculateLayoutScale(
            workingArea.Size,
            DeviceDpi / 96f));
        scaledBaseClientHeight = ClientSize.Height;
        scaledUpdateRowHeight = ScaleLogical(UpdateRowHeight, layoutScale);
    }

    public event EventHandler? SettingsRequested;
    public event EventHandler? RefreshRequested;
    public event EventHandler? CheckForUpdatesRequested;
    public event EventHandler? InstallUpdateRequested;
    public event EventHandler? ExitRequested;
    public event Action<int>? RefreshCadenceChanged;
    public event Action<bool>? StartupChanged;

    internal static float CalculateLayoutScale(Size workingArea, float nativeScale)
    {
        var availableWidth = Math.Max(1, workingArea.Width - (WindowMargin * 2));
        var availableHeight = Math.Max(1, workingArea.Height - (WindowMargin * 2));
        var widthScale = availableWidth / 380f;
        var heightScale = availableHeight / (BaseClientHeight + UpdateRowHeight + 1f);
        return Math.Max(0.1f, Math.Min(nativeScale, Math.Min(widthScale, heightScale)));
    }

    public void UpdateSnapshot(
        UsageSnapshot snapshot,
        AmbientOpsConnectionStatus connection)
    {
        lastSnapshot = snapshot;
        lastConnection = connection;
        var metrics = SelectedMetrics(snapshot);
        var detailedRate = snapshot.Status == CollectionStatus.Ready
            ? FormatDetailed(metrics.TokensPerSecond)
            : "--";
        heroMetrics.SetValues(
            detailedRate,
            metrics.RequestsPerMinute.ToString("0.0", CultureInfo.CurrentCulture));
        inputValue.Text = FormatCompact(metrics.InputTokensPerSecond);
        cacheValue.Text = FormatCompact(metrics.CachedInputTokensPerSecond);
        outputValue.Text = FormatCompact(metrics.OutputTokensPerSecond);
        reasoningValue.Text = FormatCompact(metrics.ReasoningTokensPerSecond);
        sessionValue.Text = $"{snapshot.ActiveSessions} 个活跃会话";
        cacheRatioValue.Text = $"缓存占比 {metrics.CacheRatio:P0}";

        statusValue.Text = $"{CollectionLabel(snapshot)}  ·  {snapshot.GeneratedAt:HH:mm}";
        statusDot.DotColor = snapshot.Status switch
        {
            CollectionStatus.Ready when snapshot.MalformedRelevantLines == 0 => Success,
            CollectionStatus.Ready => Warning,
            _ => Failure,
        };
        ambientStatus.SetConnection(connection);
        toolTip.SetToolTip(
            ambientRow,
            connection.Endpoint is null
                ? connection.Message
                : $"{connection.Message}\n{connection.Endpoint.AbsoluteUri}");
    }

    public void UpdateSessionsRoot(string nextSessionsRoot)
    {
        sessionsRoot = nextSessionsRoot;
        toolTip.SetToolTip(sessionValue, sessionsRoot);
    }

    public void SetRefreshCadence(int seconds)
    {
        suppressFooterEvents = true;
        try
        {
            refreshCadence.SetSeconds(seconds);
        }
        finally
        {
            suppressFooterEvents = false;
        }
    }

    public void SetStartupEnabled(bool enabled)
    {
        suppressFooterEvents = true;
        try
        {
            startupToggle.Checked = enabled;
        }
        finally
        {
            suppressFooterEvents = false;
        }
    }

    public void SetUpdateState(AppUpdateState state)
    {
        updateHeaderButton.Enabled = !state.IsBusy;
        updateActionButton.Visible = state.Kind == AppUpdateKind.Available;
        updateActionButton.Enabled = state.Kind == AppUpdateKind.Available;
        updateStatusValue.ForeColor = state.Kind == AppUpdateKind.Failed ? Failure : Secondary;
        updateStatusValue.Text = state.Kind switch
        {
            AppUpdateKind.Checking => "正在检查更新",
            AppUpdateKind.UpToDate => state.Message ?? "已是最新版本",
            AppUpdateKind.Available => state.Message ?? "发现新版本",
            AppUpdateKind.Restarting => state.Message ?? "正在安装，应用将重新启动",
            AppUpdateKind.Failed => state.Message ?? "更新失败，请稍后重试",
            _ => string.Empty,
        };
        toolTip.SetToolTip(
            updateHeaderButton,
            state.Kind == AppUpdateKind.Available
                ? "查看并安装更新"
                : "检查更新");

        SetUpdateRowVisible(state.Kind != AppUpdateKind.Idle);
    }

    public void ShowFromTray()
    {
        WindowState = FormWindowState.Normal;
        if (!Visible)
        {
            Show();
        }
        var workingArea = Screen.FromPoint(Cursor.Position).WorkingArea;
        Location = new Point(
            workingArea.Right - Width - WindowMargin,
            workingArea.Bottom - Height - WindowMargin);
        BringToFront();
        Activate();
    }

    public void CloseForExit()
    {
        allowClose = true;
        Close();
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            applicationImage.Dispose();
            toolTip.Dispose();
        }
        base.Dispose(disposing);
    }

    private Control BuildHeader()
    {
        var header = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            ColumnCount = 3,
            BackColor = Background,
            Padding = new Padding(16, 12, 12, 12),
            Margin = Padding.Empty,
        };
        header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 46));
        header.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 114));

        var logo = new AppLogoControl(applicationImage)
        {
            Anchor = AnchorStyles.Left,
            Margin = Padding.Empty,
        };
        header.Controls.Add(logo, 0, 0);

        var titles = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            RowCount = 2,
            ColumnCount = 1,
            BackColor = Background,
            Margin = Padding.Empty,
        };
        titles.RowStyles.Add(new RowStyle(SizeType.Percent, 54));
        titles.RowStyles.Add(new RowStyle(SizeType.Percent, 46));
        var title = TextLabel(
            11.5f,
            Primary,
            "Segoe UI Semibold",
            FontStyle.Bold,
            text: "OPL Fleet Agent");
        title.AccessibleName = "应用名称";
        title.Anchor = AnchorStyles.Left | AnchorStyles.Bottom;
        title.Margin = new Padding(0, 0, 0, 1);
        titles.Controls.Add(title, 0, 0);

        var status = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            ColumnCount = 2,
            RowCount = 1,
            BackColor = Background,
            Margin = Padding.Empty,
        };
        status.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 13));
        status.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        statusDot.Anchor = AnchorStyles.Left;
        statusDot.Margin = Padding.Empty;
        statusValue.Anchor = AnchorStyles.Left;
        statusValue.Margin = Padding.Empty;
        status.Controls.Add(statusDot, 0, 0);
        status.Controls.Add(statusValue, 1, 0);
        titles.Controls.Add(status, 0, 1);
        header.Controls.Add(titles, 1, 0);

        var actions = new FlowLayoutPanel
        {
            Dock = DockStyle.Fill,
            FlowDirection = FlowDirection.LeftToRight,
            WrapContents = false,
            BackColor = Background,
            Margin = new Padding(0, 6, 0, 0),
        };
        var refreshButton = HeaderButton("\uE72C", "立即刷新");
        refreshButton.Click += (_, _) => RefreshRequested?.Invoke(this, EventArgs.Empty);
        toolTip.SetToolTip(refreshButton, "立即刷新");
        updateHeaderButton.Click += (_, _) => CheckForUpdatesRequested?.Invoke(this, EventArgs.Empty);
        toolTip.SetToolTip(updateHeaderButton, "检查更新");
        var settingsButton = HeaderButton("\uE713", "打开设置");
        settingsButton.Click += (_, _) => SettingsRequested?.Invoke(this, EventArgs.Empty);
        toolTip.SetToolTip(settingsButton, "打开设置");
        var minimizeButton = HeaderButton("\uE921", "最小化到通知区域");
        minimizeButton.Click += (_, _) => HideToTray();
        toolTip.SetToolTip(minimizeButton, "最小化到通知区域");
        actions.Controls.Add(refreshButton);
        actions.Controls.Add(updateHeaderButton);
        actions.Controls.Add(settingsButton);
        actions.Controls.Add(minimizeButton);
        header.Controls.Add(actions, 2, 0);

        EnableWindowDrag(header);
        EnableWindowDrag(logo);
        EnableWindowDrag(titles);
        EnableWindowDrag(title);
        EnableWindowDrag(status);
        EnableWindowDrag(statusDot);
        EnableWindowDrag(statusValue);
        return header;
    }

    private Control BuildThroughput()
    {
        var throughput = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            ColumnCount = 1,
            RowCount = 7,
            BackColor = Background,
            Padding = new Padding(16, 14, 16, 12),
            Margin = Padding.Empty,
        };
        throughput.RowStyles.Add(new RowStyle(SizeType.Absolute, 28));
        throughput.RowStyles.Add(new RowStyle(SizeType.Absolute, 12));
        throughput.RowStyles.Add(new RowStyle(SizeType.Absolute, 60));
        throughput.RowStyles.Add(new RowStyle(SizeType.Absolute, 12));
        throughput.RowStyles.Add(new RowStyle(SizeType.Absolute, 62));
        throughput.RowStyles.Add(new RowStyle(SizeType.Absolute, 10));
        throughput.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        windowSelector.Dock = DockStyle.Fill;
        windowSelector.Margin = Padding.Empty;
        throughput.Controls.Add(windowSelector, 0, 0);
        throughput.Controls.Add(BuildHero(), 0, 2);
        throughput.Controls.Add(BuildMetrics(), 0, 4);
        throughput.Controls.Add(BuildSummary(), 0, 6);
        return throughput;
    }

    private Control BuildHero()
    {
        heroMetrics.Dock = DockStyle.Fill;
        heroMetrics.Margin = Padding.Empty;
        return heroMetrics;
    }

    private Control BuildMetrics()
    {
        var metrics = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            ColumnCount = 4,
            BackColor = Background,
            Margin = Padding.Empty,
        };
        for (var index = 0; index < 4; index++)
        {
            metrics.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 25));
        }
        metrics.Controls.Add(MetricColumn("输入", inputValue, InputAccent), 0, 0);
        metrics.Controls.Add(MetricColumn("缓存", cacheValue, CacheAccent), 1, 0);
        metrics.Controls.Add(MetricColumn("输出", outputValue, OutputAccent), 2, 0);
        metrics.Controls.Add(MetricColumn("推理", reasoningValue, ReasoningAccent), 3, 0);
        return metrics;
    }

    private Control BuildSummary()
    {
        var summary = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            ColumnCount = 2,
            BackColor = Background,
            Margin = Padding.Empty,
        };
        summary.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 60));
        summary.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 40));

        var sessions = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            ColumnCount = 2,
            RowCount = 1,
            BackColor = Background,
            Margin = Padding.Empty,
        };
        sessions.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 19));
        sessions.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        var sessionsIcon = TextLabel(9.5f, Secondary, UiFonts.IconGlyphFamily, text: "\uE81E");
        sessionsIcon.Anchor = AnchorStyles.Left;
        sessionsIcon.Margin = Padding.Empty;
        sessionValue.Anchor = AnchorStyles.Left;
        sessionValue.Margin = Padding.Empty;
        toolTip.SetToolTip(sessionValue, sessionsRoot);
        sessions.Controls.Add(sessionsIcon, 0, 0);
        sessions.Controls.Add(sessionValue, 1, 0);

        summary.Controls.Add(sessions, 0, 0);
        cacheRatioValue.Anchor = AnchorStyles.Right;
        cacheRatioValue.Margin = Padding.Empty;
        summary.Controls.Add(cacheRatioValue, 1, 0);
        return summary;
    }

    private Control BuildAmbientRow()
    {
        ambientStatus.Dock = DockStyle.Fill;
        ambientStatus.Margin = Padding.Empty;
        ambientStatus.Click += (_, _) => SettingsRequested?.Invoke(this, EventArgs.Empty);
        return ambientStatus;
    }

    private Control BuildUpdateRow()
    {
        var row = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            ColumnCount = 2,
            BackColor = Background,
            Padding = new Padding(16, 6, 12, 6),
            Margin = Padding.Empty,
        };
        row.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        row.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 76));

        updateStatusValue.Dock = DockStyle.Fill;
        updateStatusValue.TextAlign = ContentAlignment.MiddleLeft;
        updateStatusValue.AutoEllipsis = true;
        updateStatusValue.AccessibleName = "更新状态";
        row.Controls.Add(updateStatusValue, 0, 0);

        updateActionButton.Dock = DockStyle.Fill;
        updateActionButton.AccessibleName = "立即更新";
        updateActionButton.Click += (_, _) => InstallUpdateRequested?.Invoke(this, EventArgs.Empty);
        row.Controls.Add(updateActionButton, 1, 0);
        return row;
    }

    private Control BuildFooter()
    {
        var footer = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            ColumnCount = 5,
            RowCount = 1,
            BackColor = Background,
            Padding = new Padding(16, 6, 12, 6),
            Margin = Padding.Empty,
        };
        footer.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        footer.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 86));
        footer.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        footer.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 48));
        footer.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 32));

        var cadenceLabel = TextLabel(9f, Primary, text: "自动刷新");
        cadenceLabel.Anchor = AnchorStyles.Left;
        cadenceLabel.Margin = new Padding(0, 0, 8, 0);
        footer.Controls.Add(cadenceLabel, 0, 0);

        refreshCadence.Anchor = AnchorStyles.Left;
        refreshCadence.Margin = Padding.Empty;
        footer.Controls.Add(refreshCadence, 1, 0);

        var startupLabel = TextLabel(9f, Primary, text: "登录时启动");
        startupLabel.Anchor = AnchorStyles.Right;
        startupLabel.Margin = new Padding(0, 0, 8, 0);
        footer.Controls.Add(startupLabel, 2, 0);

        startupToggle.Anchor = AnchorStyles.Left;
        startupToggle.Margin = Padding.Empty;
        footer.Controls.Add(startupToggle, 3, 0);

        var exitButton = HeaderButton("\uE7E8", "退出 OPL Fleet Agent");
        exitButton.Anchor = AnchorStyles.Right;
        exitButton.Click += (_, _) => ExitRequested?.Invoke(this, EventArgs.Empty);
        toolTip.SetToolTip(exitButton, "退出 OPL Fleet Agent");
        footer.Controls.Add(exitButton, 4, 0);
        return footer;
    }

    private static Button HeaderButton(string glyph, string accessibleName)
    {
        var button = new MacIconButton
        {
            Text = glyph,
            AccessibleName = accessibleName,
            Size = new Size(28, 28),
            FlatStyle = FlatStyle.Flat,
            Font = new Font(UiFonts.IconGlyphFamily, 11.5f),
            ForeColor = Secondary,
            BackColor = Background,
            Cursor = Cursors.Hand,
            Margin = Padding.Empty,
            TabStop = true,
        };
        button.FlatAppearance.BorderSize = 0;
        button.FlatAppearance.MouseOverBackColor = Color.FromArgb(240, 242, 246);
        button.FlatAppearance.MouseDownBackColor = Color.FromArgb(230, 233, 238);
        return button;
    }

    private static Button CommandButton(string text)
    {
        var button = new Button
        {
            Text = text,
            AccessibleName = text,
            FlatStyle = FlatStyle.Flat,
            Font = new Font(UiFonts.UiTextFamily, 8.75f, FontStyle.Bold),
            ForeColor = Color.White,
            BackColor = InputAccent,
            Cursor = Cursors.Hand,
            Margin = Padding.Empty,
            TabStop = true,
        };
        button.FlatAppearance.BorderSize = 0;
        button.FlatAppearance.MouseOverBackColor = Color.FromArgb(0, 108, 226);
        button.FlatAppearance.MouseDownBackColor = Color.FromArgb(0, 92, 196);
        return button;
    }

    private static Control MetricColumn(string title, Label value, Color accent)
    {
        var panel = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            RowCount = 3,
            BackColor = Background,
            Padding = new Padding(0, 0, 4, 0),
            Margin = Padding.Empty,
        };
        panel.RowStyles.Add(new RowStyle(SizeType.Absolute, 19));
        panel.RowStyles.Add(new RowStyle(SizeType.Absolute, 23));
        panel.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

        var heading = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            ColumnCount = 2,
            RowCount = 1,
            BackColor = Background,
            Margin = Padding.Empty,
        };
        heading.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 12));
        heading.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        var dot = new StatusDotControl(accent, diameter: 6)
        {
            Anchor = AnchorStyles.Left,
            Margin = Padding.Empty,
        };
        var label = TextLabel(8.5f, Secondary, text: title);
        label.Anchor = AnchorStyles.Left;
        heading.Controls.Add(dot, 0, 0);
        heading.Controls.Add(label, 1, 0);
        panel.Controls.Add(heading, 0, 0);

        value.Anchor = AnchorStyles.Left;
        value.Margin = Padding.Empty;
        panel.Controls.Add(value, 0, 1);

        var unit = TextLabel(7.75f, Tertiary, UiFonts.NumericDisplayFamily, text: "token/s");
        unit.Anchor = AnchorStyles.Left;
        unit.Margin = Padding.Empty;
        panel.Controls.Add(unit, 0, 2);
        return panel;
    }

    private static Label TextLabel(
        float size,
        Color color,
        string? family = null,
        FontStyle style = FontStyle.Regular,
        string text = "") => new()
        {
            Text = text,
            AutoSize = true,
            ForeColor = color,
            BackColor = Color.Transparent,
            Font = new Font(family ?? UiFonts.UiTextFamily, size, style),
            Margin = Padding.Empty,
        };

    private static Label MetricValueLabel() =>
        TextLabel(11f, Primary, "Segoe UI Semibold", FontStyle.Bold);

    private static Panel Separator() => new()
    {
        Dock = DockStyle.Fill,
        BackColor = Border,
        Margin = Padding.Empty,
    };

    private WindowMetrics SelectedMetrics(UsageSnapshot snapshot) =>
        windowSelector.SelectedSeconds switch
        {
            300 => snapshot.FiveMinutes,
            1_800 => snapshot.ThirtyMinutes,
            3_600 => snapshot.OneHour,
            _ => snapshot.OneMinute,
        };

    private void OnFormClosing(object? sender, FormClosingEventArgs eventArgs)
    {
        if (!allowClose && eventArgs.CloseReason == CloseReason.UserClosing)
        {
            eventArgs.Cancel = true;
            HideToTray();
        }
    }

    protected override void OnDeactivate(EventArgs eventArgs)
    {
        base.OnDeactivate(eventArgs);
        if (!allowClose && Visible)
        {
            HideToTray();
        }
    }

    private void HideToTray()
    {
        Hide();
        WindowState = FormWindowState.Normal;
    }

    private void SetUpdateRowVisible(bool visible)
    {
        var nextHeight = visible ? scaledUpdateRowHeight : 0;
        if ((int)updateRowStyle.Height == nextHeight)
        {
            return;
        }

        var anchoredBottom = Bottom;
        updateRowStyle.Height = nextHeight;
        updateSeparatorStyle.Height = visible ? ScaleLogical(1) : 0;
        ClientSize = new Size(
            ClientSize.Width,
            scaledBaseClientHeight + (visible ? scaledUpdateRowHeight + ScaleLogical(1) : 0));
        if (Visible)
        {
            Top = anchoredBottom - Height;
        }
        root.PerformLayout();
    }

    private int ScaleLogical(int value) => ScaleLogical(value, layoutScale);

    private static int ScaleLogical(int value, float scale) =>
        value == 0
            ? 0
            : Math.Max(
                1,
                (int)Math.Round(value * scale, MidpointRounding.AwayFromZero));

    private static string CollectionLabel(UsageSnapshot snapshot) => snapshot.Status switch
    {
        CollectionStatus.Ready when snapshot.MalformedRelevantLines == 0 => "就绪",
        CollectionStatus.Ready => "部分记录无法解析",
        CollectionStatus.SessionsDirectoryMissing => "未找到会话目录",
        _ => "读取失败",
    };

    private static string FormatDetailed(double value) => Math.Abs(value) >= 1_000
        ? value.ToString("#,##0", CultureInfo.CurrentCulture)
        : value.ToString("0.0", CultureInfo.CurrentCulture);

    private static string FormatCompact(double value) => Math.Abs(value) switch
    {
        >= 1_000_000 => $"{value / 1_000_000:0.0}M",
        >= 1_000 => $"{value / 1_000:0.0}k",
        >= 10 => $"{value:0}",
        _ => $"{value:0.0}",
    };
}
