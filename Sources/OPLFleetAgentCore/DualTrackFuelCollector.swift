import Foundation

public enum DetectedFuelBillingMode: String, Codable, Equatable, Sendable {
  case oplGatewayAPIKey = "opl_gateway_apikey"
  case officialSubscription = "official_subscription"
  case customAPIKey = "custom_apikey"
  case unconfigured = "unconfigured"
}

public struct SubscriptionRateWindow: Codable, Equatable, Sendable {
  public let label: String
  public let usedPercent: Double
  public let resetsAt: Date?
  public let resetHint: String?

  public var remainingPercent: Double {
    max(0, 100 - min(100, max(0, usedPercent)))
  }

  public init(
    label: String,
    usedPercent: Double,
    resetsAt: Date? = nil,
    resetHint: String? = nil
  ) {
    self.label = label
    self.usedPercent = min(100, max(0, usedPercent))
    self.resetsAt = resetsAt
    self.resetHint = resetHint
  }
}

public struct AgentFuelStatus: Codable, Equatable, Identifiable, Sendable {
  public var id: String { providerID }
  public let providerID: String
  public let displayName: String
  public let billingMode: DetectedFuelBillingMode
  public let gatewayGroupSlug: String?
  public let accountOrEndpointLabel: String?
  public let primaryWindow: SubscriptionRateWindow?
  public let secondaryWindow: SubscriptionRateWindow?
  public let backupSubscriptionAvailable: Bool
  public let sourcePluginID: String?

  public init(
    providerID: String,
    displayName: String,
    billingMode: DetectedFuelBillingMode,
    gatewayGroupSlug: String? = nil,
    accountOrEndpointLabel: String? = nil,
    primaryWindow: SubscriptionRateWindow? = nil,
    secondaryWindow: SubscriptionRateWindow? = nil,
    backupSubscriptionAvailable: Bool = false,
    sourcePluginID: String? = nil
  ) {
    self.providerID = providerID
    self.displayName = displayName
    self.billingMode = billingMode
    self.gatewayGroupSlug = gatewayGroupSlug
    self.accountOrEndpointLabel = accountOrEndpointLabel
    self.primaryWindow = primaryWindow
    self.secondaryWindow = secondaryWindow
    self.backupSubscriptionAvailable = backupSubscriptionAvailable
    self.sourcePluginID = sourcePluginID
  }
}

/// Inspects local configurations, pluggable fail-open quota plugins (`FuelQuotaPlugin`),
/// and `模型网关 Companion` routing metadata across independent pools (`codex`, `antigravity`, `antigravity_cli`, `gemini_app`, `claude`).
/// Missing or inactive plugins fail open silently without error.
public struct DualTrackFuelCollector: Sendable {
  public let homeDirectory: URL
  public let codexHome: URL
  public let claudeHome: URL
  public let codexBarCacheURL: URL?
  public let plugins: [any FuelQuotaPlugin]

  public init(
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    codexHome: URL? = nil,
    claudeHome: URL? = nil,
    codexBarCacheURL: URL? = nil,
    sidecarDirectoryURL: URL? = nil,
    enableLiveAntigravityServerProbe: Bool = true,
    snapshotTTL: TimeInterval = 45 * 60,
    plugins: [any FuelQuotaPlugin]? = nil
  ) {
    let resolvedCodexHome =
      codexHome ?? homeDirectory.appendingPathComponent(".codex", isDirectory: true)
    let resolvedClaudeHome =
      claudeHome ?? homeDirectory.appendingPathComponent(".claude", isDirectory: true)
    let resolvedSidecarDir =
      sidecarDirectoryURL
      ?? SidecarDirectoryQuotaPlugin.defaultDirectoryURL(homeDirectory: homeDirectory)
    self.homeDirectory = homeDirectory
    self.codexHome = resolvedCodexHome
    self.claudeHome = resolvedClaudeHome
    self.codexBarCacheURL = codexBarCacheURL
    self.plugins =
      plugins ?? [
        SidecarDirectoryQuotaPlugin(directoryURL: resolvedSidecarDir, snapshotTTL: snapshotTTL),
        AntigravityLocalServerQuotaPlugin(enableLiveProcessProbe: enableLiveAntigravityServerProbe),
        CodexBarQuotaPlugin(
          homeDirectory: homeDirectory,
          explicitCacheURL: codexBarCacheURL,
          snapshotTTL: snapshotTTL
        ),
        CodexSessionQuotaPlugin(codexHome: resolvedCodexHome),
      ]
  }

