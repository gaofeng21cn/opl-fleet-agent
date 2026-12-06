import AppKit
import OPLFleetAgentCore
import OPLFleetBridgeKit
import ServiceManagement
import SwiftUI

@MainActor
final class MonitorStore: ObservableObject {
  @Published private(set) var snapshot: UsageSnapshot
  @Published private(set) var sourceBreakdowns: [UsageSourceBreakdown]
  @Published private(set) var codexEnabled: Bool
  @Published private(set) var antigravityEnabled: Bool
  @Published private(set) var isRefreshing = false
  @Published private(set) var launchAtLoginEnabled = false
  @Published private(set) var selectedWindow: MetricWindow
  @Published private(set) var refreshCadence: RefreshCadence
  @Published private(set) var settingsError: String?
  @Published private(set) var ambientEnabled: Bool
  @Published private(set) var ambientAutoDiscover: Bool
  @Published private(set) var ambientManualURL: String
  @Published private(set) var ambientPet: AmbientOpsPetChoice
  @Published private(set) var ambientMachineID: String
  @Published private(set) var ambientConnection: AmbientOpsConnectionState = .disabled

  @Published private(set) var fuelStatuses: [AgentFuelStatus] = []
  @Published private(set) var geminiAppActiveTasks: Int = 0
  @Published private(set) var gatewaySnapshot: FleetGatewaySlotPayload?
  @Published private(set) var bridgeState: FleetBridgeState
  @Published private(set) var bridgeCooperationEnabled: Bool
  @Published var bridgeSelectedTab: FleetBridgeTab = .fuel
  @Published var fleetNotificationsEnabled: Bool

  let sessionsURL: URL
  let antigravityBrainRoots: [URL]

  private let userDefaults: UserDefaults
  private let enableGatewayIntegration: Bool
  private let enableFleetBridgeIntegration: Bool
  private let fleetBridgeBus: FleetBridgeBus
  private let fuelCollector: DualTrackFuelCollector
  private let scanner: MultiSourceSessionScanner
  private let ambientPetCatalog: AmbientOpsPetAssetCatalog
  private let hardwareFingerprint: String?
  private let hostNameProvider: @Sendable () -> String
  private let observationStore = AmbientOpsMachineObservationStore()
  private let ambientDiscovery = AmbientOpsDiscovery()
  private let ambientKeychain: AmbientOpsKeychain
  private let gatewayStatusClient: AmbientOpsGatewayStatusClient
  private var ambientConflictDetector = AmbientOpsIdentityConflictDetector()
  private var runtimeIdentityMigrationCount = 0
  private var pendingRefresh = false
  private var refreshLoop: Task<Void, Never>?
  private var bridgeWatcher: FleetBridgeDirectoryWatcher?
  private var bridgeHeartbeatLoop: Task<Void, Never>?
  private var ambientPushTask: Task<Void, Never>?
  private var ambientRetryTask: Task<Void, Never>?
  private var ambientFailureCount = 0
  private var ambientBearerTokenRejected = false
  private var ambientService: AmbientOpsService?
  private var ambientPairingSession: AmbientOpsPairingSession?
  private var ambientPairingEndpoint: URL?
  private var openedAmbientPairingRequestID: String?
  private var lastObservedSnapshot: AmbientOpsAgentSnapshot?
  private var latestObservation: AmbientOpsMachineObservation?
  private var antigravityDesktopSnapshot: UsageSnapshot?
  private var antigravityCLISnapshot: UsageSnapshot?
  private var lastPublishedAgentPayload: FleetAgentSlotPayload?
  private var directServer: AmbientOpsDirectServer?
  private var hostTelemetry = HostTelemetrySampler()
  private let crommaSessionCounter = CrommaCodeSessionCounter(
    sessionsFileURL: CrommaCodeSessionCounter.defaultSessionsFileURL())
  private let geminiAppTaskCounter: GeminiAppTaskSessionCounter
  private var ambientPetTracker = AmbientOpsPetTracker()

  private static let selectedWindowDefaultsKey = "selectedMetricWindow"
  private static let refreshCadenceDefaultsKey = "refreshCadenceSeconds"
  private static let ambientEnabledDefaultsKey = "ambientOpsEnabled"
  private static let ambientAutoDiscoverDefaultsKey = "ambientOpsAutoDiscover"
  private static let ambientManualURLDefaultsKey = "ambientOpsManualURL"
  private static let ambientInstanceIDDefaultsKey = "ambientOpsInstanceID"
  private static let ambientPetDefaultsKey = "ambientOpsPet"

