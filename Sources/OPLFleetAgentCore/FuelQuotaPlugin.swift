import Foundation

public enum FuelProviderID {
  public static let codex = "codex"
  public static let antigravity = "antigravity"
  public static let antigravityCLI = "antigravity_cli"
  public static let geminiApp = "gemini_app"
  public static let claude = "claude"
}

public struct FuelQuotaPluginSnapshot: Codable, Equatable, Sendable {
  public let pluginID: String
  public let primaryWindow: SubscriptionRateWindow?
  public let secondaryWindow: SubscriptionRateWindow?
  public let observedAt: Date?
  public let accountHint: String?

  public var hasWindows: Bool {
    primaryWindow != nil || secondaryWindow != nil
  }

  public init(
    pluginID: String,
    primaryWindow: SubscriptionRateWindow? = nil,
    secondaryWindow: SubscriptionRateWindow? = nil,
    observedAt: Date? = nil,
    accountHint: String? = nil
  ) {
    self.pluginID = pluginID
    self.primaryWindow = primaryWindow
    self.secondaryWindow = secondaryWindow
    self.observedAt = observedAt
    self.accountHint = accountHint
  }
}

/// Pluggable, strictly fail-open quota source contract (modeled after OPL App / Cloud plugins).
/// Implementations MUST swallow all I/O, process, timeout, or schema errors and return `nil`
/// whenever the backing tool (such as CodexBar or a local language server) is not running or unavailable.
public protocol FuelQuotaPlugin: Sendable {
  var pluginID: String { get }
  var supportedProviderIDs: Set<String> { get }
  func fetchQuota(for providerID: String, now: Date) -> FuelQuotaPluginSnapshot?
}

// MARK: - 1. Native Codex Session JSONL Plugin (Zero External Dependencies)

public struct CodexSessionQuotaPlugin: FuelQuotaPlugin {
  public let pluginID = "codex-session-jsonl"
  public let supportedProviderIDs: Set<String> = [FuelProviderID.codex]
  public let codexHome: URL
  public let snapshotTTL: TimeInterval

  public init(codexHome: URL, snapshotTTL: TimeInterval = 12 * 3600) {
    self.codexHome = codexHome
    self.snapshotTTL = max(60, snapshotTTL)
  }

  public func fetchQuota(for providerID: String, now: Date) -> FuelQuotaPluginSnapshot? {
    guard providerID == FuelProviderID.codex else { return nil }
    let sessionsRoot = codexHome.appendingPathComponent("sessions", isDirectory: true)
    guard
      let enumerator = FileManager.default.enumerator(
        at: sessionsRoot,
        includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
        options: [.skipsHiddenFiles]
      )
    else {
      return nil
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

    guard let newest = newestFile else { return nil }
    if now.timeIntervalSince(newest.mtime) > snapshotTTL {
      return nil
    }

    guard let handle = try? FileHandle(forReadingFrom: newest.url) else {
      return nil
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
      return nil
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

      let primary = DualTrackFuelCollector.parseRateWindow(
        rateLimits["primary"] as? [String: Any],
        defaultLabel: "5h 会话窗口",
        now: now
      )
      let secondary = DualTrackFuelCollector.parseRateWindow(
        rateLimits["secondary"] as? [String: Any],
        defaultLabel: "7d 周限额",
        now: now
      )
      if primary != nil || secondary != nil {
        return FuelQuotaPluginSnapshot(
          pluginID: pluginID,
          primaryWindow: primary,
          secondaryWindow: secondary,
          observedAt: newest.mtime
        )
      }
    }
    return nil
  }
}

// MARK: - 2. Native Antigravity Local Language-Server Loopback Plugin (Fail-Open)

public struct AntigravityLocalServerCandidate: Equatable, Sendable {
  public let pid: Int32
  public let ports: [Int]
  public let csrfToken: String?
  public let extensionServerPort: Int?
  public let extensionCsrfToken: String?

  public init(
    pid: Int32,
    ports: [Int],
    csrfToken: String? = nil,
    extensionServerPort: Int? = nil,
    extensionCsrfToken: String? = nil
  ) {
    self.pid = pid
    self.ports = ports
    self.csrfToken = csrfToken
    self.extensionServerPort = extensionServerPort
    self.extensionCsrfToken = extensionCsrfToken
  }
}

public struct AntigravityLocalServerQuotaPlugin: FuelQuotaPlugin {
  public let pluginID = "antigravity-local-server"
  public let supportedProviderIDs: Set<String> = [FuelProviderID.antigravity]

  private let customProbe: (@Sendable (Date) -> FuelQuotaPluginSnapshot?)?
  private let enableLiveProcessProbe: Bool
  private let cache = ProbeMemoCache()

  public init(
    enableLiveProcessProbe: Bool = true,
    customProbe: (@Sendable (Date) -> FuelQuotaPluginSnapshot?)? = nil
  ) {
    self.enableLiveProcessProbe = enableLiveProcessProbe
    self.customProbe = customProbe
  }

  public func fetchQuota(for providerID: String, now: Date) -> FuelQuotaPluginSnapshot? {
    guard providerID == FuelProviderID.antigravity else { return nil }
    if let customProbe {
      return customProbe(now)
    }
    guard enableLiveProcessProbe else { return nil }
    if let cached = cache.lookup(now: now) {
      return cached.snapshot
    }
    let probed = Self.probeRunningLocalServers(now: now)
    cache.store(snapshot: probed, now: now)
    return probed
  }

  // MARK: Pure Parsers (RetrieveUserQuotaSummary & GetUserStatus)

  public static func parseQuotaResponseData(
    _ data: Data,
    pluginID: String = "antigravity-local-server",
    now: Date = Date()
  ) -> FuelQuotaPluginSnapshot? {
    guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
      return nil
    }
    if let summary = parseRetrieveUserQuotaSummary(root, pluginID: pluginID, now: now) {
      return summary
    }
    return parseGetUserStatusFallback(root, pluginID: pluginID, now: now)
  }