  public func collect(
    gatewayRoutingModes: [String: String] = [:],
    gatewayOriginHost: String = "gateway.medopl.com",
    now: Date = Date()
  ) -> [AgentFuelStatus] {
    var results: [AgentFuelStatus] = []

    if let codex = collectCodexFuel(
      gatewayRoutingOverride: gatewayRoutingModes[FuelProviderID.codex],
      gatewayOriginHost: gatewayOriginHost,
      pluginSnapshot: resolvePluginQuota(for: FuelProviderID.codex, now: now)
    ) {
      results.append(codex)
    }

    if let antigravity = collectAntigravityFuel(
      gatewayRoutingOverride: gatewayRoutingModes[FuelProviderID.antigravity],
      pluginSnapshot: resolvePluginQuota(for: FuelProviderID.antigravity, now: now)
    ) {
      results.append(antigravity)
    }

    if let antigravityCLI = collectAntigravityCLIFuel(
      gatewayRoutingOverride: gatewayRoutingModes[FuelProviderID.antigravityCLI]
        ?? gatewayRoutingModes["agy"]
    ) {
      results.append(antigravityCLI)
    }

    if let geminiApp = collectGeminiAppFuel(
      pluginSnapshot: resolvePluginQuota(for: FuelProviderID.geminiApp, now: now)
    ) {
      results.append(geminiApp)
    }

    if let claude = collectClaudeFuel(
      gatewayRoutingOverride: gatewayRoutingModes[FuelProviderID.claude],
      gatewayOriginHost: gatewayOriginHost,
      pluginSnapshot: resolvePluginQuota(for: FuelProviderID.claude, now: now)
    ) {
      results.append(claude)
    }

    return results
  }

  public func resolvePluginQuota(
    for providerID: String,
    now: Date = Date()
  ) -> FuelQuotaPluginSnapshot? {
    for plugin in plugins where plugin.supportedProviderIDs.contains(providerID) {
      if let snapshot = plugin.fetchQuota(for: providerID, now: now), snapshot.hasWindows {
        return snapshot
      }
    }
    return nil
  }

  // MARK: - Codex

  private func collectCodexFuel(
    gatewayRoutingOverride: String?,
    gatewayOriginHost: String,
    pluginSnapshot: FuelQuotaPluginSnapshot?
  ) -> AgentFuelStatus? {
    let configURL = codexHome.appendingPathComponent("config.toml")
    let authURL = codexHome.appendingPathComponent("auth.json")
    let configText = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
    let hasOAuthSubscription = Self.codexAuthHasSubscriptionSession(at: authURL)
    let hasAuthApiKey = Self.codexAuthHasExplicitAPIKey(at: authURL)
    let activeEndpointHost = Self.extractActiveBaseURLHost(fromCodexTOML: configText)

    let isGatewayRouted: Bool
    if gatewayRoutingOverride == "gateway_active" {
      isGatewayRouted = true
    } else if let host = activeEndpointHost?.lowercased(),
      host.contains(gatewayOriginHost.lowercased())
    {
      isGatewayRouted = true
    } else {
      isGatewayRouted = false
    }

    if isGatewayRouted {
      return AgentFuelStatus(
        providerID: FuelProviderID.codex,
        displayName: "Codex",
        billingMode: .oplGatewayAPIKey,
        gatewayGroupSlug: "codex",
        accountOrEndpointLabel: "OPL Gateway",
        primaryWindow: pluginSnapshot?.primaryWindow,
        secondaryWindow: pluginSnapshot?.secondaryWindow,
        backupSubscriptionAvailable: hasOAuthSubscription || (pluginSnapshot?.hasWindows == true),
        sourcePluginID: pluginSnapshot?.pluginID
      )
    }

    if let host = activeEndpointHost, !host.lowercased().contains("openai.com"),
      !host.lowercased().contains("chatgpt.com")
    {
      return AgentFuelStatus(
        providerID: FuelProviderID.codex,
        displayName: "Codex",
        billingMode: .customAPIKey,
        accountOrEndpointLabel: "API",
        primaryWindow: pluginSnapshot?.primaryWindow,
        secondaryWindow: pluginSnapshot?.secondaryWindow,
        backupSubscriptionAvailable: hasOAuthSubscription || (pluginSnapshot?.hasWindows == true),
        sourcePluginID: pluginSnapshot?.pluginID
      )
    }

    if let pluginSnapshot, pluginSnapshot.hasWindows,
      hasOAuthSubscription || gatewayRoutingOverride == "official_subscription"
        || activeEndpointHost == nil
    {
      return AgentFuelStatus(
        providerID: FuelProviderID.codex,
        displayName: "Codex",
        billingMode: .officialSubscription,
        accountOrEndpointLabel: "ChatGPT 官方订阅",
        primaryWindow: pluginSnapshot.primaryWindow,
        secondaryWindow: pluginSnapshot.secondaryWindow,
        sourcePluginID: pluginSnapshot.pluginID
      )
    }

    if hasAuthApiKey {
      return AgentFuelStatus(
        providerID: FuelProviderID.codex,
        displayName: "Codex",
        billingMode: .customAPIKey,
        accountOrEndpointLabel: "API"
      )
    }

    return nil
  }

