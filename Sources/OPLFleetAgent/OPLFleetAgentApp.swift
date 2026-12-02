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
    MenuBarExtra {
      MonitorPanel()
        .environmentObject(store)
        .environmentObject(updater)
        .oplMenuBarSurface()
    } label: {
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
    .menuBarExtraStyle(.window)
  }
}