  static func parseRetrieveUserQuotaSummary(
    _ root: [String: Any],
    pluginID: String,
    now: Date
  ) -> FuelQuotaPluginSnapshot? {
    let container = (root["response"] as? [String: Any]) ?? root
    guard let groups = container["groups"] as? [[String: Any]], !groups.isEmpty else {
      return nil
    }

    struct ParsedBucket {
      let groupName: String
      let bucketID: String
      let displayName: String
      let cadence: String
      let usedPercent: Double
      let resetsAt: Date?
    }

    var buckets: [ParsedBucket] = []
    for group in groups {
      let groupName = (group["displayName"] as? String) ?? ""
      guard let rawBuckets = group["buckets"] as? [[String: Any]] else { continue }
      for b in rawBuckets {
        let fraction =
          (b["remainingFraction"] as? NSNumber)?.doubleValue
          ?? ((b["remaining"] as? [String: Any])?["remainingFraction"] as? NSNumber)?.doubleValue
        guard let fraction, fraction.isFinite else { continue }
        let clampedRemaining = min(1.0, max(0.0, fraction))
        let usedPercent = min(100.0, max(0.0, (1.0 - clampedRemaining) * 100.0))

        let bucketID = ((b["bucketId"] as? String) ?? "").lowercased()
        let display = (b["displayName"] as? String) ?? ""
        let rawWindow = ((b["window"] as? String) ?? "").lowercased()
        let resetsAt = parseTimestamp(b["resetTime"] ?? b["resetsAt"])

        let cadence: String
        if rawWindow == "5h" || rawWindow == "five_hour" || bucketID.contains("5h")
          || display.localizedCaseInsensitiveContains("five hour")
          || display.localizedCaseInsensitiveContains("5 hour")
          || display.localizedCaseInsensitiveContains("session")
        {
          cadence = "5h"
        } else if rawWindow == "weekly" || rawWindow == "7d" || bucketID.contains("weekly")
          || display.localizedCaseInsensitiveContains("weekly")
        {
          cadence = "weekly"
        } else {
          cadence = rawWindow
        }

        buckets.append(
          ParsedBucket(
            groupName: groupName,
            bucketID: bucketID,
            displayName: display,
            cadence: cadence,
            usedPercent: usedPercent,
            resetsAt: resetsAt
          )
        )
      }
    }

    guard !buckets.isEmpty else { return nil }

    func selectRepresentative(cadence: String, preferredID: String) -> ParsedBucket? {
      let matching = buckets.filter { $0.cadence == cadence }
      guard !matching.isEmpty else { return nil }
      if let exact = matching.first(where: { $0.bucketID == preferredID }) {
        return exact
      }
      let geminiFamily = matching.filter {
        $0.groupName.localizedCaseInsensitiveContains("gemini")
          || $0.bucketID.contains("gemini")
      }
      if let mostConstrainedGemini = geminiFamily.max(by: { $0.usedPercent < $1.usedPercent }) {
        return mostConstrainedGemini
      }
      return matching.max(by: { $0.usedPercent < $1.usedPercent })
    }

    let fiveHour = selectRepresentative(cadence: "5h", preferredID: "gemini-5h")
    let weekly = selectRepresentative(cadence: "weekly", preferredID: "gemini-weekly")

    let primary = fiveHour.map { b in
      makeWindow(label: "5h 会话窗口", usedPercent: b.usedPercent, resetsAt: b.resetsAt, now: now)
    }
    let secondary = weekly.map { b in
      makeWindow(label: "7d 周限额", usedPercent: b.usedPercent, resetsAt: b.resetsAt, now: now)
    }
    guard primary != nil || secondary != nil else { return nil }

    return FuelQuotaPluginSnapshot(
      pluginID: pluginID,
      primaryWindow: primary,
      secondaryWindow: secondary,
      observedAt: now
    )
  }

  static func parseGetUserStatusFallback(
    _ root: [String: Any],
    pluginID: String,
    now: Date
  ) -> FuelQuotaPluginSnapshot? {
    let userStatus = (root["userStatus"] as? [String: Any]) ?? root
    guard
      let cascade = userStatus["cascadeModelConfigData"] as? [String: Any],
      let configs = cascade["clientModelConfigs"] as? [[String: Any]],
      !configs.isEmpty
    else {
      return nil
    }

    var worstUsed: Double?
    var worstReset: Date?
    for cfg in configs {
      let label = ((cfg["label"] as? String) ?? "").lowercased()
      if label.contains("lite") || label.contains("autocomplete") {
        continue
      }
      guard let quotaInfo = cfg["quotaInfo"] as? [String: Any],
        let rem = (quotaInfo["remainingFraction"] as? NSNumber)?.doubleValue,
        rem.isFinite
      else {
        continue
      }
      let used = min(100.0, max(0.0, (1.0 - min(1.0, max(0.0, rem))) * 100.0))
      if worstUsed == nil || used > worstUsed! {
        worstUsed = used
        worstReset = parseTimestamp(quotaInfo["resetTime"] ?? quotaInfo["resetsAt"])
      }
    }

    guard let worstUsed else { return nil }
    let primary = makeWindow(
      label: "模型配额窗口",
      usedPercent: worstUsed,
      resetsAt: worstReset,
      now: now
    )
    return FuelQuotaPluginSnapshot(
      pluginID: pluginID,
      primaryWindow: primary,
      secondaryWindow: nil,
      observedAt: now
    )
  }

