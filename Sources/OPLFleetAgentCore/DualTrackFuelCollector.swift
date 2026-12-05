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

  public init(
    providerID: String,
    displayName: String,
    billingMode: DetectedFuelBillingMode,
    gatewayGroupSlug: String? = nil,
    accountOrEndpointLabel: String? = nil,
    primaryWindow: SubscriptionRateWindow? = nil,
    secondaryWindow: SubscriptionRateWindow? = nil,
    backupSubscriptionAvailable: Bool = false
  ) {
    self.providerID = providerID
    self.displayName = displayName
    self.billingMode = billingMode
    self.gatewayGroupSlug = gatewayGroupSlug
    self.accountOrEndpointLabel = accountOrEndpointLabel
    self.primaryWindow = primaryWindow
    self.secondaryWindow = secondaryWindow
    self.backupSubscriptionAvailable = backupSubscriptionAvailable
  }
}

/// Inspects local CLI configurations, native session rate-limit headers, optional `CodexBar` local cache,
/// and `模型网关 Companion` routing metadata to distinguish Subscription rate-limit windows from API-Key / Gateway quotas.
/// Never logs, persists, or transmits raw tokens, API keys, or conversation content.
public struct DualTrackFuelCollector: Sendable {
  public let homeDirectory: URL
  public let codexHome: URL
  public let claudeHome: URL
  public let codexBarCacheURL: URL?

  public init(
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    codexHome: URL? = nil,
    claudeHome: URL? = nil,
    codexBarCacheURL: URL? = nil
  ) {
    self.homeDirectory = homeDirectory
    self.codexHome = codexHome ?? homeDirectory.appendingPathComponent(".codex", isDirectory: true)
    self.claudeHome =
      claudeHome ?? homeDirectory.appendingPathComponent(".claude", isDirectory: true)
    self.codexBarCacheURL = codexBarCacheURL
  }

  public func collect(
    gatewayRoutingModes: [String: String] = [:],
    gatewayOriginHost: String = "gateway.medopl.com",
    now: Date = Date()
  ) -> [AgentFuelStatus] {
    let externalWindows = readCodexBarCacheWindows(now: now)
    var results: [AgentFuelStatus] = []

    results.append(
      collectCodexFuel(
        gatewayRoutingOverride: gatewayRoutingModes["codex"],
        gatewayOriginHost: gatewayOriginHost,
        codexBarWindows: externalWindows["codex"],
        now: now
      )
    )

    if let claude = collectClaudeFuel(
      gatewayRoutingOverride: gatewayRoutingModes["claude"],
      gatewayOriginHost: gatewayOriginHost,
      codexBarWindows: externalWindows["claude"]
    ) {
      results.append(claude)
    }

    if let agy = collectAntigravityFuel(
      gatewayRoutingOverride: gatewayRoutingModes["agy"],
      codexBarWindows: externalWindows["gemini"] ?? externalWindows["antigravity"]
    ) {
      results.append(agy)
    }

    return results
  }

  // MARK: - Codex (Subscription 5h/7d Window vs. 模型网关 API Key vs. Custom API Key)

