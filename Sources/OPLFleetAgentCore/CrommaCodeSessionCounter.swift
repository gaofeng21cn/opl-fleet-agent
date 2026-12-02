import Foundation

/// Reads only aggregate harness counts (`agent` and `updated`) from CrommaCode's
/// local `sessions.json` index without decoding titles, paths, session IDs, or prompts.
public struct CrommaCodeSessionCounter: Sendable {
  public let sessionsFileURL: URL
  public let activeWindowSeconds: TimeInterval

  public init(sessionsFileURL: URL, activeWindowSeconds: TimeInterval = 120) {
    self.sessionsFileURL = sessionsFileURL
    self.activeWindowSeconds = max(1, activeWindowSeconds)
  }

  public static func defaultSessionsFileURL(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> URL {
    if let rawHome = environment["CROMMACODE_HOME"]?
      .trimmingCharacters(in: .whitespacesAndNewlines),
      !rawHome.isEmpty
    {
      return URL(fileURLWithPath: rawHome, isDirectory: true)
        .appendingPathComponent("sessions.json")
    }
    return FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(".crommacode", isDirectory: true)
      .appendingPathComponent("sessions.json")
  }

  public func activeSessionsByHarness(now: Date = Date()) -> [String: Int] {
    guard let data = try? Data(contentsOf: sessionsFileURL) else { return [:] }
    return Self.parseActiveSessionsByHarness(
      from: data,
      now: now,
      activeWindowSeconds: activeWindowSeconds
    )
  }

  public static func parseActiveSessionsByHarness(
    from data: Data,
    now: Date,
    activeWindowSeconds: TimeInterval = 120
  ) -> [String: Int] {
    guard let document = try? JSONDecoder().decode(RawDocument.self, from: data),
      let sessions = document.sessions
    else {
      return [:]
    }
    let window = max(1, activeWindowSeconds)
    let nowSec = now.timeIntervalSince1970
    var counts: [String: Int] = [:]
    for entry in sessions {
      guard let rawUpdated = entry.updated, rawUpdated.isFinite,
        let rawAgent = entry.agent,
        let harness = normalizedHarnessKey(rawAgent)
      else { continue }
      let ts = rawUpdated > 10_000_000_000 ? rawUpdated / 1000.0 : rawUpdated
      let age = nowSec - ts
      guard age >= -300, age <= window else { continue }
      counts[harness, default: 0] += 1
    }
    return counts
  }

  static func normalizedHarnessKey(_ rawAgent: String) -> String? {
    let lowered = rawAgent.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !lowered.isEmpty else { return nil }
    if lowered.contains("codex") { return "codex" }
    if lowered.contains("antigravity") || lowered == "agy" { return "antigravity" }
    if lowered.contains("claude") { return "claude" }
    if lowered.contains("gemini") { return "gemini" }
    if lowered.contains("opencode") { return "opencode" }
    if lowered.contains("cursor") { return "cursor" }
    return "other"
  }

  private struct RawDocument: Decodable {
    let sessions: [RawSession]?
  }

  private struct RawSession: Decodable {
    let agent: String?
    let updated: Double?
  }
}