  static func parseProcessList(_ psOutput: String) -> [AntigravityLocalServerCandidate] {
    var candidates: [AntigravityLocalServerCandidate] = []
    for rawLine in psOutput.split(whereSeparator: \.isNewline) {
      let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
      guard !trimmed.isEmpty else { continue }
      let parts = trimmed.split(maxSplits: 1, whereSeparator: \.isWhitespace)
      guard parts.count == 2, let pid = Int32(parts[0]) else { continue }
      let command = String(parts[1])
      let lower = command.lowercased()

      let isLanguageServer =
        (lower.contains("language_server") || lower.contains("language-server"))
        && lower.contains("antigravity")
      let isAgyCLI =
        command == "agy" || command.hasSuffix("/agy") || command.contains("/agy ")
        || lower.contains("antigravity-cli") || lower.contains("antigravity_cli")
      guard isLanguageServer || isAgyCLI else { continue }

      let csrf = extractFlag("--csrf_token", from: command)
      let extPort = extractFlag("--extension_server_port", from: command).flatMap(Int.init)
      let extCsrf = extractFlag("--extension_server_csrf_token", from: command)
      if isLanguageServer && !isAgyCLI && csrf == nil && extCsrf == nil {
        continue
      }
      candidates.append(
        AntigravityLocalServerCandidate(
          pid: pid,
          ports: [],
          csrfToken: csrf,
          extensionServerPort: extPort,
          extensionCsrfToken: extCsrf
        )
      )
    }
    return candidates
  }

  static func parseListeningLoopbackPorts(_ lsofOutput: String) -> [Int] {
    var ports: [Int] = []
    var seen: Set<Int> = []
    for rawLine in lsofOutput.split(whereSeparator: \.isNewline) {
      let line = String(rawLine)
      guard line.contains("LISTEN") else { continue }
      for marker in ["127.0.0.1:", "[::1]:", "localhost:"] {
        guard let range = line.range(of: marker) else { continue }
        let suffix = line[range.upperBound...]
        let digits = suffix.prefix(while: \.isNumber)
        if let port = Int(digits), port > 0, port <= 65_535, seen.insert(port).inserted {
          ports.append(port)
        }
      }
    }
    return ports
  }

  // MARK: Private Best-Effort Local Probe

  private static func probeRunningLocalServers(now: Date) -> FuelQuotaPluginSnapshot? {
    #if os(macOS)
      guard let psOut = runBoundedCommand("/bin/ps", arguments: ["-ax", "-o", "pid=,command="])
      else {
        return nil
      }
      let initial = parseProcessList(psOut)
      guard !initial.isEmpty else { return nil }

      let session = makeLoopbackSession()
      defer { session.finishTasksAndInvalidate() }

      for candidate in initial.prefix(4) {
        var ports: [Int] = []
        if let lsofOut = runBoundedCommand(
          "/usr/sbin/lsof",
          arguments: ["-Pan", "-p", "\(candidate.pid)", "-iTCP", "-sTCP:LISTEN"]
        ) {
          ports.append(contentsOf: parseListeningLoopbackPorts(lsofOut))
        }
        if let extPort = candidate.extensionServerPort, !ports.contains(extPort) {
          ports.append(extPort)
        }
        for port in ports.prefix(4) {
          let schemes = (port == candidate.extensionServerPort) ? ["http", "https"] : ["https", "http"]
          for scheme in schemes {
            let token =
              (scheme == "http" ? (candidate.extensionCsrfToken ?? candidate.csrfToken) : candidate.csrfToken)
            if let snap = queryLoopbackEndpoint(
              session: session,
              scheme: scheme,
              port: port,
              methodPath: "/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary",
              csrfToken: token,
              now: now
            ) {
              return snap
            }
            if let fallbackSnap = queryLoopbackEndpoint(
              session: session,
              scheme: scheme,
              port: port,
              methodPath: "/exa.language_server_pb.LanguageServerService/GetUserStatus",
              csrfToken: token,
              now: now
            ) {
              return fallbackSnap
            }
          }
        }
      }
      return nil
    #else
      return nil
    #endif
  }

  #if os(macOS)
    private static func queryLoopbackEndpoint(
      session: URLSession,
      scheme: String,
      port: Int,
      methodPath: String,
      csrfToken: String?,
      now: Date
    ) -> FuelQuotaPluginSnapshot? {
      guard let url = URL(string: "\(scheme)://127.0.0.1:\(port)\(methodPath)") else {
        return nil
      }
      var request = URLRequest(url: url, timeoutInterval: 1.2)
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
      if let csrfToken, !csrfToken.isEmpty {
        request.setValue(csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")
      }
      request.httpBody = Data(
        #"{"metadata":{"ideName":"antigravity","extensionName":"antigravity","locale":"en"}}"#
          .utf8
      )

      let box = DataResultBox()
      let sema = DispatchSemaphore(value: 0)
      let task = session.dataTask(with: request) { data, response, _ in
        if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
          let data
        {
          box.store(data)
        }
        sema.signal()
      }
      task.resume()
      if sema.wait(timeout: .now() + 1.3) == .timedOut {
        task.cancel()
        return nil
      }
      guard let data = box.load() else { return nil }
      return parseQuotaResponseData(data, now: now)
    }

    private static func makeLoopbackSession() -> URLSession {
      let config = URLSessionConfiguration.ephemeral
      config.timeoutIntervalForRequest = 1.2
      config.timeoutIntervalForResource = 1.3
      config.waitsForConnectivity = false
      return URLSession(configuration: config, delegate: LoopbackTLSDelegate(), delegateQueue: nil)
    }

    private static func runBoundedCommand(_ launchPath: String, arguments: [String]) -> String? {
      guard FileManager.default.isExecutableFile(atPath: launchPath) else { return nil }
      let proc = Process()
      proc.executableURL = URL(fileURLWithPath: launchPath)
      proc.arguments = arguments
      let outPipe = Pipe()
      proc.standardOutput = outPipe
      proc.standardError = FileHandle.nullDevice
      do {
        try proc.run()
      } catch {
        return nil
      }
      let sema = DispatchSemaphore(value: 0)
      proc.terminationHandler = { _ in sema.signal() }
      if sema.wait(timeout: .now() + 1.2) == .timedOut {
        proc.terminate()
        return nil
      }
      guard proc.terminationStatus == 0 else { return nil }
      let data = outPipe.fileHandleForReading.readDataToEndOfFile()
      return String(data: data, encoding: .utf8)
    }
  #endif

  private static func extractFlag(_ flag: String, from command: String) -> String? {
    let tokens = command.split(whereSeparator: \.isWhitespace).map(String.init)
    for (idx, tok) in tokens.enumerated() {
      if tok == flag, idx + 1 < tokens.count {
        return tokens[idx + 1]
      }
      if tok.hasPrefix("\(flag)=") {
        return String(tok.dropFirst(flag.count + 1))
      }
    }
    return nil
  }

  private static func makeWindow(
    label: String,
    usedPercent: Double,
    resetsAt: Date?,
    now: Date
  ) -> SubscriptionRateWindow {
    if let resetsAt, resetsAt <= now {
      return SubscriptionRateWindow(
        label: label, usedPercent: 0, resetsAt: resetsAt, resetHint: "已重置")
    }
    let hint = resetsAt.map { DualTrackFuelCollector.formatCountdown(to: $0, from: now) }
    return SubscriptionRateWindow(
      label: label,
      usedPercent: usedPercent,
      resetsAt: resetsAt,
      resetHint: hint
    )
  }

  fileprivate static func parseTimestamp(_ raw: Any?) -> Date? {
    if let num = (raw as? NSNumber)?.doubleValue, num > 0 {
      return Date(timeIntervalSince1970: num > 10_000_000_000 ? num / 1000.0 : num)
    }
    if let str = raw as? String, !str.isEmpty {
      let frac = ISO8601DateFormatter()
      frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      if let d = frac.date(from: str) { return d }
      return ISO8601DateFormatter().date(from: str)
    }
    return nil
  }
}

private final class DataResultBox: @unchecked Sendable {
  private let lock = NSLock()
  private var data: Data?