  init(
    codexHome: URL = SessionScanner.defaultCodexHome(),
    antigravityBrainRoots: [URL] = AntigravitySessionScanner.defaultBrainRoots(),
    geminiTasksURL: URL? = nil,
    userDefaults: UserDefaults = .standard,
    enableGatewayIntegration: Bool = true,
    enableFleetBridgeIntegration: Bool? = nil,
    fleetBridgeBus: FleetBridgeBus = FleetBridgeBus(),
    fuelCollector: DualTrackFuelCollector? = nil,
    hardwareFingerprint: String? = AmbientOpsMachineIdentity.currentHardwareFingerprint(),
    hostNameProvider: @escaping @Sendable () -> String = {
      Host.current().localizedName ?? ProcessInfo.processInfo.hostName
    },
    ambientKeychain: AmbientOpsKeychain? = nil,
    gatewayStatusClient: AmbientOpsGatewayStatusClient = AmbientOpsGatewayStatusClient()
  ) {
    self.userDefaults = userDefaults
    self.enableGatewayIntegration = enableGatewayIntegration
    self.enableFleetBridgeIntegration = enableFleetBridgeIntegration ?? enableGatewayIntegration
    self.fleetBridgeBus = fleetBridgeBus
    self.fuelCollector = fuelCollector ?? DualTrackFuelCollector(codexHome: codexHome)
    self.geminiAppTaskCounter = GeminiAppTaskSessionCounter(
      tasksRootURL: geminiTasksURL ?? GeminiAppTaskSessionCounter.defaultTasksRootURL()
    )
    self.hardwareFingerprint = hardwareFingerprint
    self.hostNameProvider = hostNameProvider
    let resolvedKeychain = ambientKeychain ?? AmbientOpsKeychain()
    self.ambientKeychain = resolvedKeychain
    self.gatewayStatusClient = gatewayStatusClient

    let sharedPrefs = fleetBridgeBus.readPreferences()
    self.bridgeCooperationEnabled = sharedPrefs.cooperationEnabled
    self.bridgeState = FleetBridgeElection.evaluate(
      selfSlot: .agent,
      cooperationEnabled: sharedPrefs.cooperationEnabled,
      stripMode: sharedPrefs.stripMode,
      slots: [:]
    )
    self.fleetNotificationsEnabled = FleetBridgeNotificationRouter.shared.notificationsEnabled

    let savedWindow = userDefaults.string(forKey: Self.selectedWindowDefaultsKey)
    let savedCadence = userDefaults.double(forKey: Self.refreshCadenceDefaultsKey)
    selectedWindow = savedWindow.flatMap(MetricWindow.init(rawValue:)) ?? .oneMinute
    refreshCadence = RefreshCadence(rawValue: savedCadence) ?? .fifteenSeconds
    let initialCodexEnabled =
      userDefaults.object(forKey: UsageSourceConfiguration.codexEnabledDefaultsKey) as? Bool
      ?? true
    let initialAntigravityEnabled =
      userDefaults.object(forKey: UsageSourceConfiguration.antigravityEnabledDefaultsKey)
      as? Bool ?? true
    codexEnabled = initialCodexEnabled
    antigravityEnabled = initialAntigravityEnabled
    ambientEnabled =
      userDefaults.object(forKey: Self.ambientEnabledDefaultsKey) as? Bool ?? true
    ambientAutoDiscover =
      userDefaults.object(forKey: Self.ambientAutoDiscoverDefaultsKey) as? Bool ?? true
    ambientManualURL =
      userDefaults.string(forKey: Self.ambientManualURLDefaultsKey) ?? ""
    ambientPet = AmbientOpsPetChoice(
      savedValue: userDefaults.string(forKey: Self.ambientPetDefaultsKey))
    let identityResolution = AmbientOpsMachineIdentity.resolvePersistedMachineID(
      savedMachineID: userDefaults.string(forKey: AmbientOpsMachineIdentity.machineIDDefaultsKey),
      savedHardwareFingerprint: userDefaults.string(
        forKey: AmbientOpsMachineIdentity.hardwareFingerprintDefaultsKey),
      currentHardwareFingerprint: hardwareFingerprint,
      hostName: hostNameProvider()
    )
    ambientMachineID = identityResolution.machineID
    if identityResolution.shouldPersist {
      userDefaults.set(
        identityResolution.machineID, forKey: AmbientOpsMachineIdentity.machineIDDefaultsKey)
      if let fingerprint = identityResolution.hardwareFingerprint {
        userDefaults.set(
          fingerprint, forKey: AmbientOpsMachineIdentity.hardwareFingerprintDefaultsKey)
      }
    }
    if identityResolution.migratedFromAnotherHost, enableGatewayIntegration {
      try? resolvedKeychain.resetDeviceKey()
    }
    let configuration = UsageSourceConfiguration(
      codexEnabled: initialCodexEnabled,
      antigravityEnabled: initialAntigravityEnabled,
      codexHome: codexHome,
      antigravityBrainRoots: antigravityBrainRoots
    )
    scanner = MultiSourceSessionScanner(configuration: configuration)
    ambientPetCatalog = AmbientOpsPetAssetCatalog(codexHome: codexHome)
    sessionsURL = codexHome.appendingPathComponent("sessions", isDirectory: true)
    self.antigravityBrainRoots = configuration.antigravityBrainRoots
    let initialMulti = MultiSourceUsageSnapshot.empty(
      at: Date(),
      codexEnabled: initialCodexEnabled,
      antigravityEnabled: initialAntigravityEnabled,
      status: .ready
    )
    snapshot = initialMulti.combined
    sourceBreakdowns = initialMulti.sources
    let resolvedHostName = hostNameProvider()
    let initialMachineName =
      resolvedHostName.isEmpty ? identityResolution.machineID : resolvedHostName
    if enableGatewayIntegration,
      let identity = try? AmbientOpsMachineIdentity(
        machineID: identityResolution.machineID,
        machineName: initialMachineName,
        platform: "macOS"
      )
    {
      directServer = AmbientOpsDirectServer(
        observationStore: observationStore,
        identity: identity,
        serverVersion: Bundle.main.object(
          forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? "dev"
      )
      refreshLaunchAtLoginStatus()
      configureAmbientDiscovery()
    }
  }

  var defaultAmbientMachineID: String {
    AmbientOpsMachineIdentity.defaultLocalMachineID(hostName: hostNameProvider())
  }

  var shouldInsertMenuBarItem: Bool {
    guard enableFleetBridgeIntegration else { return true }
    return bridgeState.shouldShowStatusItem
  }

  private func currentLocalIdentity(for machineID: String? = nil) -> AmbientOpsMachineIdentity? {
    let resolvedID = machineID ?? ambientMachineID
    let hostName = hostNameProvider()
    return try? AmbientOpsMachineIdentity(
      machineID: resolvedID,
      machineName: hostName.isEmpty ? resolvedID : hostName,
      platform: "macOS"
    )
  }

  var menuBarTitle: String {
    guard codexEnabled || antigravityEnabled, snapshot.status == .ready else { return "-- t/s" }
    let metrics = selectedWindow.metrics(from: snapshot)
    return "\(RateFormatter.compact(metrics.tokensPerSecond)) t/s"
  }

  func isSourceEnabled(_ source: UsageSourceKind) -> Bool {
    switch source {
    case .codex:
      codexEnabled
    case .antigravity:
      antigravityEnabled
    }
  }

  func breakdown(for source: UsageSourceKind) -> UsageSourceBreakdown? {
    sourceBreakdowns.first { $0.source == source }
  }

  func setSourceEnabled(_ enabled: Bool, for source: UsageSourceKind) {
    guard enabled != isSourceEnabled(source) else { return }
    switch source {
    case .codex:
      codexEnabled = enabled
      userDefaults.set(enabled, forKey: UsageSourceConfiguration.codexEnabledDefaultsKey)
    case .antigravity:
      antigravityEnabled = enabled
      userDefaults.set(enabled, forKey: UsageSourceConfiguration.antigravityEnabledDefaultsKey)
    }
    Task {
      await scanner.setEnabled(enabled, for: source)
      await refresh()
    }
  }

  func setBridgeCooperationEnabled(_ enabled: Bool) {
    bridgeCooperationEnabled = enabled
    var prefs = fleetBridgeBus.readPreferences()
    prefs.cooperationEnabled = enabled
    try? fleetBridgeBus.writePreferences(prefs)
    syncFleetBridgeHeartbeat()
  }

  func setBridgeStripMode(_ mode: FleetBridgeStripMode) {
    var prefs = fleetBridgeBus.readPreferences()
    prefs.stripMode = mode
    try? fleetBridgeBus.writePreferences(prefs)
    syncFleetBridgeHeartbeat()
  }

  func requestLeaderOpenPopover(tab: FleetBridgeTab) {
    let target = bridgeState.leaderSlot
    guard target != .agent else { return }
    try? fleetBridgeBus.enqueueAction(
      FleetBridgeActionCommand(
        targetSlot: target,
        action: "open_bridge_popover",
        arguments: ["tab": tab.rawValue]
      )
    )
  }

  func revealStandaloneMenuBarIcon() {
    if !shouldInsertMenuBarItem {
      requestLeaderOpenPopover(tab: .fuel)
    }
  }

  func setFleetNotificationsEnabled(_ enabled: Bool) {
    FleetBridgeNotificationRouter.shared.notificationsEnabled = enabled
    fleetNotificationsEnabled = enabled
  }

  private var lastBridgePublishAt: Date = .distantPast

  func sendBridgeAction(_ command: FleetBridgeActionCommand) {
    if command.targetSlot == .agent {
      applyBridgeAction(command)
      updateBridgeAgentPayload(now: Date())
      return
    }
    try? fleetBridgeBus.enqueueAction(command)
    if command.action == "open_gateway_window" || command.action == "sign_in" {
      let activate = command.action == "open_gateway_window"
      if let url = NSWorkspace.shared.urlForApplication(
        withBundleIdentifier: "com.onepersonlab.codex-model-manager"
      ) {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = activate
        NSWorkspace.shared.openApplication(at: url, configuration: cfg)
      } else {
        launchInstalledApp(named: ["CodexModelManager.app"], activates: activate)
      }
    } else if command.action == "open_opl_app" || command.action == "open_flow_dashboard" {
      launchInstalledApp(named: ["One Person Lab.app"], activates: true)
    } else if command.action == "open_link_pairing" || command.action == "launch_link_app" {
      launchInstalledApp(named: ["OPL Fleet Link.app", "OPL Link.app"], activates: false)
    }
  }

  func openGatewayConfigurator() {
    sendBridgeAction(
      FleetBridgeActionCommand(targetSlot: .gateway, action: "open_gateway_window")
    )
  }

  private func launchInstalledApp(named candidates: [String], activates: Bool = true) {
    let appDir = "/" + "Applications"
    let searchRoots = [appDir, "\(NSHomeDirectory())/Applications"]
    let fm = FileManager.default
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.activates = activates
    for name in candidates {
      for root in searchRoots {
        let path = "\(root)/\(name)"
        if fm.fileExists(atPath: path) {
          NSWorkspace.shared.openApplication(
            at: URL(fileURLWithPath: path),
            configuration: cfg
          )
          return
        }
      }
    }
  }

  func start() {
    guard refreshLoop == nil else { return }
    if ambientEnabled {
      directServer?.start()
    } else {
      directServer?.stop()
    }
    if enableGatewayIntegration {
      refreshAmbientConfiguration()
    }
    // Publish initial slot synchronously so `agent.json` is immediately present on launch!
    updateBridgeAgentPayload(now: Date())
    scheduleRefreshLoop()
    scheduleBridgeHeartbeatLoopIfNeeded()
  }

  func stop() {
    refreshLoop?.cancel()
    refreshLoop = nil
    bridgeWatcher?.stop()
    bridgeWatcher = nil
    bridgeHeartbeatLoop?.cancel()
    bridgeHeartbeatLoop = nil
    ambientPushTask?.cancel()
    ambientPushTask = nil
    ambientRetryTask?.cancel()
    ambientRetryTask = nil
    directServer?.stop()
    ambientDiscovery.stop()
    if enableFleetBridgeIntegration {
      fleetBridgeBus.removeSlot(.agent)
    }
  }

  func setRefreshCadence(_ cadence: RefreshCadence) {
    guard cadence != refreshCadence else { return }
    refreshCadence = cadence
    userDefaults.set(cadence.rawValue, forKey: Self.refreshCadenceDefaultsKey)
    scheduleRefreshLoop()
    updateBridgeAgentPayload(now: Date())
  }

  func setMetricWindow(_ window: MetricWindow) {
    guard window != selectedWindow else { return }
    selectedWindow = window
    userDefaults.set(window.rawValue, forKey: Self.selectedWindowDefaultsKey)
    updateBridgeAgentPayload(now: Date())
  }

  private func scheduleRefreshLoop() {
    refreshLoop?.cancel()
    let cadence = refreshCadence
    refreshLoop = Task { [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        await self.refresh()
        try? await Task.sleep(for: .seconds(cadence.rawValue))
      }
    }
  }

  private func scheduleBridgeHeartbeatLoopIfNeeded() {
    guard enableFleetBridgeIntegration, bridgeHeartbeatLoop == nil else { return }
    bridgeWatcher = FleetBridgeDirectoryWatcher(bus: fleetBridgeBus) { [weak self] in
      self?.syncFleetBridgeHeartbeat(publishHeartbeat: false)
    }
    bridgeHeartbeatLoop = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(3))
        guard !Task.isCancelled, let self else { return }
        self.syncFleetBridgeHeartbeat()
      }
    }
  }

  private func applyBridgeAction(_ cmd: FleetBridgeActionCommand) {
    switch cmd.action {
    case "refresh_fuel":
      Task { await self.refresh() }
    case "set_metric_window":
      if let raw = cmd.arguments["window"], let win = MetricWindow(rawValue: raw) {
        setMetricWindow(win)
      }
    case "set_refresh_cadence":
      if let raw = cmd.arguments["seconds"], let sec = Double(raw),
        let cad = RefreshCadence(rawValue: sec)
      {
        setRefreshCadence(cad)
      }
    case "set_source_enabled":
      let enabled = cmd.arguments["enabled"] == "true"
      if let rawSource = cmd.arguments["source"], let src = UsageSourceKind(rawValue: rawSource) {
        setSourceEnabled(enabled, for: src)
      }
    case "open_codex_sessions":
      openSessionsDirectory()
    case "open_agy_sessions":
      openAntigravityDirectory()
    case "set_launch_at_login":
      setLaunchAtLogin(cmd.arguments["enabled"] == "true")
    case "set_ambient_enabled":
      setAmbientEnabled(cmd.arguments["enabled"] == "true")
    case "set_ambient_autodiscover":
      setAmbientAutoDiscover(cmd.arguments["enabled"] == "true")
    case "set_ambient_manual_url":
      if let url = cmd.arguments["url"] {
        setAmbientManualURL(url)
      }
    case "rediscover_ambient":
      rediscoverAmbientOps()
    case "open_ambient_pairing":
      openAmbientPairingApproval()
    case "set_ambient_pet":
      if let rawPet = cmd.arguments["pet"] {
        setAmbientPet(AmbientOpsPetChoice(savedValue: rawPet))
      }
    case "reset_ambient_machine_id":
      resetAmbientMachineID()
    default:
      break
    }
  }

  private func syncFleetBridgeHeartbeat(now: Date = Date(), publishHeartbeat: Bool = true) {
    guard enableFleetBridgeIntegration else { return }
    let prefs = fleetBridgeBus.readPreferences()
    if prefs.cooperationEnabled != bridgeCooperationEnabled {
      bridgeCooperationEnabled = prefs.cooperationEnabled
    }
    let actions = fleetBridgeBus.drainActions(for: .agent)
    for cmd in actions {
      applyBridgeAction(cmd)
    }
    if !actions.isEmpty {
      updateBridgeAgentPayload(now: now)
      return
    }

    if publishHeartbeat && now.timeIntervalSince(lastBridgePublishAt) >= 3 {
      if let payload = lastPublishedAgentPayload {
        try? fleetBridgeBus.publishSlot(
          FleetBridgeSlotEnvelope(
            slotId: .agent,
            appName: OPLFleetAgentProtocol.productName,
            updatedAt: now,
            agent: payload
          )
        )
        lastBridgePublishAt = now
      } else {
        updateBridgeAgentPayload(now: now)
        return
      }
    }

    let slots = fleetBridgeBus.readActiveSlots(now: now)
    gatewaySnapshot = slots[.gateway]?.gateway
    bridgeState = FleetBridgeElection.evaluate(
      selfSlot: .agent,
      cooperationEnabled: bridgeCooperationEnabled,
      stripMode: prefs.stripMode,
      slots: slots
    )
  }

  private func updateBridgeAgentPayload(
    now: Date,
    precollectedFuel: ([AgentFuelStatus], Int)? = nil
  ) {
    let initialSlots = enableFleetBridgeIntegration ? fleetBridgeBus.readActiveSlots(now: now) : [:]
    let gw = initialSlots[.gateway]?.gateway ?? fleetBridgeBus.readFallbackGatewayPayload()
    gatewaySnapshot = gw

    let collectedFuel: [AgentFuelStatus]
    let geminiTasks: Int
    if let precollectedFuel {
      collectedFuel = precollectedFuel.0
      geminiTasks = precollectedFuel.1
      fuelStatuses = collectedFuel
      geminiAppActiveTasks = geminiTasks
    } else {
      collectedFuel = fuelStatuses
      geminiTasks = geminiAppActiveTasks
    }

    let metrics = selectedWindow.metrics(from: snapshot)
    let codexSnap = breakdown(for: .codex)?.snapshot
    let agySnap = breakdown(for: .antigravity)?.snapshot
    let agyDesktopSnap = antigravityDesktopSnapshot ?? agySnap
    let agyCLISnap = antigravityCLISnapshot
    let codexTps = codexSnap.map { selectedWindow.metrics(from: $0).tokensPerSecond }
    let agyDesktopTps = agyDesktopSnap.map { selectedWindow.metrics(from: $0).tokensPerSecond }
    let agyCLITps = agyCLISnap.map { selectedWindow.metrics(from: $0).tokensPerSecond }

    let isoFormatter = ISO8601DateFormatter()
    let mappedProviders: [ProviderFuelItem] = collectedFuel.map { item in
      let mode: FuelBillingMode
      switch item.billingMode {
      case .oplGatewayAPIKey: mode = .oplGatewayAPIKey
      case .officialSubscription: mode = .officialSubscription
      case .customAPIKey: mode = .customAPIKey
      case .unconfigured: mode = .unconfigured
      }
      let pWin = item.primaryWindow.map { w in
        FuelWindowGauge(
          label: w.label,
          usedPercent: w.usedPercent,
          resetsAtISO: w.resetsAt.map { isoFormatter.string(from: $0) },
          resetHint: w.resetHint
        )
      }
      let sWin = item.secondaryWindow.map { w in
        FuelWindowGauge(
          label: w.label,
          usedPercent: w.usedPercent,
          resetsAtISO: w.resetsAt.map { isoFormatter.string(from: $0) },
          resetHint: w.resetHint
        )
      }
      let tps: Double?
      let activeCount: Int
      switch item.providerID {
      case FuelProviderID.codex:
        tps = codexEnabled ? codexTps : nil
        activeCount = codexSnap?.activeSessions ?? 0
      case FuelProviderID.antigravity, "agy":
        tps = antigravityEnabled ? agyDesktopTps : nil
        activeCount = agyDesktopSnap?.activeSessions ?? 0
      case FuelProviderID.antigravityCLI:
        tps = antigravityEnabled ? agyCLITps : nil
        activeCount = agyCLISnap?.activeSessions ?? 0
      case FuelProviderID.geminiApp:
        tps = nil
        activeCount = geminiTasks
      default:
        tps = nil
        activeCount = 0
      }
      return ProviderFuelItem(
        providerId: item.providerID,
        displayName: item.displayName,
        billingMode: mode,
        accountOrEndpointLabel: item.accountOrEndpointLabel,
        primaryWindow: pWin,
        secondaryWindow: sWin,
        gatewayGroupSlug: item.gatewayGroupSlug,
        tokensPerSecond: tps,
        activeSessions: activeCount,
        backupSubscriptionAvailable: item.backupSubscriptionAvailable
      )
    }

    let mappedSources: [AgentUsageSourceItem] = UsageSourceKind.allCases.map { src in
      let enabled = isSourceEnabled(src)
      let bd = breakdown(for: src)
      let status = bd?.snapshot.status ?? .ready
      let active = bd?.snapshot.activeSessions ?? 0
      let srcTps = bd.map { selectedWindow.metrics(from: $0.snapshot).tokensPerSecond } ?? 0
      let statusLabel: String
      if !enabled {
        statusLabel = "已停用"
      } else if status != .ready {
        statusLabel = "未检测到会话目录"
      } else {
        statusLabel = "\(active) 个活跃会话"
      }
      return AgentUsageSourceItem(
        sourceId: src.rawValue,
        displayName: src.displayName,
        enabled: enabled,
        ready: status == .ready,
        statusLabel: statusLabel,
        tokensPerSecond: enabled && status == .ready ? srcTps : 0,
        activeSessions: active
      )
    }

    let isCockpitErr: Bool = {
      if case .failed = ambientConnection { return true }
      return false
    }()
    let cockpitItem = AgentCockpitSettingsItem(
      enabled: ambientEnabled,
      autoDiscover: ambientAutoDiscover,
      manualURL: ambientManualURL,
      endpointDisplay: ambientConnection.endpoint?.absoluteString,
      statusLabel: ambientConnection.label,
      isLive: ambientConnection.isLive,
      hasError: isCockpitErr,
      needsPairingApproval: ambientConnection.pairingApprovalURL != nil,
      petValue: ambientPet.rawValue,
      petOptions: AmbientOpsPetChoice.allCases.map {
        BridgeSelectOption(value: $0.rawValue, label: $0.label)
      },
      machineId: ambientMachineID,
      canResetMachineId: ambientMachineID != defaultAmbientMachineID
    )

    let agentPayload = FleetAgentSlotPayload(
      tokensPerSecond: metrics.tokensPerSecond,
      inputTokensPerSecond: metrics.inputTokensPerSecond,
      cachedInputTokensPerSecond: metrics.cachedInputTokensPerSecond,
      outputTokensPerSecond: metrics.outputTokensPerSecond,
      reasoningTokensPerSecond: metrics.reasoningTokensPerSecond,
      requestsPerMinute: metrics.requestsPerMinute,
      activeSessions: snapshot.activeSessions,
      cacheRatio: metrics.cacheRatio,
      windowLabel: selectedWindow.rawValue,
      availableWindows: MetricWindow.allCases.map(\.rawValue),
      refreshCadenceSeconds: Int(refreshCadence.rawValue),
      sources: mappedSources,
      providers: mappedProviders,
      cockpitStatusLabel: ambientEnabled ? ambientConnection.label : nil,
      cockpit: cockpitItem,
      launchAtLoginEnabled: launchAtLoginEnabled
    )
    lastPublishedAgentPayload = agentPayload

    if enableFleetBridgeIntegration {
      try? fleetBridgeBus.publishSlot(
        FleetBridgeSlotEnvelope(
          slotId: .agent,
          appName: OPLFleetAgentProtocol.productName,
          updatedAt: now,
          agent: agentPayload
        )
      )
      lastBridgePublishAt = now
      let activeSlots = fleetBridgeBus.readActiveSlots(now: now)
      gatewaySnapshot = activeSlots[.gateway]?.gateway ?? gw
      let prefs = fleetBridgeBus.readPreferences()
      bridgeCooperationEnabled = prefs.cooperationEnabled
      bridgeState = FleetBridgeElection.evaluate(
        selfSlot: .agent,
        cooperationEnabled: prefs.cooperationEnabled,
        stripMode: prefs.stripMode,
        slots: activeSlots
      )
    }
  }

  func refresh(now: Date? = nil) async {
    if isRefreshing {
      pendingRefresh = true
      return
    }
    isRefreshing = true
    defer { isRefreshing = false }

    repeat {
      pendingRefresh = false
      let effectiveNow = now ?? Date()
      let multi = await scanner.refresh(now: effectiveNow)
      snapshot = multi.combined
      sourceBreakdowns = multi.sources
      antigravityDesktopSnapshot = multi.antigravityDesktop
      antigravityCLISnapshot = multi.antigravityCLI
      let slotsForFuel = enableFleetBridgeIntegration ? fleetBridgeBus.readActiveSlots(now: effectiveNow) : [:]
      let routingModes = (slotsForFuel[.gateway]?.gateway ?? fleetBridgeBus.readFallbackGatewayPayload())?.agentRoutingModes ?? [:]
      let collector = self.fuelCollector
      let taskCounter = self.geminiAppTaskCounter
      let offMainFuel = await Task.detached(priority: .utility) {
        (
          collector.collect(gatewayRoutingModes: routingModes, now: effectiveNow),
          taskCounter.activeSessionCount(now: effectiveNow)
        )
      }.value
      updateBridgeAgentPayload(now: effectiveNow, precollectedFuel: offMainFuel)

      guard enableGatewayIntegration,
        let identity = currentLocalIdentity()
      else { continue }
      directServer?.updateIdentity(identity)
      let petAsset = ambientPet == .localCodex ? await ambientPetCatalog.currentAsset() : nil
      let pet = petAsset.map {
        ambientPetTracker.snapshot(definition: $0.definition, usage: multi.combined)
      }
      let networkTelemetry = await observationStore.currentNetwork()
      let crommaActive = crommaSessionCounter.activeSessionsByHarness(
        now: multi.combined.generatedAt)
      let harnesses = AmbientOpsAgentSnapshot.harnessesBreakdown(
        from: multi,
        crommaActiveByHarness: crommaActive
      )
      let payload = AmbientOpsAgentSnapshot(
        usage: multi.combined,
        identity: identity,
        fallback: lastObservedSnapshot,
        cpuPercent: hostTelemetry.sampleCPUPercent(),
        memoryPercent: hostTelemetry.sampleMemoryPercent(),
        network: networkTelemetry,
        pet: pet,
        harnesses: harnesses
      )
      let observation = AmbientOpsMachineObservation(
        identity: identity,
        snapshot: payload,
        petAsset: petAsset
      )
      latestObservation = observation
      if multi.combined.status == .ready {
        lastObservedSnapshot = payload
      }
      await observationStore.update(observation)
      pushAmbient(observation)
    } while pendingRefresh
  }

  func setAmbientEnabled(_ enabled: Bool) {
    ambientEnabled = enabled
    userDefaults.set(enabled, forKey: Self.ambientEnabledDefaultsKey)
    if enabled {
      directServer?.start()
    } else {
      directServer?.stop()
    }
    resetAmbientPairing()
    resetAmbientEndpointFailures()
    ambientConflictDetector.reset()
    refreshAmbientConfiguration()
    if enabled {
      Task { await self.refresh() }
    }
  }

  func setAmbientAutoDiscover(_ enabled: Bool) {
    ambientAutoDiscover = enabled
    userDefaults.set(enabled, forKey: Self.ambientAutoDiscoverDefaultsKey)
    ambientService = nil
    resetAmbientPairing()
    resetAmbientEndpointFailures()
    ambientConflictDetector.reset()
    refreshAmbientConfiguration()
    Task { await self.refresh() }
  }

  func setAmbientManualURL(_ value: String) {
    ambientManualURL = value
    userDefaults.set(value, forKey: Self.ambientManualURLDefaultsKey)
    guard !ambientAutoDiscover else { return }
    resetAmbientPairing()
    resetAmbientEndpointFailures()
    ambientConflictDetector.reset()
    refreshAmbientConfiguration()
  }

  func setAmbientPet(_ pet: AmbientOpsPetChoice) {
    guard pet != ambientPet else { return }
    ambientPet = pet
    ambientPetTracker = AmbientOpsPetTracker()
    userDefaults.set(pet.rawValue, forKey: Self.ambientPetDefaultsKey)
    Task { await self.refresh() }
  }

  func rediscoverAmbientOps() {
    userDefaults.removeObject(forKey: Self.ambientInstanceIDDefaultsKey)
    ambientService = nil
    resetAmbientPairing()
    resetAmbientEndpointFailures()
    ambientConflictDetector.reset()
    ambientDiscovery.stop()
    refreshAmbientConfiguration()
  }

  func resetAmbientMachineID() {
    applyAmbientMachineID(defaultAmbientMachineID, rotateDeviceKey: true)
  }

  private func applyAmbientMachineID(_ newMachineID: String, rotateDeviceKey: Bool) {
    guard AmbientOpsMachineIdentity.isValidMachineID(newMachineID) else { return }
    let changed = newMachineID != ambientMachineID
    ambientMachineID = newMachineID
    userDefaults.set(newMachineID, forKey: AmbientOpsMachineIdentity.machineIDDefaultsKey)
    if let hardwareFingerprint {
      userDefaults.set(
        hardwareFingerprint, forKey: AmbientOpsMachineIdentity.hardwareFingerprintDefaultsKey)
    }
    guard changed else { return }
    if rotateDeviceKey, enableGatewayIntegration {
      try? ambientKeychain.resetDeviceKey()
    }
    resetAmbientPairing()
    resetAmbientRetry()
    ambientBearerTokenRejected = false
    ambientConflictDetector.reset()
    if let identity = currentLocalIdentity(for: newMachineID) {
      directServer?.updateIdentity(identity)
    }
    Task { await self.refresh() }
  }

  func openAmbientPairingApproval() {
    guard let url = ambientConnection.pairingApprovalURL else { return }
    NSWorkspace.shared.open(url)
  }

  func openSessionsDirectory() {
    NSWorkspace.shared.open(sessionsURL)
  }

  func openAntigravityDirectory() {
    if let existing = antigravityBrainRoots.first(where: {
      FileManager.default.fileExists(atPath: $0.path)
    }) {
      NSWorkspace.shared.open(existing)
      return
    }
    if let firstRoot = antigravityBrainRoots.first {
      let parent = firstRoot.deletingLastPathComponent()
      if FileManager.default.fileExists(atPath: parent.path) {
        NSWorkspace.shared.open(parent)
        return
      }
      NSWorkspace.shared.open(firstRoot)
    }
  }

  func refreshLaunchAtLoginStatus() {
    launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
  }

  func setLaunchAtLogin(_ enabled: Bool) {
    do {
      if enabled, SMAppService.mainApp.status != .enabled {
        try SMAppService.mainApp.register()
      } else if !enabled, SMAppService.mainApp.status == .enabled {
        try SMAppService.mainApp.unregister()
      }
      settingsError = nil
    } catch {
      settingsError = error.localizedDescription
    }
    refreshLaunchAtLoginStatus()
  }

  func quit() {
    stop()
    NSApplication.shared.terminate(nil)
  }

  private func configureAmbientDiscovery() {
    ambientDiscovery.onStatusChanged = { [weak self] _ in
      guard let self, ambientEnabled, ambientAutoDiscover, ambientService == nil else {
        return
      }
      ambientConnection = .discovering
    }
    ambientDiscovery.onServiceResolved = { [weak self] service in
      guard let self, ambientEnabled, ambientAutoDiscover else { return }
      if ambientService?.endpoint != service.endpoint {
        resetAmbientPairing()
        ambientBearerTokenRejected = false
        ambientConflictDetector.reset()
      }
      ambientService = service
      userDefaults.set(service.instanceID, forKey: Self.ambientInstanceIDDefaultsKey)
      ambientConnection = .ready(name: service.name, endpoint: service.endpoint)
      if let latestObservation {
        pushAmbient(latestObservation)
      }
    }
  }

  private func refreshAmbientConfiguration() {
    ambientPushTask?.cancel()
    ambientPushTask = nil
    resetAmbientRetry()
    ambientBearerTokenRejected = false

    guard ambientEnabled else {
      ambientDiscovery.stop()
      ambientConnection = .disabled
      return
    }
    if ambientAutoDiscover {
      let preferredID = userDefaults.string(
        forKey: Self.ambientInstanceIDDefaultsKey)
      ambientConnection =
        ambientService.map {
          .ready(name: $0.name, endpoint: $0.endpoint)
        } ?? .discovering
      ambientDiscovery.start(preferredInstanceID: preferredID)
      return
    }

    ambientDiscovery.stop()
    guard let endpoint = manualAmbientEndpoint else {
      ambientConnection = .failed(message: "请输入有效的 HTTP(S) 地址")
      return
    }
    ambientConnection = .ready(
      name: endpoint.host ?? OPLFleetAgentProtocol.gatewayProductName,
      endpoint: endpoint
    )
  }

  private var manualAmbientEndpoint: URL? {
    AmbientOpsManualEndpoint.resolve(ambientManualURL)
  }

  private func pushAmbient(_ observation: AmbientOpsMachineObservation) {
    guard ambientEnabled, ambientPushTask == nil, ambientRetryTask == nil else { return }
    let service = ambientService
    let endpoint: URL?
    let name: String
    if ambientAutoDiscover {
      endpoint = service?.endpoint
      name = service?.name ?? OPLFleetAgentProtocol.gatewayProductName
    } else {
      endpoint = manualAmbientEndpoint
      name = endpoint?.host ?? OPLFleetAgentProtocol.gatewayProductName
    }
    guard let endpoint else { return }
    ambientPushTask = Task { [weak self] in
      guard let self else { return }
      defer { ambientPushTask = nil }
      ambientConnection = .pushing(name: name, endpoint: endpoint)
      do {
        let pairingSupported = AmbientOpsAuthenticationPolicy.allowsDevicePairing(
          autoDiscover: ambientAutoDiscover,
          discoveredServiceSupportsPairing: service?.supportsPairing
        )
        let token = ambientBearerTokenRejected ? nil : try ambientKeychain.token()
        if token == nil, ambientAutoDiscover, !pairingSupported {
          ambientConnection = .failed(
            message: "此 \(OPLFleetAgentProtocol.gatewayProductName) 不支持安全配对"
          )
          return
        }
        let identity = observation.identity
        let payload = observation.snapshot
        let petAsset = observation.petAsset
        if runtimeIdentityMigrationCount < 2,
          ambientConflictDetector.shouldCheck(
            endpoint: endpoint,
            identity: identity,
            now: Date()
          ),
          let machines = await gatewayStatusClient.fetchMachines(endpoint: endpoint)
        {
          try Task.checkCancellation()
          if ambientMachineID == identity.machineID,
            case .migrate(let newMachineID) = ambientConflictDetector.evaluate(
              machines: machines,
              currentIdentity: identity,
              defaultLocalMachineID: defaultAmbientMachineID,
              hardwareFingerprint: hardwareFingerprint,
              now: Date()
            )
          {
            runtimeIdentityMigrationCount += 1
            applyAmbientMachineID(newMachineID, rotateDeviceKey: true)
            return
          }
        }
        if let token {
          let request = try AmbientOpsPushRequest(
            endpoint: endpoint,
            token: token,
            identity: identity
          )
          do {
            try await AmbientOpsPushClient(request: request).push(payload, petAsset: petAsset)
          } catch let error as AmbientOpsPushError
            where pairingSupported && (error == .server(401) || error == .server(403))
          {
            ambientBearerTokenRejected = true
            let deviceKey = try ambientKeychain.deviceKey()
            try await pushSignedAmbient(
              payload,
              petAsset: petAsset,
              endpoint: endpoint,
              name: name,
              identity: identity,
              deviceKey: deviceKey
            )
          }
        } else {
          let deviceKey = try ambientKeychain.deviceKey()
          try await pushSignedAmbient(
            payload,
            petAsset: petAsset,
            endpoint: endpoint,
            name: name,
            identity: identity,
            deviceKey: deviceKey
          )
        }
        resetAmbientRetry()
        resetAmbientEndpointFailures()
        ambientConflictDetector.recordAcceptedPush(
          endpoint: endpoint,
          identity: identity,
          generatedAt: payload.generatedAt
        )
        ambientConnection = .live(name: name, endpoint: endpoint, pushedAt: Date())
      } catch is CancellationError {
        return
      } catch AmbientOpsPairingError.rejected {
        ambientConnection = .failed(message: "配对请求已拒绝 · 请重新发现后重试")
      } catch {
        if let fallback = AmbientOpsManualEndpoint.httpFallback(
          for: error,
          endpoint: endpoint,
          autoDiscover: ambientAutoDiscover
        ) {
          ambientManualURL = fallback.absoluteString
          userDefaults.set(ambientManualURL, forKey: Self.ambientManualURLDefaultsKey)
          resetAmbientPairing()
          resetAmbientEndpointFailures()
          ambientConnection = .ready(name: fallback.host ?? name, endpoint: fallback)
          ambientPushTask = nil
          Task { await self.refresh() }
          return
        }
        ambientConnection = .failed(message: "推送失败：\(error.localizedDescription)")
        scheduleAmbientRetry(
          behavior: AmbientOpsRetryBehavior.behavior(
            for: error,
            autoDiscover: ambientAutoDiscover
          ),
          failedService: service
        )
      }
    }
  }

  private func pushSignedAmbient(
    _ payload: AmbientOpsAgentSnapshot,
    petAsset: AmbientOpsPetAsset?,
    endpoint: URL,
    name: String,
    identity: AmbientOpsMachineIdentity,
    deviceKey: AmbientOpsDeviceKey
  ) async throws {
    let signedRequest = try AmbientOpsSignedPushRequest(
      endpoint: endpoint,
      deviceKey: deviceKey,
      identity: identity
    )
    let client = AmbientOpsPushClient(signedRequest: signedRequest)
    do {
      try await client.push(payload, petAsset: petAsset)
      resetAmbientPairing()
      return
    } catch let error as AmbientOpsPushError
      where error == .server(401) || error == .server(403)
    {
      try await awaitAmbientPairing(
        endpoint: endpoint,
        name: name,
        identity: identity,
        deviceKey: deviceKey
      )
      ambientConnection = .pushing(name: name, endpoint: endpoint)
      try await client.push(payload, petAsset: petAsset)
      resetAmbientPairing()
    }
  }

  private func awaitAmbientPairing(
    endpoint: URL,
    name: String,
    identity: AmbientOpsMachineIdentity,
    deviceKey: AmbientOpsDeviceKey
  ) async throws {
    let client = AmbientOpsPairingClient()
    if ambientPairingEndpoint != endpoint {
      resetAmbientPairing()
      ambientPairingEndpoint = endpoint
    }

    var pairing = ambientPairingSession
    if pairing == nil {
      pairing = try await client.begin(
        endpoint: endpoint,
        identity: identity,
        deviceKey: deviceKey
      )
    }

    while let current = pairing {
      ambientPairingSession = current
      switch current.status {
      case "approved":
        return
      case "rejected":
        throw AmbientOpsPairingError.rejected
      case "pending":
        let approvalURL = try AmbientOpsPairingClient.approvalURL(
          endpoint: endpoint,
          pairing: current
        )
        ambientConnection = .pairing(
          name: name,
          endpoint: endpoint,
          verificationCode: try deviceKey.verificationCode,
          approvalURL: approvalURL
        )
        if openedAmbientPairingRequestID != current.requestID {
          openedAmbientPairingRequestID = current.requestID
          NSWorkspace.shared.open(approvalURL)
        }
        let pollSeconds = max(1, min(current.pollAfterSeconds, 10))
        try await Task.sleep(for: .seconds(pollSeconds))
        pairing = try await client.get(endpoint: endpoint, requestID: current.requestID)
      default:
        throw AmbientOpsPairingError.invalidResponse
      }
    }
    throw AmbientOpsPairingError.expired
  }

  private func resetAmbientPairing() {
    ambientPairingSession = nil
    ambientPairingEndpoint = nil
    openedAmbientPairingRequestID = nil
  }

  private func scheduleAmbientRetry(
    behavior: AmbientOpsRetryBehavior,
    failedService: AmbientOpsService?
  ) {
    ambientRetryTask?.cancel()
    ambientFailureCount += 1
    if behavior == .rediscover, ambientAutoDiscover {
      resetAmbientPairing()
      if let service = failedService {
        ambientService = ambientDiscovery.recordPushFailure(for: service)
      }
    }
    let hasFallback = ambientAutoDiscover && ambientService != nil
    let delay = hasFallback ? 1 : AmbientOpsRetryPolicy.delay(forFailureCount: ambientFailureCount)
    ambientRetryTask = Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(delay))
      } catch {
        return
      }
      guard let self, ambientEnabled else { return }
      ambientRetryTask = nil
      if behavior == .rediscover, ambientAutoDiscover, ambientService == nil {
        ambientService = ambientDiscovery.retryFailedEndpoints()
      }
      if let latestObservation {
        pushAmbient(latestObservation)
      }
    }
  }

  private func resetAmbientRetry() {
    ambientRetryTask?.cancel()
    ambientRetryTask = nil
    ambientFailureCount = 0
  }

  private func resetAmbientEndpointFailures() {
    ambientDiscovery.resetPushFailures()
  }
}

