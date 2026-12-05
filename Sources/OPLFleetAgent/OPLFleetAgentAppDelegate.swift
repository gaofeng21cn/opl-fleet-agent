import AppKit
import Combine
import OPLFleetAgentCore
import OPLFleetBridgeKit
import OPLMacMenuBarKit
import SwiftUI

@MainActor
final class OPLFleetAgentAppDelegate: NSObject, NSApplicationDelegate {
  private var store: MonitorStore?
  private var updater: AppUpdater?
  private var previewWindow: NSWindow?
  private var statusItem: NSStatusItem?
  private let popover = NSPopover()
  private var cancellables: Set<AnyCancellable> = []

  func configure(store: MonitorStore, updater: AppUpdater) {
    self.store = store
    self.updater = updater
    updater.onStateChange = { [weak self] in
      self?.syncStatusItemAppearance()
    }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    ProcessInfo.processInfo.disableAutomaticTermination("OPL Fleet Agent background telemetry")
    ProcessInfo.processInfo.disableSuddenTermination()
    NSApp.setActivationPolicy(.accessory)

    guard let store, let updater else { return }

    if ProcessInfo.processInfo.arguments.contains("--preview-window") {
      let panel = MonitorPanel()
        .environmentObject(store)
        .environmentObject(updater)
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 380, height: 520),
        styleMask: [.titled, .closable],
        backing: .buffered,
        defer: false
      )
      window.title = OPLFleetAgentProtocol.productName
      window.contentView = NSHostingView(rootView: panel)
      window.center()
      window.makeKeyAndOrderFront(nil)
      previewWindow = window
      NSApplication.shared.activate(ignoringOtherApps: true)
      return
    }

    setupStatusItemAndPopover(store: store, updater: updater)
  }

  private func setupStatusItemAndPopover(store: MonitorStore, updater: AppUpdater) {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    if let button = item.button {
      button.target = self
      button.action = #selector(statusItemClicked(_:))
      button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }
    statusItem = item

    popover.behavior = .transient
    popover.animates = true
    popover.contentViewController = OPLPopoverSizingHostingController(
      rootView: AgentPopoverContainerView(store: store, updater: updater),
      popover: popover
    )

    Publishers.CombineLatest3(
      store.$bridgeState,
      store.$snapshot,
      store.$selectedWindow
    )
    .receive(on: RunLoop.main)
    .sink { [weak self] _, _, _ in
      self?.syncStatusItemAppearance()
    }
    .store(in: &cancellables)

    syncStatusItemAppearance()
  }

  private func syncStatusItemAppearance() {
    guard let store, let updater, let item = statusItem else { return }
    let visible = store.shouldInsertMenuBarItem
    if !visible && popover.isShown {
      popover.performClose(nil)
    }
    item.isVisible = visible
    guard visible, let button = item.button else { return }

    let symbolName: String
    let titleText: String
    if store.bridgeState.isUnifiedBridgeMode {
      symbolName = store.bridgeState.hasAttentionWarning
        ? "exclamationmark.triangle.fill"
        : store.bridgeState.statusSymbolName
      titleText = store.bridgeState.stripText
      button.toolTip = updater.tooltip(base: "OPL Fleet Bridge · \(titleText)")
    } else {
      symbolName = "waveform.path.ecg"
      titleText = store.menuBarTitle
      button.toolTip = updater.tooltip(
        base: "Token throughput, \(store.selectedWindow.rawValue), \(titleText)"
      )
    }

    let baseCfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
    if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: OPLFleetAgentProtocol.productName)?
      .withSymbolConfiguration(baseCfg)
    {
      img.isTemplate = true
      button.image = OPLMenuBarUpdateBadge.badgedImage(
        base: img,
        hasUpdate: updater.hasAvailableUpdate
      )
    }
    button.imagePosition = titleText.isEmpty ? .imageOnly : .imageLeading
    button.title = titleText.isEmpty ? "" : " \(titleText)"
  }

  @objc private func statusItemClicked(_ sender: AnyObject?) {
    if popover.isShown {
      popover.performClose(nil)
    } else if let button = statusItem?.button {
      let currentStore = self.store
      Task { await currentStore?.refresh() }
      popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
      NSApp.activate(ignoringOtherApps: true)
    }
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if let store, !store.shouldInsertMenuBarItem {
      store.requestLeaderOpenPopover(tab: .fuel)
      return true
    }
    syncStatusItemAppearance()
    if let button = statusItem?.button, !popover.isShown {
      popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
      NSApp.activate(ignoringOtherApps: true)
    }
    return true
  }

  func applicationWillTerminate(_ notification: Notification) {
    store?.stop()
  }
}