  func store(_ value: Data) {
    lock.lock()
    data = value
    lock.unlock()
  }

  func load() -> Data? {
    lock.lock()
    defer { lock.unlock() }
    return data
  }
}

private final class LoopbackTLSDelegate: NSObject, URLSessionDelegate, Sendable {
  func urlSession(
    _ session: URLSession,
    didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    let host = challenge.protectionSpace.host
    if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      host == "127.0.0.1" || host == "localhost",
      let trust = challenge.protectionSpace.serverTrust
    {
      completionHandler(.useCredential, URLCredential(trust: trust))
      return
    }
    completionHandler(.performDefaultHandling, nil)
  }
}

private final class ProbeMemoCache: @unchecked Sendable {
  struct Entry {
    let snapshot: FuelQuotaPluginSnapshot?
    let expiresAt: Date
  }

  private let lock = NSLock()
  private var entry: Entry?

  func lookup(now: Date) -> Entry? {
    lock.lock()
    defer { lock.unlock() }
    guard let entry, now < entry.expiresAt else { return nil }
    return entry
  }

  func store(snapshot: FuelQuotaPluginSnapshot?, now: Date) {
    let ttl: TimeInterval = snapshot == nil ? 30 : 45
    lock.lock()
    entry = Entry(snapshot: snapshot, expiresAt: now.addingTimeInterval(ttl))
    lock.unlock()
  }
}

// MARK: - 3. CodexBar CLI & Non-TCC Snapshot Plugin (Optional, Strictly Separated, Fail-Open)

/// Queries CodexBar quota snapshots in a strictly fail-open, zero-TCC manner:
/// 1. Never touches `~/Library/Group Containers` or `~/Library/Application Support/CodexBar`
///    (avoiding macOS `kTCCServiceAppData` cross-app privacy prompts).
/// 2. Reads user-owned state files (`explicitCacheURL`, `~/.local/state/codexbar/quota.json`,
///    or `~/.local/state/opl-fleet/fuel-plugins/.codexbar-cli-cache.json`).
/// 3. Falls back to running `codexbar usage --format json` (with `AGY_CLI_DISABLE_AUTO_UPDATE=true`,
///    bounded timeout, and 180s shared memo/disk cache) when installed.
/// 4. Strictly separates `antigravity` from `gemini_app`, normalizes `5h` vs `7d` window ordering,
///    and rejects deprecated `gemini-cli` entries.
public struct CodexBarQuotaPlugin: FuelQuotaPlugin {
  public let pluginID = "codexbar"
  public let supportedProviderIDs: Set<String> = [
    FuelProviderID.codex,
    FuelProviderID.antigravity,
    FuelProviderID.geminiApp,
    FuelProviderID.claude,
  ]

  public let homeDirectory: URL
  public let explicitCacheURL: URL?
  public let snapshotTTL: TimeInterval
  public let cliRefreshInterval: TimeInterval
  public let enableLiveCLIProbe: Bool
  private let customCLIRunner: (@Sendable () -> Data?)?

  public init(
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    explicitCacheURL: URL? = nil,
    snapshotTTL: TimeInterval = 45 * 60,
    cliRefreshInterval: TimeInterval = 180,
    enableLiveCLIProbe: Bool? = nil,
    customCLIRunner: (@Sendable () -> Data?)? = nil
  ) {
    self.homeDirectory = homeDirectory
    self.explicitCacheURL = explicitCacheURL
    self.snapshotTTL = max(60, snapshotTTL)
    self.cliRefreshInterval = max(30, cliRefreshInterval)
    let isDefaultUserHome =
      homeDirectory.standardizedFileURL
      == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
    self.enableLiveCLIProbe =
      enableLiveCLIProbe ?? (explicitCacheURL == nil && isDefaultUserHome)
    self.customCLIRunner = customCLIRunner
  }