enum AmbientOpsAuthenticationPolicy {
  static func allowsDevicePairing(
    autoDiscover: Bool,
    discoveredServiceSupportsPairing: Bool?
  ) -> Bool {
    !autoDiscover || discoveredServiceSupportsPairing == true
  }
}

enum MetricWindow: String, CaseIterable, Identifiable {
  case oneMinute = "1 分钟"
  case fiveMinutes = "5 分钟"
  case thirtyMinutes = "30 分钟"
  case oneHour = "1 小时"

  var id: Self { self }

  func metrics(from snapshot: UsageSnapshot) -> WindowMetrics {
    switch self {
    case .oneMinute:
      snapshot.oneMinute
    case .fiveMinutes:
      snapshot.fiveMinutes
    case .thirtyMinutes:
      snapshot.thirtyMinutes
    case .oneHour:
      snapshot.oneHour
    }
  }
}

enum RefreshCadence: Double, CaseIterable, Identifiable {
  case fiveSeconds = 5
  case fifteenSeconds = 15
  case thirtySeconds = 30
  case oneMinute = 60

  var id: Self { self }

  var label: String {
    switch self {
    case .fiveSeconds:
      "5 秒"
    case .fifteenSeconds:
      "15 秒"
    case .thirtySeconds:
      "30 秒"
    case .oneMinute:
      "1 分钟"
    }
  }
}

enum RateFormatter {
  static func compact(_ value: Double) -> String {
    switch abs(value) {
    case 1_000_000...:
      return String(format: "%.1fM", value / 1_000_000)
    case 1_000...:
      return String(format: "%.1fk", value / 1_000)
    case 10...:
      return String(format: "%.0f", value)
    default:
      return String(format: "%.1f", value)
    }
  }

  static func detailed(_ value: Double) -> String {
    if abs(value) >= 1_000 {
      return value.formatted(.number.precision(.fractionLength(0)))
    }
    return value.formatted(.number.precision(.fractionLength(1)))
  }
}