  private func collectCodexFuel(
    gatewayRoutingOverride: String?,
    gatewayOriginHost: String,
    codexBarWindows: (SubscriptionRateWindow?, SubscriptionRateWindow?)?,
    now: Date
  ) -> AgentFuelStatus {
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
        providerID: "codex",
        displayName: "Codex CLI",
        billingMode: .oplGatewayAPIKey,
        gatewayGroupSlug: "codex",
        accountOrEndpointLabel: "模型网关 (\(gatewayOriginHost))",
        backupSubscriptionAvailable: hasOAuthSubscription
      )
    }

    if let host = activeEndpointHost, !host.lowercased().contains("openai.com"),
      !host.lowercased().contains("chatgpt.com")
    {
      return AgentFuelStatus(
        providerID: "codex",
        displayName: "Codex CLI",
        billingMode: .customAPIKey,
        accountOrEndpointLabel: "API Key · \(host)",
        backupSubscriptionAvailable: hasOAuthSubscription
      )
    }

    if hasOAuthSubscription {
      let sessionWindows = readLatestCodexSessionRateLimits(now: now)
      let primary = codexBarWindows?.0 ?? sessionWindows.0
      let secondary = codexBarWindows?.1 ?? sessionWindows.1
      return AgentFuelStatus(
        providerID: "codex",
        displayName: "Codex CLI",
        billingMode: .officialSubscription,
        accountOrEndpointLabel: "ChatGPT 官方订阅",
        primaryWindow: primary,
        secondaryWindow: secondary
      )
    }

    if hasAuthApiKey {
      return AgentFuelStatus(
        providerID: "codex",
        displayName: "Codex CLI",
        billingMode: .customAPIKey,
        accountOrEndpointLabel: "OpenAI API Key"
      )
    }

    return AgentFuelStatus(
      providerID: "codex",
      displayName: "Codex CLI",
      billingMode: .unconfigured
    )
  }

  // MARK: - Claude Code (Subscription vs. 模型网关 API Key vs. Custom API Key)

  private func collectClaudeFuel(
    gatewayRoutingOverride: String?,
    gatewayOriginHost: String,
    codexBarWindows: (SubscriptionRateWindow?, SubscriptionRateWindow?)?
  ) -> AgentFuelStatus? {
    let settingsURL = claudeHome.appendingPathComponent("settings.json")
    let credsURL = claudeHome.appendingPathComponent(".credentials.json")
    let claudeExists = FileManager.default.fileExists(atPath: claudeHome.path)
    guard claudeExists || gatewayRoutingOverride != nil || codexBarWindows != nil else {
      return nil
    }

    let settingsObj = Self.readJSONDictionary(at: settingsURL)
    let envObj = settingsObj?["env"] as? [String: Any]
    let baseURLString = (envObj?["ANTHROPIC_BASE_URL"] as? String)?.trimmingCharacters(
      in: .whitespacesAndNewlines)
    let baseHost = baseURLString.flatMap { URL(string: $0)?.host }
    let hasSubCreds =
      FileManager.default.fileExists(atPath: credsURL.path) || codexBarWindows != nil

    if gatewayRoutingOverride == "gateway_active"
      || (baseHost?.lowercased().contains(gatewayOriginHost.lowercased()) == true)
    {
      return AgentFuelStatus(
        providerID: "claude",
        displayName: "Claude Code",
        billingMode: .oplGatewayAPIKey,
        gatewayGroupSlug: "claude",
        accountOrEndpointLabel: "模型网关 (\(gatewayOriginHost))",
        backupSubscriptionAvailable: hasSubCreds
      )
    }

    if let baseHost, !baseHost.lowercased().contains("anthropic.com") {
      return AgentFuelStatus(
        providerID: "claude",
        displayName: "Claude Code",
        billingMode: .customAPIKey,
        accountOrEndpointLabel: "API Key · \(baseHost)",
        backupSubscriptionAvailable: hasSubCreds
      )
    }

    if hasSubCreds || gatewayRoutingOverride == "official_subscription" {
      return AgentFuelStatus(
        providerID: "claude",
        displayName: "Claude Code",
        billingMode: .officialSubscription,
        accountOrEndpointLabel: "Claude 官方订阅",
        primaryWindow: codexBarWindows?.0,
        secondaryWindow: codexBarWindows?.1
      )
    }

    if envObj?["ANTHROPIC_API_KEY"] != nil || envObj?["ANTHROPIC_AUTH_TOKEN"] != nil {
      return AgentFuelStatus(
        providerID: "claude",
        displayName: "Claude Code",
        billingMode: .customAPIKey,
        accountOrEndpointLabel: "Anthropic API Key"
      )
    }

    return nil
  }

  // MARK: - Antigravity / Gemini

  private func collectAntigravityFuel(
    gatewayRoutingOverride: String?,
    codexBarWindows: (SubscriptionRateWindow?, SubscriptionRateWindow?)?
  ) -> AgentFuelStatus? {
    let oplAgyCreds = homeDirectory.appendingPathComponent(
      ".opl/state/gateway/gemini-credentials.json")
    let agyDir = homeDirectory.appendingPathComponent(".gemini/antigravity", isDirectory: true)
    let agyCliDir = homeDirectory.appendingPathComponent(
      ".gemini/antigravity-cli", isDirectory: true)

    if gatewayRoutingOverride == "gateway_active"
      || FileManager.default.fileExists(atPath: oplAgyCreds.path)
    {
      return AgentFuelStatus(
        providerID: "agy",
        displayName: "Antigravity (Gemini)",
        billingMode: .oplGatewayAPIKey,
        gatewayGroupSlug: "gemini",
        accountOrEndpointLabel: "模型网关 · Gemini 组",
        backupSubscriptionAvailable: FileManager.default.fileExists(atPath: agyDir.path)
      )
    }

    if FileManager.default.fileExists(atPath: agyDir.path)
      || FileManager.default.fileExists(atPath: agyCliDir.path)
      || codexBarWindows != nil
    {
      return AgentFuelStatus(
        providerID: "agy",
        displayName: "Antigravity (Gemini)",
        billingMode: .officialSubscription,
        accountOrEndpointLabel: "Google AI 订阅",
        primaryWindow: codexBarWindows?.0,
        secondaryWindow: codexBarWindows?.1
      )
    }

    return nil
  }

  // MARK: - Native Codex Session `rate_limits` Reader (Zero Network, Zero Token Exposure)

  private func readLatestCodexSessionRateLimits(
    now: Date
  ) -> (SubscriptionRateWindow?, SubscriptionRateWindow?) {
    let sessionsRoot = codexHome.appendingPathComponent("sessions", isDirectory: true)
    guard
      let enumerator = FileManager.default.enumerator(
        at: sessionsRoot,
        includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
        options: [.skipsHiddenFiles]
      )
    else {
      return (nil, nil)
    }

    var newestFile: (url: URL, mtime: Date)?
    for case let fileURL as URL in enumerator where fileURL.pathExtension == "jsonl" {
      guard
        let vals = try? fileURL.resourceValues(forKeys: [
          .contentModificationDateKey, .isRegularFileKey,
        ]),
        vals.isRegularFile == true,
        let mtime = vals.contentModificationDate
      else {
        continue
      }
      if newestFile == nil || mtime > newestFile!.mtime {
        newestFile = (fileURL, mtime)
      }
    }

    guard let target = newestFile?.url,
      let handle = try? FileHandle(forReadingFrom: target)
    else {
      return (nil, nil)
    }
    defer { try? handle.close() }

    let fileSize = (try? handle.seekToEnd()) ?? 0
    let tailBytes: UInt64 = min(fileSize, 98_304)
    if fileSize > tailBytes {
      try? handle.seek(toOffset: fileSize - tailBytes)
    } else {
      try? handle.seek(toOffset: 0)
    }
    guard let chunk = try? handle.readToEnd(),
      let text = String(data: chunk, encoding: .utf8)
    else {
      return (nil, nil)
    }

    for line in text.split(whereSeparator: \.isNewline).reversed() {
      guard line.contains("\"rate_limits\""),
        let lineData = String(line).data(using: .utf8),
        let obj = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any],
        let payload = obj["payload"] as? [String: Any]
      else {
        continue
      }
      let rateLimits =
        (payload["rate_limits"] as? [String: Any])
        ?? ((payload["info"] as? [String: Any])?["rate_limits"] as? [String: Any])
      guard let rateLimits else { continue }

      let primary = Self.parseRateWindow(
        rateLimits["primary"] as? [String: Any],
        defaultLabel: "5h 会话窗口",
        now: now
      )
      let secondary = Self.parseRateWindow(
        rateLimits["secondary"] as? [String: Any],
        defaultLabel: "7d 周限额",
        now: now
      )
      if primary != nil || secondary != nil {
        return (primary, secondary)
      }
    }
    return (nil, nil)
  }

  private func readCodexBarCacheWindows(
    now: Date
  ) -> [String: (SubscriptionRateWindow?, SubscriptionRateWindow?)] {
    let candidates: [URL] = [
      codexBarCacheURL,
      homeDirectory.appendingPathComponent(".local/state/codexbar/quota.json"),
      homeDirectory.appendingPathComponent(
        "Library/Application Support/CodexBar/quota-snapshot.json"),
    ].compactMap { $0 }

    for url in candidates {
      guard let root = Self.readJSONDictionary(at: url),
        let providers = root["providers"] as? [String: Any]
      else {
        continue
      }
      var mapped: [String: (SubscriptionRateWindow?, SubscriptionRateWindow?)] = [:]
      for (key, val) in providers {
        guard let item = val as? [String: Any] else { continue }
        let p = Self.parseRateWindow(
          item["primary"] as? [String: Any], defaultLabel: "5h 会话窗口", now: now)
        let s = Self.parseRateWindow(
          item["secondary"] as? [String: Any], defaultLabel: "7d 周限额", now: now)
        if p != nil || s != nil {
          mapped[key.lowercased()] = (p, s)
        }
      }
      if !mapped.isEmpty {
        return mapped
      }
    }
    return [:]
  }

  // MARK: - Pure Parsing Helpers

  static func parseRateWindow(
    _ dict: [String: Any]?,
    defaultLabel: String,
    now: Date
  ) -> SubscriptionRateWindow? {
    guard let dict else { return nil }
    let used =
      (dict["used_percent"] as? NSNumber)?.doubleValue
      ?? (dict["usedPercent"] as? NSNumber)?.doubleValue
    guard let used else { return nil }

    let windowMinutes =
      (dict["window_minutes"] as? NSNumber)?.intValue
      ?? (dict["windowMinutes"] as? NSNumber)?.intValue
    let label: String
    if let explicit = dict["label"] as? String, !explicit.isEmpty {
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
      resetsDate = ISO8601DateFormatter().date(from: iso)
    } else if let sec = (dict["resets_in_seconds"] as? NSNumber)?.doubleValue {
      resetsDate = now.addingTimeInterval(sec)
    }

    if let resetsDate, resetsDate <= now {
      // Window already reset! Usage is effectively 0% in the fresh window.
      return SubscriptionRateWindow(
        label: label, usedPercent: 0, resetsAt: resetsDate, resetHint: "已重置")
    }

    let hint = resetsDate.map { formatCountdown(to: $0, from: now) }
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