  // MARK: - Claude Code

  private func collectClaudeFuel(
    gatewayRoutingOverride: String?,
    gatewayOriginHost: String,
    pluginSnapshot: FuelQuotaPluginSnapshot?
  ) -> AgentFuelStatus? {
    let settingsURL = claudeHome.appendingPathComponent("settings.json")
    let credsURL = claudeHome.appendingPathComponent(".credentials.json")
    let claudeExists = FileManager.default.fileExists(atPath: claudeHome.path)
    guard claudeExists || gatewayRoutingOverride != nil || pluginSnapshot != nil else {
      return nil
    }

    let settingsObj = Self.readJSONDictionary(at: settingsURL)
    let envObj = settingsObj?["env"] as? [String: Any]
    let baseURLString = (envObj?["ANTHROPIC_BASE_URL"] as? String)?.trimmingCharacters(
      in: .whitespacesAndNewlines)
    let baseHost = baseURLString.flatMap { URL(string: $0)?.host }
    let hasSubCreds =
      FileManager.default.fileExists(atPath: credsURL.path) || pluginSnapshot != nil

    if gatewayRoutingOverride == "gateway_active"
      || (baseHost?.lowercased().contains(gatewayOriginHost.lowercased()) == true)
    {
      return AgentFuelStatus(
        providerID: FuelProviderID.claude,
        displayName: "Claude Code",
        billingMode: .oplGatewayAPIKey,
        gatewayGroupSlug: "claude",
        accountOrEndpointLabel: "OPL Gateway",
        primaryWindow: pluginSnapshot?.primaryWindow,
        secondaryWindow: pluginSnapshot?.secondaryWindow,
        backupSubscriptionAvailable: hasSubCreds,
        sourcePluginID: pluginSnapshot?.pluginID
      )
    }

    if let baseHost, !baseHost.lowercased().contains("anthropic.com") {
      return AgentFuelStatus(
        providerID: FuelProviderID.claude,
        displayName: "Claude Code",
        billingMode: .customAPIKey,
        accountOrEndpointLabel: "API",
        primaryWindow: pluginSnapshot?.primaryWindow,
        secondaryWindow: pluginSnapshot?.secondaryWindow,
        backupSubscriptionAvailable: hasSubCreds,
        sourcePluginID: pluginSnapshot?.pluginID
      )
    }

    if let pluginSnapshot, pluginSnapshot.hasWindows,
      hasSubCreds || gatewayRoutingOverride == "official_subscription"
    {
      return AgentFuelStatus(
        providerID: FuelProviderID.claude,
        displayName: "Claude Code",
        billingMode: .officialSubscription,
        accountOrEndpointLabel: "Claude 官方订阅",
        primaryWindow: pluginSnapshot.primaryWindow,
        secondaryWindow: pluginSnapshot.secondaryWindow,
        sourcePluginID: pluginSnapshot.pluginID
      )
    }

    if envObj?["ANTHROPIC_API_KEY"] != nil || envObj?["ANTHROPIC_AUTH_TOKEN"] != nil {
      return AgentFuelStatus(
        providerID: "claude",
        displayName: "Claude Code",
        billingMode: .customAPIKey,
        accountOrEndpointLabel: "API"
      )
    }

    return nil
  }

  // MARK: - Antigravity Desktop, Antigravity CLI & Gemini App (Strictly Separated Pools)