  public func fetchQuota(for providerID: String, now: Date) -> FuelQuotaPluginSnapshot? {
    guard supportedProviderIDs.contains(providerID) else { return nil }

    // 1. Check explicit or external non-TCC state files first.
    var sawFreshValidCache = false
    for (url, isExplicit, maxAge) in candidateURLs() {
      guard FileManager.default.fileExists(atPath: url.path),
        let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
        data.count <= 2_097_152
      else {
        continue
      }
      if !isExplicit {
        if let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
          let mtime = vals.contentModificationDate,
          now.timeIntervalSince(mtime) > maxAge
        {
          continue
        }
      }
      let parsed = Self.parseSnapshotData(
        data,
        snapshotTTL: snapshotTTL,
        now: now
      )
      if !parsed.isEmpty {
        sawFreshValidCache = true
      }
      if let matched = parsed[providerID], matched.hasWindows {
        return matched
      }
    }

    // 2. Fail-open CLI probe (`codexbar usage --format json`) with shared 180s memo + disk cache.
    if let customCLIRunner {
      if sawFreshValidCache {
        return nil
      }
      guard let data = customCLIRunner() else { return nil }
      let parsed = Self.parseSnapshotData(data, snapshotTTL: snapshotTTL, now: now)
      return parsed[providerID]?.hasWindows == true ? parsed[providerID] : nil
    }

    // Never overwrite a fresh Host-written cache (which includes `gemini_app`) just because an
    // unrelated provider like `claude` is absent, and only probe providers supported by CLI fallback.
    if sawFreshValidCache {
      return nil
    }
    guard providerID == FuelProviderID.codex || providerID == FuelProviderID.antigravity else {
      return nil
    }

    guard enableLiveCLIProbe else { return nil }
    let cacheKey = homeDirectory.standardizedFileURL.path
    if let memoHit = CodexBarCLIMemoCache.shared.lookup(key: cacheKey, now: now) {
      return memoHit[providerID]
    }

    let cliData = Self.invokeCodexBarCLI(homeDirectory: homeDirectory)
    let parsedMap =
      cliData.map { Self.parseSnapshotData($0, snapshotTTL: snapshotTTL, now: now) } ?? [:]
    CodexBarCLIMemoCache.shared.store(
      key: cacheKey,
      snapshots: parsedMap,
      ttl: parsedMap.isEmpty ? 60 : cliRefreshInterval,
      now: now
    )
    if let cliData, !parsedMap.isEmpty {
      Self.persistCLICacheAtomically(cliData, to: cliCacheFileURL())
    }
    return parsedMap[providerID]?.hasWindows == true ? parsedMap[providerID] : nil
  }

  public static func parseSnapshotData(
    _ data: Data,
    pluginID: String = "codexbar",
    snapshotTTL: TimeInterval = 45 * 60,
    now: Date = Date()
  ) -> [String: FuelQuotaPluginSnapshot] {
    guard let json = try? JSONSerialization.jsonObject(with: data) else {
      return [:]
    }

    // Top-level array (`codexbar usage --format json` output)
    if let array = json as? [[String: Any]] {
      return parseEntriesArray(
        array,
        enabledSet: nil,
        outerDate: nil,
        pluginID: pluginID,
        snapshotTTL: snapshotTTL,
        now: now
      )
    }

    guard let root = json as? [String: Any] else {
      return [:]
    }

    let outerDate = AntigravityLocalServerQuotaPlugin.parseTimestamp(
      root["generatedAt"] ?? root["updatedAt"]
    )
    if let outerDate, now.timeIntervalSince(outerDate) > snapshotTTL {
      return [:]
    }

    // Schema A: `entries: [...]`
    if let entries = root["entries"] as? [[String: Any]] {
      let enabledProviders = (root["enabledProviders"] as? [String]).map { list in
        Set(list.map { $0.lowercased() })
      }
      return parseEntriesArray(
        entries,
        enabledSet: enabledProviders,
        outerDate: outerDate,
        pluginID: pluginID,
        snapshotTTL: snapshotTTL,
        now: now
      )
    }

    // Schema B: Keyed `providers: { "<id>": { "primary": ..., "secondary": ... } }`
    if let providers = root["providers"] as? [String: Any] {
      var result: [String: FuelQuotaPluginSnapshot] = [:]
      for (rawKey, rawVal) in providers {
        guard let dict = rawVal as? [String: Any],
          hasNoProviderError(dict),
          let canonical = canonicalProviderID(
            rawProvider: rawKey, rawSource: dict["source"] as? String)
        else {
          continue
        }
        let itemDate =
          AntigravityLocalServerQuotaPlugin.parseTimestamp(
            dict["updatedAt"] ?? dict["generatedAt"])
          ?? outerDate
        if let itemDate, now.timeIntervalSince(itemDate) > snapshotTTL {
          continue
        }
        if let snap = parseWindowPair(dict, pluginID: pluginID, observedAt: itemDate, now: now) {
          result[canonical] = snap
        }
      }
      return result
    }

    return [:]
  }

  private static func hasNoProviderError(_ dict: [String: Any]) -> Bool {
    guard let err = dict["error"] else { return true }
    if err is NSNull { return true }
    if let str = err as? String, str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return true
    }
    return false
  }

  private static func parseEntriesArray(
    _ entries: [[String: Any]],
    enabledSet: Set<String>?,
    outerDate: Date?,
    pluginID: String,
    snapshotTTL: TimeInterval,
    now: Date
  ) -> [String: FuelQuotaPluginSnapshot] {
    var result: [String: FuelQuotaPluginSnapshot] = [:]
    for entry in entries {
      guard hasNoProviderError(entry) else { continue }
      let rawProvider =
        (entry["provider"] as? String)
        ?? (entry["providerID"] as? String)
        ?? (entry["id"] as? String)
      guard let rawProvider else { continue }
      if let enabledSet, !enabledSet.contains(rawProvider.lowercased()) {
        continue
      }
      let rawSource = entry["source"] as? String
      guard let canonical = canonicalProviderID(rawProvider: rawProvider, rawSource: rawSource)
      else {
        continue
      }
      let entryDate =
        AntigravityLocalServerQuotaPlugin.parseTimestamp(
          entry["updatedAt"] ?? entry["generatedAt"])
        ?? outerDate
      if let entryDate, now.timeIntervalSince(entryDate) > snapshotTTL {
        continue
      }
      let container = (entry["usage"] as? [String: Any]) ?? entry
      if let snap = parseWindowPair(container, pluginID: pluginID, observedAt: entryDate, now: now)
      {
        result[canonical] = snap
      }
    }
    return result
  }

