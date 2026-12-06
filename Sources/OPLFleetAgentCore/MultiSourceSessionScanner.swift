import Foundation

public actor MultiSourceSessionScanner {
  private let codexScanner: SessionScanner
  private let antigravityDesktopScanner: AntigravitySessionScanner?
  private let antigravityCLIScanner: AntigravitySessionScanner?
  private var codexEnabled: Bool
  private var antigravityEnabled: Bool

  public init(
    configuration: UsageSourceConfiguration = UsageSourceConfiguration(),
    calendar: Calendar = .current,
    activeFileHorizon: TimeInterval = 65 * 60
  ) {
    codexEnabled = configuration.codexEnabled
    antigravityEnabled = configuration.antigravityEnabled
    codexScanner = SessionScanner(
      codexHome: configuration.codexHome,
      calendar: calendar,
      activeFileHorizon: activeFileHorizon
    )
    let cliRoots = configuration.antigravityBrainRoots.filter { Self.isAntigravityCLIBrainRoot($0) }
    let desktopRoots = configuration.antigravityBrainRoots.filter { !Self.isAntigravityCLIBrainRoot($0) }
    antigravityDesktopScanner =
      desktopRoots.isEmpty
      ? nil
      : AntigravitySessionScanner(
        brainRoots: desktopRoots,
        activeFileHorizon: activeFileHorizon
      )
    antigravityCLIScanner =
      cliRoots.isEmpty
      ? nil
      : AntigravitySessionScanner(
        brainRoots: cliRoots,
        activeFileHorizon: activeFileHorizon
      )
  }

  static func isAntigravityCLIBrainRoot(_ url: URL) -> Bool {
    let standardized = url.standardizedFileURL
    let defaultCLIBrain = AntigravitySessionScanner.defaultAntigravityCLIHome()
      .appendingPathComponent("brain", isDirectory: true)
      .standardizedFileURL
    if standardized == defaultCLIBrain {
      return true
    }
    return standardized.pathComponents.contains { component in
      let lower = component.lowercased()
      return lower == "antigravity-cli" || lower == "antigravity_cli"
    }
  }

  public func setEnabled(_ enabled: Bool, for source: UsageSourceKind) {
    switch source {
    case .codex:
      codexEnabled = enabled
    case .antigravity:
      antigravityEnabled = enabled
    }
  }

  public func isEnabled(_ source: UsageSourceKind) -> Bool {
    switch source {
    case .codex:
      codexEnabled
    case .antigravity:
      antigravityEnabled
    }
  }

  public func refresh(now: Date = Date()) async -> MultiSourceUsageSnapshot {
    let codexTask: Task<SourceScanResult?, Never>? =
      codexEnabled
      ? Task { await codexScanner.refreshResult(now: now) }
      : nil
    let agyDesktopTask: Task<SourceScanResult?, Never>? =
      (antigravityEnabled && antigravityDesktopScanner != nil)
      ? Task { await antigravityDesktopScanner!.refreshResult(now: now) }
      : nil
    let agyCLITask: Task<SourceScanResult?, Never>? =
      (antigravityEnabled && antigravityCLIScanner != nil)
      ? Task { await antigravityCLIScanner!.refreshResult(now: now) }
      : nil

    let codexResult = await codexTask?.value
    let agyDesktopResult = await agyDesktopTask?.value
    let agyCLIResult = await agyCLITask?.value
    let antigravityResult: SourceScanResult? =
      antigravityEnabled
      ? mergeAntigravityResults(
        [agyDesktopResult, agyCLIResult].compactMap { $0 },
        now: now
      )
      : nil

    var enabledResults: [SourceScanResult] = []
    var breakdowns: [UsageSourceBreakdown] = []

    if let codexResult {
      enabledResults.append(codexResult)
      breakdowns.append(
        UsageSourceBreakdown(source: .codex, enabled: true, snapshot: codexResult.snapshot)
      )
    } else {
      breakdowns.append(
        UsageSourceBreakdown(
          source: .codex,
          enabled: false,
          snapshot: .empty(at: now, status: .ready)
        )
      )
    }

    if let antigravityResult {
      enabledResults.append(antigravityResult)
      breakdowns.append(
        UsageSourceBreakdown(
          source: .antigravity,
          enabled: true,
          snapshot: antigravityResult.snapshot
        )
      )
    } else {
      breakdowns.append(
        UsageSourceBreakdown(
          source: .antigravity,
          enabled: false,
          snapshot: .empty(at: now, status: .ready)
        )
      )
    }

    let combined = combine(results: enabledResults, now: now)
    return MultiSourceUsageSnapshot(
      combined: combined,
      sources: breakdowns,
      antigravityDesktop: agyDesktopResult?.snapshot,
      antigravityCLI: agyCLIResult?.snapshot
    )
  }

  private func mergeAntigravityResults(_ results: [SourceScanResult], now: Date) -> SourceScanResult {
    guard !results.isEmpty else {
      return SourceScanResult(
        events: [],
        activeSessions: 0,
        malformedRelevantLines: 0,
        status: .sessionsDirectoryMissing,
        snapshot: .empty(at: now, status: .sessionsDirectoryMissing)
      )
    }
    if results.count == 1 {
      return results[0]
    }
    let readyResults = results.filter { $0.status == .ready }
    let activeResults = readyResults.isEmpty ? results : readyResults
    var seenKeys: Set<String> = []
    var mergedEvents: [UsageEvent] = []
    var activeSessions = 0
    var malformedRelevantLines = 0
    for result in activeResults {
      activeSessions += result.activeSessions
      malformedRelevantLines += result.malformedRelevantLines
      for event in result.events where seenKeys.insert(event.deduplicationKey).inserted {
        mergedEvents.append(event)
      }
    }
    let combinedSnapshot = combine(results: results, now: now)
    let status: CollectionStatus =
      !readyResults.isEmpty
      ? .ready
      : (results.contains { $0.status == .readFailed } ? .readFailed : .sessionsDirectoryMissing)
    return SourceScanResult(
      events: mergedEvents,
      activeSessions: activeSessions,
      malformedRelevantLines: malformedRelevantLines,
      status: status,
      snapshot: combinedSnapshot
    )
  }

  private func combine(results: [SourceScanResult], now: Date) -> UsageSnapshot {
    guard !results.isEmpty else {
      return .empty(at: now, status: .sessionsDirectoryMissing)
    }

    let readyResults = results.filter { $0.status == .ready }
    if !readyResults.isEmpty {
      var seenKeys: Set<String> = []
      var mergedEvents: [UsageEvent] = []
      var activeSessions = 0
      var malformedRelevantLines = 0

      for result in readyResults {
        activeSessions += result.activeSessions
        malformedRelevantLines += result.malformedRelevantLines
        for event in result.events where seenKeys.insert(event.deduplicationKey).inserted {
          mergedEvents.append(event)
        }
      }

      return UsageMetricsCalculator.snapshot(
        events: mergedEvents,
        now: now,
        activeSessions: activeSessions,
        malformedRelevantLines: malformedRelevantLines
      )
    }

    let malformed = results.reduce(0) { $0 + $1.malformedRelevantLines }
    let status: CollectionStatus =
      results.contains { $0.status == .readFailed } ? .readFailed : .sessionsDirectoryMissing
    return UsageSnapshot(
      generatedAt: now,
      oneMinute: .empty(windowSeconds: 60),
      fiveMinutes: .empty(windowSeconds: 300),
      thirtyMinutes: .empty(windowSeconds: 1_800),
      oneHour: .empty(windowSeconds: 3_600),
      activeSessions: 0,
      malformedRelevantLines: malformed,
      status: status
    )
  }
}