  private func collectAntigravityFuel(
    gatewayRoutingOverride: String?,
    pluginSnapshot: FuelQuotaPluginSnapshot?
  ) -> AgentFuelStatus? {
    let agyDir = homeDirectory.appendingPathComponent(".gemini/antigravity", isDirectory: true)
    let hasLocalAntigravity = FileManager.default.fileExists(atPath: agyDir.path)

    if gatewayRoutingOverride == "gateway_active" {
      return AgentFuelStatus(
        providerID: FuelProviderID.antigravity,
        displayName: "Antigravity",
        billingMode: .oplGatewayAPIKey,
        gatewayGroupSlug: "gemini",
        accountOrEndpointLabel: "OPL Gateway",
        primaryWindow: pluginSnapshot?.primaryWindow,
        secondaryWindow: pluginSnapshot?.secondaryWindow,
        backupSubscriptionAvailable: hasLocalAntigravity || (pluginSnapshot?.hasWindows == true),
        sourcePluginID: pluginSnapshot?.pluginID
      )
    }

    if let pluginSnapshot, pluginSnapshot.hasWindows {
      return AgentFuelStatus(
        providerID: FuelProviderID.antigravity,
        displayName: "Antigravity",
        billingMode: .officialSubscription,
        accountOrEndpointLabel: "Google AI 订阅",
        primaryWindow: pluginSnapshot.primaryWindow,
        secondaryWindow: pluginSnapshot.secondaryWindow,
        sourcePluginID: pluginSnapshot.pluginID
      )
    }

    return nil
  }

  private func collectAntigravityCLIFuel(
    gatewayRoutingOverride: String?
  ) -> AgentFuelStatus? {
    let oplAgyCreds = homeDirectory.appendingPathComponent(
      ".opl/state/gateway/gemini-credentials.json")
    let crommaWrapper = homeDirectory.appendingPathComponent(
      ".crommacode/bin/agy-opl-gateway")
    let crommaKey = homeDirectory.appendingPathComponent(
      ".crommacode/keys/agent.antigravity-opl-gateway.apiKey.key")

    let hasGatewayWrapper =
      FileManager.default.fileExists(atPath: oplAgyCreds.path)
      || (FileManager.default.isExecutableFile(atPath: crommaWrapper.path)
        && FileManager.default.fileExists(atPath: crommaKey.path))

    if gatewayRoutingOverride == "gateway_active" || hasGatewayWrapper {
      return AgentFuelStatus(
        providerID: FuelProviderID.antigravityCLI,
        displayName: "Antigravity CLI",
        billingMode: .oplGatewayAPIKey,
        gatewayGroupSlug: "gemini",
        accountOrEndpointLabel: "OPL Gateway",
        primaryWindow: nil,
        secondaryWindow: nil,
        backupSubscriptionAvailable: false,
        sourcePluginID: nil
      )
    }

    if gatewayRoutingOverride == "custom_apikey" {
      return AgentFuelStatus(
        providerID: FuelProviderID.antigravityCLI,
        displayName: "Antigravity CLI",
        billingMode: .customAPIKey,
        accountOrEndpointLabel: "API"
      )
    }

    return nil
  }

  private func collectGeminiAppFuel(
    pluginSnapshot: FuelQuotaPluginSnapshot?
  ) -> AgentFuelStatus? {
    guard let pluginSnapshot, pluginSnapshot.hasWindows else {
      return nil
    }
    return AgentFuelStatus(
      providerID: FuelProviderID.geminiApp,
      displayName: "Gemini App",
      billingMode: .officialSubscription,
      accountOrEndpointLabel: "Google AI 订阅",
      primaryWindow: pluginSnapshot.primaryWindow,
      secondaryWindow: pluginSnapshot.secondaryWindow,
      sourcePluginID: pluginSnapshot.pluginID
    )
  }

  // MARK: - Pure Parsing Helpers