  /// Maps external provider keys strictly to `codex`, `antigravity`, `gemini_app`, or `claude`.
  /// Never merges `gemini` with `antigravity`, and explicitly drops deprecated `gemini-cli` sources.
  static func canonicalProviderID(rawProvider: String, rawSource: String?) -> String? {
    let key = rawProvider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let source = rawSource?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

    switch key {
    case "codex", "openai-codex":
      return FuelProviderID.codex
    case "antigravity", "agy":
      return FuelProviderID.antigravity
    case "gemini_app", "gemini-app", "geminiapp":
      return FuelProviderID.geminiApp
    case "gemini":
      if let source,
        source == "cli" || source == "gemini-cli" || source == "oauth" || source == "api"
      {
        return nil
      }
      return FuelProviderID.geminiApp
    case "claude", "claude-code":
      return FuelProviderID.claude
    default:
      return nil
    }
  }

  fileprivate static func parseWindowPair(
    _ dict: [String: Any],
    pluginID: String,
    observedAt: Date?,
    now: Date
  ) -> FuelQuotaPluginSnapshot? {
    let rawPrimary = dict["primary"] as? [String: Any]
    let rawSecondary = dict["secondary"] as? [String: Any]

    let pMins =
      (rawPrimary?["windowMinutes"] as? NSNumber)?.intValue
      ?? (rawPrimary?["window_minutes"] as? NSNumber)?.intValue
    let sMins =
      (rawSecondary?["windowMinutes"] as? NSNumber)?.intValue
      ?? (rawSecondary?["window_minutes"] as? NSNumber)?.intValue

    // Normalize window order when a provider (such as Antigravity CLI) reports 7d (10080m) in `primary`
    // and 5h (300m) in `secondary`, so `primaryWindow` is consistently the 5h session window.
    var orderedPrimary: [String: Any]?
    var orderedSecondary: [String: Any]?
    if let pMins, pMins >= 1_440, let sMins, sMins <= 720 {
      orderedPrimary = rawSecondary
      orderedSecondary = rawPrimary
    } else if rawSecondary == nil, let pMins, pMins >= 1_440 {
      orderedPrimary = nil
      orderedSecondary = rawPrimary
    } else {
      orderedPrimary = rawPrimary
      orderedSecondary = rawSecondary
    }

    // Prefer concrete Gemini/primary model buckets in `extraRateWindows` (used by CodexBar 0.17+ for Antigravity)
    // so an unused 3rd-party `Claude/GPT` secondary bucket does not mask an active `Gemini 5-hour` window.
    if let extras = dict["extraRateWindows"] as? [[String: Any]], !extras.isEmpty {
      struct ExtraCandidate {
        let isGemini: Bool
        let minutes: Int
        let used: Double
        let dict: [String: Any]
      }
      var candidates: [ExtraCandidate] = []
      for item in extras {
        guard let win = item["window"] as? [String: Any] else { continue }
        let mins =
          (win["windowMinutes"] as? NSNumber)?.intValue
          ?? (win["window_minutes"] as? NSNumber)?.intValue ?? 0
        let used =
          (win["usedPercent"] as? NSNumber)?.doubleValue
          ?? (win["used_percent"] as? NSNumber)?.doubleValue ?? 0
        let tag = "\((item["id"] as? String) ?? "") \((item["title"] as? String) ?? "")"
          .lowercased()
        candidates.append(
          ExtraCandidate(
            isGemini: tag.contains("gemini"),
            minutes: mins,
            used: used,
            dict: win
          )
        )
      }
      func pickBest(_ pool: [ExtraCandidate]) -> [String: Any]? {
        guard !pool.isEmpty else { return nil }
        let geminiPool = pool.filter(\.isGemini)
        let target = geminiPool.isEmpty ? pool : geminiPool
        return target.max(by: { $0.used < $1.used })?.dict
      }
      if let best5h = pickBest(candidates.filter { $0.minutes > 0 && $0.minutes <= 720 }) {
        orderedPrimary = best5h
      }
      if let best7d = pickBest(candidates.filter { $0.minutes >= 1_440 }) {
        orderedSecondary = best7d
      }
    }

    let primary = DualTrackFuelCollector.parseRateWindow(
      orderedPrimary,
      defaultLabel: "5h 会话窗口",
      now: now
    )
    let secondary = DualTrackFuelCollector.parseRateWindow(
      orderedSecondary,
      defaultLabel: "7d 周限额",
      now: now
    )
    guard primary != nil || secondary != nil else { return nil }
    return FuelQuotaPluginSnapshot(
      pluginID: pluginID,
      primaryWindow: primary,
      secondaryWindow: secondary,
      observedAt: observedAt
    )
  }

  private func cliCacheFileURL() -> URL {
    homeDirectory.appendingPathComponent(
      ".local/state/opl-fleet/fuel-plugins/.codexbar-cli-cache.json")
  }

  /// Strictly limited to non-TCC user dotfiles (`~/.local/state/...`); NEVER touches `~/Library/Group Containers`
  /// or `~/Library/Application Support/CodexBar`.
  public func nonTCCSnapshotCandidatePaths() -> [String] {
    candidateURLs().map { $0.0.path }
  }

