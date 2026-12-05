import OPLFleetAgentCore
import OPLFleetBridgeKit
import OPLMacMenuBarKit
import SwiftUI

@main
@MainActor
struct OPLFleetAgentApp: App {
  @NSApplicationDelegateAdaptor(OPLFleetAgentAppDelegate.self) private var appDelegate
  @StateObject private var store: MonitorStore
  @StateObject private var updater: AppUpdater

  init() {
    let store = MonitorStore()
    let updater = AppUpdater()
    _store = StateObject(wrappedValue: store)
    _updater = StateObject(wrappedValue: updater)
    appDelegate.configure(store: store, updater: updater)
    store.start()
  }

  var body: some Scene {
    MenuBarExtra(
      isInserted: Binding(
        get: { store.shouldInsertMenuBarItem },
        set: { inserted in
          if !inserted {
            store.setBridgeCooperationEnabled(true)
          } else {
            store.revealStandaloneMenuBarIcon()
          }
        }
      )
    ) {
      if store.bridgeState.isUnifiedBridgeMode {
        FleetBridgeUnifiedPopover(
          state: store.bridgeState,
          selectedTab: $store.bridgeSelectedTab,
          updater: updater,
          appName: OPLFleetAgentProtocol.productName,
          notificationsEnabled: store.fleetNotificationsEnabled,
          onSendAction: { cmd in store.sendBridgeAction(cmd) },
          onToggleCooperation: { enabled in store.setBridgeCooperationEnabled(enabled) },
          onToggleNotifications: { enabled in store.setFleetNotificationsEnabled(enabled) },
          onRefresh: { Task { await store.refresh() } },
          onQuit: { store.quit() }
        ) {
          Button("打开 Codex 会话目录", action: store.openSessionsDirectory)
          Button("打开 Antigravity 会话目录", action: store.openAntigravityDirectory)
          if store.gatewaySnapshot != nil {
            Button("打开 Gateway 配置…", action: store.openGatewayConfigurator)
          }
        }
      } else {
        MonitorPanel()
          .environmentObject(store)
          .environmentObject(updater)
          .oplMenuBarSurface()
      }
    } label: {
      if store.bridgeState.isUnifiedBridgeMode {
        FleetBridgeStripLabel(
          symbolName: store.bridgeState.statusSymbolName,
          stripText: store.bridgeState.stripText,
          hasUpdate: updater.hasAvailableUpdate,
          hasWarning: store.bridgeState.hasAttentionWarning
        )
        .accessibilityLabel(
          updater.tooltip(
            base: "OPL Fleet Bridge · \(store.bridgeState.stripText)"
          )
        )
      } else {
        OPLMenuBarBadgedLabel(hasUpdate: updater.hasAvailableUpdate) {
          HStack(spacing: 4) {
            Image(systemName: "waveform.path.ecg")
            Text(store.menuBarTitle)
              .monospacedDigit()
          }
        }
        .accessibilityLabel(
          updater.tooltip(
            base: "Token throughput, \(store.selectedWindow.rawValue), \(store.menuBarTitle)"
          )
        )
      }
    }
    .menuBarExtraStyle(.window)
  }
}
