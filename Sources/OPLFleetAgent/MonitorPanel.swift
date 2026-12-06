import AppKit
import OPLFleetAgentCore
import OPLFleetBridgeKit
import OPLMacMenuBarKit
import SwiftUI

struct MonitorPanel: View {
  @EnvironmentObject private var store: MonitorStore
  @EnvironmentObject private var updater: AppUpdater
  @MainActor
  private final class PanelUIState: ObservableObject {
    @Published var fuelExpanded = true
    @Published var sourcesExpanded = false
    @Published var settingsExpanded = false
  }
  @StateObject private var ui = PanelUIState()

  private var metrics: WindowMetrics {
    store.selectedWindow.metrics(from: store.snapshot)
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      VStack(spacing: 10) {
        throughput
        if !store.fuelStatuses.isEmpty || store.gatewaySnapshot?.signedIn == true {
          fuelSection
        }
        sourcesSection
        settings
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 10)
      Divider()
      footer
    }
    .oplMenuBarSurface(width: 400)
  }

  private var header: some View {
    OPLMenuBarHeader(
      title: OPLFleetAgentProtocol.productName,
      subtitle:
        "\(statusText) · \(store.snapshot.generatedAt.formatted(date: .omitted, time: .shortened))",
      statusColor: statusColor,
      icon: {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(.quaternary.opacity(0.65))
          .frame(width: OPLMenuBarStyle.appIconSize, height: OPLMenuBarStyle.appIconSize)
          .overlay {
            Image(systemName: "waveform.path.ecg")
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(Color.accentColor)
          }
          .accessibilityHidden(true)
      },
      trailing: {
        HStack(spacing: 4) {
          HeaderIconButton(
            systemName: "arrow.clockwise",
            help: "立即刷新",
            isDisabled: store.isRefreshing
          ) {
            Task { await store.refresh() }
          }

          Menu {
            Button("打开 Codex 会话目录", action: store.openSessionsDirectory)
            Button("打开 Antigravity 会话目录", action: store.openAntigravityDirectory)
            if store.gatewaySnapshot != nil {
              Divider()
              Button("打开 Gateway 配置…", action: store.openGatewayConfigurator)
            }
          } label: {
            Image(systemName: "folder")
              .font(.system(size: 14, weight: .medium))
              .frame(width: 24, height: 24)
              .contentShape(Rectangle())
          }
          .menuStyle(.borderlessButton)
          .menuIndicator(.hidden)
          .fixedSize()
          .foregroundStyle(.secondary)
          .help("打开会话目录与网关配置")
        }
      })
  }

  private var throughput: some View {
    VStack(alignment: .leading, spacing: 15) {
      Picker(
        "统计窗口",
        selection: Binding(
          get: { store.selectedWindow },
          set: { window in store.setMetricWindow(window) }
        )
      ) {
        ForEach(MetricWindow.allCases) { window in
          Text(window.rawValue).tag(window)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()

      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Text(RateFormatter.detailed(metrics.tokensPerSecond))
          .font(.system(size: 32, weight: .semibold, design: .rounded))
          .monospacedDigit()
          .lineLimit(1)
          .minimumScaleFactor(0.72)
          .layoutPriority(1)
        Text("token/s")
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)

        Spacer(minLength: 12)

        VStack(alignment: .trailing, spacing: 2) {
          Text(metrics.requestsPerMinute.formatted(.number.precision(.fractionLength(1))))
            .font(.headline.weight(.semibold))
            .monospacedDigit()
          Text("请求/分钟")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }

      HStack(spacing: 6) {
        RateColumn(title: "输入", value: max(0, metrics.inputTokensPerSecond - metrics.cachedInputTokensPerSecond), color: .blue)
        RateColumn(title: "缓存", value: metrics.cachedInputTokensPerSecond, color: .cyan)
        RateColumn(title: "输出", value: metrics.outputTokensPerSecond, color: .indigo)
        RateColumn(title: "推理", value: metrics.reasoningTokensPerSecond, color: .purple)
      }

      HStack(spacing: 16) {
        Label("\(store.snapshot.activeSessions) 个活跃会话", systemImage: "rectangle.stack.fill")
        Spacer()
        Text("缓存命中 \(metrics.cacheRatio.formatted(.percent.precision(.fractionLength(0))))")
          .foregroundStyle(.teal)
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
    .padding(14)
    .oplMenuBarCard(tint: .cyan, isHero: true, cornerRadius: 14)
  }

  private var fuelSection: some View {
    OPLMenuBarCollapsibleSection(
      title: "燃料与配额",
      systemImage: "gauge.with.dots.needle.67percent",
      summary: fuelSummaryText,
      iconTint: .blue,
      cardStyle: true,
      attentionOnlyDot: true,
      isExpanded: $ui.fuelExpanded
    ) {
      VStack(alignment: .leading, spacing: 8) {
        if let gw = store.gatewaySnapshot, gw.signedIn {
          HStack {
            Label("模型网关", systemImage: "key.radiowaves.forward")
              .font(.caption.weight(.semibold))
            Spacer()
            if let bal = gw.formattedBalance {
              Text("余额 \(bal)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(Color.accentColor)
            }
            if let today = gw.todayCost {
              let sym = gw.balanceCurrency.uppercased() == "CNY" ? "¥" : "$"
              Text(String(format: "· 今日 %@%.2f", sym, today))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
          }
          .padding(8)
          .background(
            .quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }

        ForEach(store.fuelStatuses) { item in
          standaloneFuelRow(item)
        }
      }
    }
  }

  private func standaloneFuelRow(_ item: AgentFuelStatus) -> some View {
    let badgeText: String
    switch item.billingMode {
    case .oplGatewayAPIKey: badgeText = "Gateway 密钥池"
    case .officialSubscription: badgeText = "官方订阅窗口"
    case .customAPIKey: badgeText = "自定义 API Key"
    case .unconfigured: badgeText = "未配置"
    }

    let hasSubscriptionGauges = item.primaryWindow != nil || item.secondaryWindow != nil

    return VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        Text(item.displayName)
          .font(.caption.weight(.semibold))
        Text(badgeText)
          .font(.caption2.weight(.medium))
          .foregroundStyle(item.billingMode == .oplGatewayAPIKey ? Color.accentColor : .secondary)
          .padding(.horizontal, 6)
          .padding(.vertical, 1)
          .background(.quaternary, in: Capsule())
        Spacer()
        if item.providerID == FuelProviderID.geminiApp, store.geminiAppActiveTasks > 0 {
          Text("\(store.geminiAppActiveTasks) 活跃任务")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        } else if item.backupSubscriptionAvailable && !hasSubscriptionGauges {
          Text("含订阅备份")
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
      }

      switch item.billingMode {
      case .oplGatewayAPIKey:
        if let slug = item.gatewayGroupSlug,
          let grp = store.gatewaySnapshot?.groupQuotas.first(where: {
            $0.groupSlug.lowercased() == slug.lowercased()
          })
        {
          HStack(spacing: 4) {
            Text(grp.maskedKey)
              .font(.caption2.monospaced())
            if let rem = grp.remainingQuotaUSD, !grp.unlimited {
              Text(String(format: "· 密钥余量 $%.2f", rem))
                .font(.caption2.monospacedDigit())
            } else {
              Text("· 共享网关账户余额")
                .font(.caption2)
            }
          }
          .foregroundStyle(.secondary)
        } else {
          Text(item.accountOrEndpointLabel ?? "已路由至 模型网关")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        if let w1 = item.primaryWindow {
          subscriptionBar(w1)
        }
        if let w2 = item.secondaryWindow {
          subscriptionBar(w2)
        }

      case .officialSubscription:
        if let w1 = item.primaryWindow {
          subscriptionBar(w1)
        }
        if let w2 = item.secondaryWindow {
          subscriptionBar(w2)
        }
        if !hasSubscriptionGauges {
          Text(item.accountOrEndpointLabel ?? "官方订阅就绪")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }

      case .customAPIKey:
        Text(item.accountOrEndpointLabel ?? "自定义第三方 API Key")
          .font(.caption2)
          .foregroundStyle(.secondary)
        if let w1 = item.primaryWindow {
          subscriptionBar(w1)
        }
        if let w2 = item.secondaryWindow {
          subscriptionBar(w2)
        }

      case .unconfigured:
        Text("尚未配置有效凭证")
          .font(.caption2)
          .foregroundStyle(.tertiary)
      }
    }
    .padding(8)
    .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
  }

  private func subscriptionBar(_ win: SubscriptionRateWindow) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack {
        Text(win.label)
          .font(.caption2)
          .foregroundStyle(.secondary)
        Spacer()
        Text("剩余 \(Int(round(win.remainingPercent)))%")
          .font(.caption2.weight(.medium).monospacedDigit())
        if let hint = win.resetHint, !hint.isEmpty {
          Text("· \(hint)")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }
      ProgressView(value: win.remainingPercent, total: 100)
        .controlSize(.small)
        .tint(
          win.remainingPercent < 15 ? .red : (win.remainingPercent < 35 ? .orange : .accentColor))
    }
  }

  private var fuelSummaryText: String {
    if let gw = store.gatewaySnapshot, let bal = gw.formattedBalance {
      return "Gateway \(bal)"
    }
    if let firstSub = store.fuelStatuses.first(where: { $0.billingMode == .officialSubscription }),
      let w1 = firstSub.primaryWindow
    {
      return "\(firstSub.displayName) 剩余 \(Int(round(w1.remainingPercent)))%"
    }
    return "\(store.fuelStatuses.count) 项计费源"
  }

  private var sourcesSection: some View {
    OPLMenuBarCollapsibleSection(
      title: "数据源",
      systemImage: "square.stack.3d.up.fill",
      summary: sourcesSummaryText,
      iconTint: .cyan,
      cardStyle: true,
      attentionOnlyDot: true,
      isExpanded: $ui.sourcesExpanded
    ) {
      VStack(alignment: .leading, spacing: 10) {
        ForEach(UsageSourceKind.allCases) { source in
          sourceRow(for: source)
        }
      }
    }
  }

  private func sourceRow(for source: UsageSourceKind) -> some View {
    let breakdown = store.breakdown(for: source)
    let enabled = store.isSourceEnabled(source)
    let status = breakdown?.snapshot.status ?? .ready
    let sourceMetrics = breakdown.map { store.selectedWindow.metrics(from: $0.snapshot) }
    let activeSessions = breakdown?.snapshot.activeSessions ?? 0

    return HStack(spacing: 10) {
      Circle()
        .fill(sourceStatusColor(enabled: enabled, status: status))
        .frame(width: 7, height: 7)

      VStack(alignment: .leading, spacing: 2) {
        Text(source.displayName)
          .font(.subheadline.weight(.medium))
        Text(
          sourceStatusLabel(
            enabled: enabled,
            status: status,
            activeSessions: activeSessions
          )
        )
        .font(.caption2)
        .foregroundStyle(.secondary)
      }

      Spacer()

      Text(sourceRateText(enabled: enabled, status: status, metrics: sourceMetrics))
        .font(.subheadline.weight(.semibold))
        .monospacedDigit()
        .foregroundStyle(enabled && status == .ready ? .primary : .secondary)

      Toggle(
        source.displayName,
        isOn: Binding(
          get: { store.isSourceEnabled(source) },
          set: { isOn in store.setSourceEnabled(isOn, for: source) }
        )
      )
      .labelsHidden()
      .toggleStyle(.switch)
      .controlSize(.small)
    }
  }

  private var footer: some View {
    OPLMenuBarFooter(
      updater: updater,
      appName: OPLFleetAgentProtocol.productName,
      errorMessage: store.settingsError,
      onQuit: store.quit
    ) {
      HStack(spacing: 12) {
        Picker(
          "自动刷新",
          selection: Binding(
            get: { store.refreshCadence },
            set: { cadence in store.setRefreshCadence(cadence) }
          )
        ) {
          ForEach(RefreshCadence.allCases) { cadence in
            Text(cadence.label).tag(cadence)
          }
        }
        .pickerStyle(.menu)
        .controlSize(.small)
        .fixedSize()

        Toggle(
          "登录时启动",
          isOn: Binding(
            get: { store.launchAtLoginEnabled },
            set: { enabled in store.setLaunchAtLogin(enabled) }
          )
        )
        .toggleStyle(.switch)
        .controlSize(.small)
      }
    } moreMenu: {
      Toggle(
        "合并舰队组件为单状态栏图标",
        isOn: Binding(
          get: { store.bridgeCooperationEnabled },
          set: { store.setBridgeCooperationEnabled($0) }
        )
      )
      if store.gatewaySnapshot != nil {
        Button("打开 Gateway 配置…", action: store.openGatewayConfigurator)
      }
    }
  }

  private var settings: some View {
    OPLMenuBarCollapsibleSection(
      title: OPLFleetAgentProtocol.gatewayShortName,
      systemImage: "display.2",
      summary: store.ambientConnection.label,
      statusColor: ambientStatusColor,
      iconTint: .teal,
      cardStyle: true,
      attentionOnlyDot: true,
      isExpanded: $ui.settingsExpanded
    ) {
      ambientSettings
    }
  }

  private var ambientSettings: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        Toggle(
          "发送聚合指标",
          isOn: Binding(
            get: { store.ambientEnabled },
            set: { enabled in store.setAmbientEnabled(enabled) }
          )
        )
        .toggleStyle(.switch)
        .controlSize(.small)

        Spacer()

        Toggle(
          "自动发现",
          isOn: Binding(
            get: { store.ambientAutoDiscover },
            set: { enabled in store.setAmbientAutoDiscover(enabled) }
          )
        )
        .toggleStyle(.switch)
        .controlSize(.small)
        .disabled(!store.ambientEnabled)

        Button(action: store.rediscoverAmbientOps) {
          Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90")
        }
        .buttonStyle(.borderless)
        .disabled(!store.ambientEnabled || !store.ambientAutoDiscover)
        .help("重新发现 \(OPLFleetAgentProtocol.gatewayProductName)")
      }

      if store.ambientEnabled && !store.ambientAutoDiscover {
        TextField(
          "192.168.50.20 或 opl-fleet-gateway.local",
          text: Binding(
            get: { store.ambientManualURL },
            set: { value in store.setAmbientManualURL(value) }
          )
        )
        .textFieldStyle(.roundedBorder)
        .font(.caption.monospaced())
      } else if let endpoint = store.ambientConnection.endpoint {
        Text(endpoint.absoluteString)
          .font(.caption2.monospaced())
          .foregroundStyle(.tertiary)
          .lineLimit(1)
          .truncationMode(.middle)
      }

      if store.ambientConnection.pairingApprovalURL != nil {
        Button(action: store.openAmbientPairingApproval) {
          Label("打开配对批准页", systemImage: "checkmark.shield")
        }
        .controlSize(.small)
      }

      HStack {
        Label("宠物", systemImage: "bird")
          .font(.caption)
          .foregroundStyle(.secondary)
        Spacer()
        Picker(
          "宠物",
          selection: Binding(
            get: { store.ambientPet },
            set: { pet in store.setAmbientPet(pet) }
          )
        ) {
          ForEach(AmbientOpsPetChoice.allCases) { pet in
            Text(pet.label).tag(pet)
          }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .controlSize(.small)
      }
      .disabled(!store.ambientEnabled)

      HStack(spacing: 8) {
        Label("节点 ID", systemImage: "tag")
          .font(.caption)
          .foregroundStyle(.secondary)
        Spacer()
        Text(store.ambientMachineID)
          .font(.caption2.monospaced())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
          .textSelection(.enabled)
        if store.ambientMachineID != store.defaultAmbientMachineID {
          Button("同步") {
            store.resetAmbientMachineID()
          }
          .buttonStyle(.borderless)
          .controlSize(.mini)
          .help("同步为当前本机名（\(store.defaultAmbientMachineID)）")
        }
      }
    }
  }

  private var ambientStatusColor: Color {
    if store.ambientConnection.isLive { return .green }
    switch store.ambientConnection {
    case .failed:
      return .red
    case .disabled:
      return .secondary
    case .discovering, .ready, .pairing, .pushing:
      return .orange
    case .live:
      return .green
    }
  }

  private var statusText: String {
    if store.isRefreshing { return "读取中" }
    guard store.codexEnabled || store.antigravityEnabled else { return "未启用数据源" }
    switch store.snapshot.status {
    case .ready:
      return store.snapshot.malformedRelevantLines == 0 ? "就绪" : "部分记录无法解析"
    case .sessionsDirectoryMissing:
      return "未找到会话目录"
    case .readFailed:
      return "读取失败"
    }
  }

  private var statusColor: Color {
    if store.isRefreshing { return .blue }
    guard store.codexEnabled || store.antigravityEnabled else { return .secondary }
    switch store.snapshot.status {
    case .ready:
      return store.snapshot.malformedRelevantLines == 0 ? .green : .orange
    case .sessionsDirectoryMissing:
      return .orange
    case .readFailed:
      return .red
    }
  }

  private var sourcesSummaryText: String {
    let enabledSources = UsageSourceKind.allCases.filter { store.isSourceEnabled($0) }
    guard !enabledSources.isEmpty else { return "已全部关闭" }
    if enabledSources.count == 1, let only = enabledSources.first {
      let breakdown = store.breakdown(for: only)
      let status = breakdown?.snapshot.status ?? .ready
      guard status == .ready, let snapshot = breakdown?.snapshot else {
        return "仅 \(only.displayName)"
      }
      let rate = RateFormatter.compact(
        store.selectedWindow.metrics(from: snapshot).tokensPerSecond
      )
      return "仅 \(only.displayName) · \(rate) t/s"
    }
    return enabledSources.map { source in
      let breakdown = store.breakdown(for: source)
      let status = breakdown?.snapshot.status ?? .ready
      guard status == .ready, let snapshot = breakdown?.snapshot else {
        return "\(source.displayName) --"
      }
      let rate = RateFormatter.compact(
        store.selectedWindow.metrics(from: snapshot).tokensPerSecond
      )
      return "\(source.displayName) \(rate)"
    }.joined(separator: " · ")
  }

  private func sourceStatusLabel(
    enabled: Bool,
    status: CollectionStatus,
    activeSessions: Int
  ) -> String {
    guard enabled else { return "已关闭" }
    switch status {
    case .ready:
      return "\(activeSessions) 活跃"
    case .sessionsDirectoryMissing:
      return "未找到目录"
    case .readFailed:
      return "读取失败"
    }
  }

  private func sourceStatusColor(enabled: Bool, status: CollectionStatus) -> Color {
    guard enabled else { return .secondary }
    switch status {
    case .ready:
      return .green
    case .sessionsDirectoryMissing:
      return .orange
    case .readFailed:
      return .red
    }
  }

  private func sourceRateText(
    enabled: Bool,
    status: CollectionStatus,
    metrics: WindowMetrics?
  ) -> String {
    guard enabled, status == .ready, let metrics else { return "-- t/s" }
    return "\(RateFormatter.compact(metrics.tokensPerSecond)) t/s"
  }
}

private struct RateColumn: View {
  let title: String
  let value: Double
  let color: Color

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 5) {
        Circle()
          .fill(color)
          .frame(width: 5, height: 5)
        Text(title)
          .foregroundStyle(.secondary)
      }
      .font(.caption)

      Text(RateFormatter.compact(value))
        .font(.subheadline.weight(.semibold))
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.75)
      Text("token/s")
        .font(.caption2)
        .foregroundStyle(.tertiary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }
}

private struct HeaderIconButton: View {
  let systemName: String
  let help: String
  var isDisabled = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: systemName)
        .font(.system(size: 14, weight: .medium))
        .frame(width: 24, height: 24)
        .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .foregroundStyle(.secondary)
    .disabled(isDisabled)
    .help(help)
  }
}