  private func candidateURLs() -> [(URL, Bool, TimeInterval)] {
    var urls: [(URL, Bool, TimeInterval)] = []
    if let explicitCacheURL {
      urls.append((explicitCacheURL, true, snapshotTTL))
    }
    urls.append(
      (
        homeDirectory.appendingPathComponent(".local/state/codexbar/quota.json"),
        false,
        snapshotTTL
      )
    )
    // Read `.codexbar-cli-cache.json` refreshed by privileged `OPL Fleet Host` (`com.opl.agent-daemon`)
    // up to `snapshotTTL` (45m) so unprivileged `OPLFleetAgent.app` never triggers browser/container TCC prompts.
    urls.append((cliCacheFileURL(), false, snapshotTTL))
    return urls
  }

  private static func resolveCLIExecutable(homeDirectory: URL) -> String? {
    let appRoot = "/" + "Applications"
    let candidates = [
      "/opt/homebrew/bin/codexbar",
      "/usr/local/bin/codexbar",
      homeDirectory.appendingPathComponent(".local/bin/codexbar").path,
      "\(appRoot)/CodexBar.app/Contents/Helpers/CodexBarCLI",
    ]
    for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
      return path
    }
    return nil
  }

  /// Standalone fallback (only reached when `OPL Fleet Host` cache is absent): queries ONLY non-browser
  /// CLI/OAuth providers (`codex`, `antigravity`) so unprivileged `OPLFleetAgent.app` NEVER triggers
  /// macOS cross-app browser profile TCC prompts.
  private static func invokeCodexBarCLI(homeDirectory: URL) -> Data? {
    #if os(macOS)
      guard let executable = resolveCLIExecutable(homeDirectory: homeDirectory) else {
        return nil
      }
      var mergedEntries: [[String: Any]] = []
      for safeProvider in ["codex", "antigravity"] {
        guard
          let data = runSingleSafeProviderCLI(
            executable: executable,
            provider: safeProvider,
            homeDirectory: homeDirectory
          ),
          let parsed = try? JSONSerialization.jsonObject(with: data)
        else {
          continue
        }
        if let arr = parsed as? [[String: Any]] {
          mergedEntries.append(contentsOf: arr)
        } else if let obj = parsed as? [String: Any] {
          mergedEntries.append(obj)
        }
      }
      guard !mergedEntries.isEmpty else { return nil }
      return try? JSONSerialization.data(withJSONObject: mergedEntries)
    #else
      return nil
    #endif
  }

  #if os(macOS)
    private static func runSingleSafeProviderCLI(
      executable: String,
      provider: String,
      homeDirectory: URL
    ) -> Data? {
      let proc = Process()
      proc.executableURL = URL(fileURLWithPath: executable)
      proc.arguments = ["usage", "--format", "json", "--provider", provider]
      var env = ProcessInfo.processInfo.environment
      env["HOME"] = homeDirectory.path
      env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
      let existingPath = env["PATH"] ?? "/usr/bin:/bin"
      if !existingPath.contains("/opt/homebrew/bin") {
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(existingPath)"
      }
      proc.environment = env

      let outPipe = Pipe()
      proc.standardOutput = outPipe
      proc.standardError = FileHandle.nullDevice

      let outBox = DataResultBox()
      let readGroup = DispatchGroup()
      readGroup.enter()
      DispatchQueue.global(qos: .utility).async {
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        if !data.isEmpty, data.count <= 1_048_576 {
          outBox.store(data)
        }
        readGroup.leave()
      }

      let termSema = DispatchSemaphore(value: 0)
      proc.terminationHandler = { _ in termSema.signal() }
      do {
        try proc.run()
      } catch {
        try? outPipe.fileHandleForReading.close()
        return nil
      }

      if termSema.wait(timeout: .now() + 6.0) == .timedOut {
        proc.terminate()
        _ = readGroup.wait(timeout: .now() + 0.5)
        return nil
      }
      _ = readGroup.wait(timeout: .now() + 1.0)
      return outBox.load()
    }
  #endif

  private static func persistCLICacheAtomically(_ data: Data, to targetURL: URL) {
    let dir = targetURL.deletingLastPathComponent()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let tmp = dir.appendingPathComponent(".codexbar-cli-cache.\(UUID().uuidString).tmp")
    guard (try? data.write(to: tmp, options: [.atomic])) != nil else { return }
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
    if FileManager.default.fileExists(atPath: targetURL.path) {
      _ = try? FileManager.default.replaceItemAt(targetURL, withItemAt: tmp)
    } else {
      try? FileManager.default.moveItem(at: tmp, to: targetURL)
    }
  }
}

private final class CodexBarCLIMemoCache: @unchecked Sendable {
  static let shared = CodexBarCLIMemoCache()

  private struct Entry {
    let snapshots: [String: FuelQuotaPluginSnapshot]
    let expiresAt: Date
  }

  private let lock = NSLock()
  private var entries: [String: Entry] = [:]

  func lookup(key: String, now: Date) -> [String: FuelQuotaPluginSnapshot]? {
    lock.lock()
    defer { lock.unlock() }
    guard let entry = entries[key], now < entry.expiresAt else { return nil }
    return entry.snapshots
  }

  func store(
    key: String,
    snapshots: [String: FuelQuotaPluginSnapshot],
    ttl: TimeInterval,
    now: Date
  ) {
    lock.lock()
    entries[key] = Entry(snapshots: snapshots, expiresAt: now.addingTimeInterval(ttl))
    lock.unlock()
  }
}

// MARK: - 4. OPL Sidecar Fuel Plugin Directory (`~/.local/state/opl-fleet/fuel-plugins/*.json`)

/// Reads optional per-provider sidecar quota files (including raw Gemini App `GXU_FIVE_HOURLY` / `GXU_WEEKLY` pools).
/// Fails open (`nil`) whenever files are absent, expired, or invalid.
public struct SidecarDirectoryQuotaPlugin: FuelQuotaPlugin {
  public let pluginID = "opl-fuel-sidecar"
  public let supportedProviderIDs: Set<String> = [
    FuelProviderID.codex,
    FuelProviderID.antigravity,
    FuelProviderID.geminiApp,
    FuelProviderID.claude,
  ]