  public static func parseRateWindow(
    _ dict: [String: Any]?,
    defaultLabel: String,
    now: Date
  ) -> SubscriptionRateWindow? {
    guard let dict else { return nil }
    let used =
      (dict["used_percent"] as? NSNumber)?.doubleValue
      ?? (dict["usedPercent"] as? NSNumber)?.doubleValue
    guard let used, used.isFinite else { return nil }

    let windowMinutes =
      (dict["window_minutes"] as? NSNumber)?.intValue
      ?? (dict["windowMinutes"] as? NSNumber)?.intValue
    let label: String
    if let explicit = dict["label"] as? String, !explicit.isEmpty,
      explicit.lowercased() != "primary", explicit.lowercased() != "secondary"
    {
      label = explicit
    } else if let wm = windowMinutes {
      if wm <= 360 {
        label = "\(max(1, wm / 60))h 会话窗口"
      } else if wm >= 10_000 {
        label = "7d 周限额"
      } else {
        label = defaultLabel
      }
    } else {
      label = defaultLabel
    }

    var resetsDate: Date?
    if let epoch = (dict["resets_at"] as? NSNumber)?.doubleValue
      ?? (dict["resetsAt"] as? NSNumber)?.doubleValue
    {
      resetsDate = Date(timeIntervalSince1970: epoch > 10_000_000_000 ? epoch / 1000.0 : epoch)
    } else if let iso = (dict["resets_at"] as? String) ?? (dict["resetsAt"] as? String) {
      let frac = ISO8601DateFormatter()
      frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      resetsDate = frac.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
    } else if let sec = (dict["resets_in_seconds"] as? NSNumber)?.doubleValue {
      resetsDate = now.addingTimeInterval(sec)
    }

    if let resetsDate, resetsDate.timeIntervalSince1970 <= 86_400 {
      let idleHint =
        (dict["resetHint"] as? String)
        ?? (dict["reset_hint"] as? String)
        ?? (used <= 0.001 ? "未消耗 · 按需起算" : nil)
      return SubscriptionRateWindow(
        label: label,
        usedPercent: used,
        resetsAt: nil,
        resetHint: idleHint
      )
    }

    if let resetsDate, resetsDate <= now {
      return SubscriptionRateWindow(
        label: label, usedPercent: 0, resetsAt: resetsDate, resetHint: "已重置")
    }

    let hint =
      (dict["resetHint"] as? String)
      ?? (dict["reset_hint"] as? String)
      ?? resetsDate.map { formatCountdown(to: $0, from: now) }
    return SubscriptionRateWindow(
      label: label,
      usedPercent: used,
      resetsAt: resetsDate,
      resetHint: hint
    )
  }

  public static func formatCountdown(to target: Date, from now: Date) -> String {
    let remaining = Int(max(0, target.timeIntervalSince(now)))
    if remaining < 60 {
      return "即将重置"
    }
    let hours = remaining / 3600
    let minutes = (remaining % 3600) / 60
    if hours >= 24 {
      let days = hours / 24
      let remHours = hours % 24
      return "\(days)d \(remHours)h 后重置"
    }
    if hours > 0 {
      return "\(hours)h \(minutes)m 后重置"
    }
    return "\(minutes)m 后重置"
  }

  private static func readJSONDictionary(at url: URL) -> [String: Any]? {
    guard FileManager.default.fileExists(atPath: url.path),
      let data = try? Data(contentsOf: url),
      let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else {
      return nil
    }
    return obj
  }

  private static func codexAuthHasSubscriptionSession(at url: URL) -> Bool {
    guard let obj = readJSONDictionary(at: url) else { return false }
    if let tokens = obj["tokens"] as? [String: Any],
      let access = tokens["access_token"] as? String,
      !access.isEmpty
    {
      return true
    }
    return false
  }

  private static func codexAuthHasExplicitAPIKey(at url: URL) -> Bool {
    guard let obj = readJSONDictionary(at: url) else { return false }
    if let key = obj["OPENAI_API_KEY"] as? String,
      !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      return true
    }
    return false
  }

  private static func extractActiveBaseURLHost(fromCodexTOML text: String) -> String? {
    guard !text.isEmpty else { return nil }
    var rootProvider: String?
    var currentSection: String?
    var providerURLs: [String: String] = [:]
    var rootBaseURL: String?

    for rawLine in text.split(whereSeparator: \.isNewline) {
      let line = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
        .trimmingCharacters(in: .whitespaces)
      if line.isEmpty { continue }
      if line.hasPrefix("[") && line.hasSuffix("]") {
        currentSection = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        continue
      }
      let parts = line.split(separator: "=", maxSplits: 1)
      guard parts.count == 2 else { continue }
      let key = parts[0].trimmingCharacters(in: .whitespaces)
      let val = parts[1].trimmingCharacters(in: .whitespaces)
        .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))

      if currentSection == nil {
        if key == "model_provider" { rootProvider = val }
        if key == "openai_base_url" || key == "base_url" { rootBaseURL = val }
      } else if let sec = currentSection, sec.hasPrefix("model_providers.") {
        let name = String(sec.dropFirst("model_providers.".count))
          .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        if key == "base_url" {
          providerURLs[name] = val
        }
      }
    }

    let candidateURL: String?
    if let rp = rootProvider, let matched = providerURLs[rp] {
      candidateURL = matched
    } else if rootProvider == nil {
      candidateURL = rootBaseURL
    } else {
      candidateURL = nil
    }
    guard let candidateURL, let url = URL(string: candidateURL) else { return nil }
    return url.host
  }
}
