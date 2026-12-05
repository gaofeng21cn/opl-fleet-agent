import AppKit
import OPLFleetAgentCore
import OPLFleetBridgeKit
import OPLMacMenuBarKit
import SwiftUI

struct AgentPopoverContainerView: View {
  @ObservedObject var store: MonitorStore
  @ObservedObject var updater: AppUpdater

  var body: some View {
    if store.bridgeState.isUnifiedBridgeMode {
      FleetBridgeUnifiedPopover(
        state: store.bridgeState,
        selectedTab: $store.bridgeSelectedTab,
        updater: updater,
        appName: OPLFleetAgentProtocol.productName,
        notificationsEnabled: store.fleetNotificationsEnabled,
        onSendAction: { cmd in store.sendBridgeAction(cmd) },
        onToggleCooperation: { enabled in store.setBridgeCooperationEnabled(enabled) },
        onSelectStripMode: { mode in store.setBridgeStripMode(mode) },
        onToggleNotifications: { enabled in store.setFleetNotificationsEnabled(enabled) },
        onRefresh: { Task { await store.refresh() } },
        onQuit: { store.quit() }
      ) {
        Button("打开 Codex 会话目录", action: store.openSessionsDirectory)
        Button("打开 Antigravity 会话目录", action: store.openAntigravityDirectory)
        Button("打开 Gateway 配置…", action: store.openGatewayConfigurator)
      }
    } else {
      MonitorPanel()
        .environmentObject(store)
        .environmentObject(updater)
        .oplMenuBarSurface()
    }
  }
}

@main
@MainActor
struct OPLFleetAgentApp: App {
  @NSApplicationDelegateAdaptor(OPLFleetAgentAppDelegate.self) private var appDelegate
  @StateObject private var store: MonitorStore
  @StateObject private var updater: AppUpdater

  init() {
    ProcessInfo.processInfo.disableAutomaticTermination("OPL Fleet Agent background telemetry")
    ProcessInfo.processInfo.disableSuddenTermination()
    let store = MonitorStore()
    let updater = AppUpdater()
    _store = StateObject(wrappedValue: store)
    _updater = StateObject(wrappedValue: updater)
    appDelegate.configure(store: store, updater: updater)
    store.start()
  }

  var body: some Scene {
    Settings {
      EmptyView()
    }
  }
}