  public let directoryURL: URL
  public let snapshotTTL: TimeInterval

  public init(
    directoryURL: URL,
    snapshotTTL: TimeInterval = 45 * 60
  ) {
    self.directoryURL = directoryURL
    self.snapshotTTL = max(60, snapshotTTL)
  }

  public static func defaultDirectoryURL(
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> URL {
    if let raw = environment["OPL_FLEET_FUEL_PLUGIN_DIR"]?
      .trimmingCharacters(in: .whitespacesAndNewlines),
      !raw.isEmpty
    {
      return URL(fileURLWithPath: NSString(string: raw).expandingTildeInPath, isDirectory: true)
    }
    return homeDirectory.appendingPathComponent(".local/state/opl-fleet/fuel-plugins", isDirectory: true)
  }

  public func fetchQuota(for providerID: String, now: Date) -> FuelQuotaPluginSnapshot? {
    guard supportedProviderIDs.contains(providerID) else { return nil }
    let filenames: [String]
    if providerID == FuelProviderID.geminiApp {
      filenames = ["gemini_app.json", "gemini-app.json"]
    } else {
      filenames = ["\(providerID).json"]
    }

    for name in filenames {
      let fileURL = directoryURL.appendingPathComponent(name)
      guard FileManager.default.fileExists(atPath: fileURL.path),
        let data = try? Data(contentsOf: fileURL, options: [.mappedIfSafe]),
        data.count <= 524_288
      else {
        continue
      }
      if let snap = Self.parseSidecarData(
        data,
        for: providerID,
        pluginID: pluginID,
        snapshotTTL: snapshotTTL,
        now: now
      ) {
        return snap
      }
    }
    return nil
  }

  public static func parseSidecarData(
    _ data: Data,
    for providerID: String,
    pluginID: String = "opl-fuel-sidecar",
    snapshotTTL: TimeInterval = 45 * 60,
    now: Date = Date()
  ) -> FuelQuotaPluginSnapshot? {
    guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      root["error"] == nil
    else {
      return nil
    }
    let observedAt = AntigravityLocalServerQuotaPlugin.parseTimestamp(
      root["updatedAt"] ?? root["generatedAt"]
    )
    if let observedAt, now.timeIntervalSince(observedAt) > snapshotTTL {
      return nil
    }

    if let direct = CodexBarQuotaPlugin.parseWindowPair(
      root, pluginID: pluginID, observedAt: observedAt, now: now)
    {
      return direct
    }

    if providerID == FuelProviderID.geminiApp {
      return parseGeminiAppPools(root, pluginID: pluginID, observedAt: observedAt, now: now)
    }
    return nil
  }

  /// Parses Gemini App (`gemini.google.com/usage`) `GXU_FIVE_HOURLY` & `GXU_WEEKLY` budget pools.
  public static func parseGeminiAppPools(
    _ root: [String: Any],
    pluginID: String = "opl-fuel-sidecar",
    observedAt: Date? = nil,
    now: Date = Date()
  ) -> FuelQuotaPluginSnapshot? {
    let pools: [[String: Any]]? =
      (root["pools"] as? [[String: Any]])
      ?? (((((root["data"] as? [String: Any])?["viewer"] as? [String: Any])?["rpcs"]
        as? [String: Any])?["getUsageInfo"] as? [String: Any])?["pools"] as? [[String: Any]])
    guard let pools, !pools.isEmpty else { return nil }

    var primary: SubscriptionRateWindow?
    var secondary: SubscriptionRateWindow?

    for pool in pools {
      let poolType =
        ((pool["budgetPoolType"] as? String)
          ?? (pool["budget_pool_type"] as? String)
          ?? (pool["type"] as? String)
          ?? "").uppercased()

      let rawPct: Double?
      if let directPct = (pool["usedPercent"] as? NSNumber)?.doubleValue
        ?? (pool["used_percent"] as? NSNumber)?.doubleValue
      {
        rawPct = directPct
      } else if let fracOrPct = (pool["percentageUsed"] as? NSNumber)?.doubleValue
        ?? (pool["pct_used"] as? NSNumber)?.doubleValue
      {
        // `GEMINI_WEB_GRAPHQL` `percentageUsed` is a 0...1 fraction; values > 1 are already whole percents.
        rawPct = (fracOrPct > 0 && fracOrPct <= 1.0) ? (fracOrPct * 100.0) : fracOrPct
      } else {
        rawPct = nil
      }
      guard let usedPercent = rawPct, usedPercent.isFinite else { continue }

      let gxu = pool["gxu"] as? [String: Any]
      let resetsAt = AntigravityLocalServerQuotaPlugin.parseTimestamp(
        gxu?["windowRefreshesAt"]
          ?? gxu?["window_refreshes_at"]
          ?? pool["windowRefreshesAt"]
          ?? pool["window_refreshes_at"]
          ?? pool["resetsAt"]
      )

      let makeWin = { (label: String) -> SubscriptionRateWindow in
        if let resetsAt, resetsAt <= now {
          return SubscriptionRateWindow(
            label: label, usedPercent: 0, resetsAt: resetsAt, resetHint: "已重置")
        }
        let hint = resetsAt.map { DualTrackFuelCollector.formatCountdown(to: $0, from: now) }
        return SubscriptionRateWindow(
          label: label,
          usedPercent: usedPercent,
          resetsAt: resetsAt,
          resetHint: hint
        )
      }

      if poolType.contains("GXU_FIVE_HOURLY") || poolType.contains("5H") {
        primary = makeWin("5h 会话窗口")
      } else if poolType.contains("GXU_WEEKLY") || poolType.contains("WEEKLY") {
        secondary = makeWin("7d 周限额")
      }
    }

    guard primary != nil || secondary != nil else { return nil }
    return FuelQuotaPluginSnapshot(
      pluginID: pluginID,
      primaryWindow: primary,
      secondaryWindow: secondary,
      observedAt: observedAt
    )
  }
}
