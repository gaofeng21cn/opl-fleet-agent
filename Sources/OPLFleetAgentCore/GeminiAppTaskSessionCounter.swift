import Foundation

/// Counts recently active Gemini for Mac (`Gemini.app`) local task workspaces under `~/.gemini/tasks`
/// without inspecting workspace filenames, prompts, or artifacts. Fails open (`0`) when absent.
public struct GeminiAppTaskSessionCounter: Sendable {
  public let tasksRootURL: URL
  public let activeWindowSeconds: TimeInterval

  public init(
    tasksRootURL: URL = GeminiAppTaskSessionCounter.defaultTasksRootURL(),
    activeWindowSeconds: TimeInterval = 120
  ) {
    self.tasksRootURL = tasksRootURL
    self.activeWindowSeconds = max(1, activeWindowSeconds)
  }

  public static func defaultTasksRootURL(
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> URL {
    if let raw = environment["GEMINI_APP_TASKS_HOME"]?
      .trimmingCharacters(in: .whitespacesAndNewlines),
      !raw.isEmpty
    {
      return URL(fileURLWithPath: NSString(string: raw).expandingTildeInPath, isDirectory: true)
    }
    return homeDirectory
      .appendingPathComponent(".gemini", isDirectory: true)
      .appendingPathComponent("tasks", isDirectory: true)
  }

  public func activeSessionCount(now: Date = Date()) -> Int {
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: tasksRootURL.path, isDirectory: &isDir),
      isDir.boolValue
    else {
      return 0
    }
    guard
      let entries = try? FileManager.default.contentsOfDirectory(
        at: tasksRootURL,
        includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
        options: [.skipsHiddenFiles]
      )
    else {
      return 0
    }

    let cutoff = now.addingTimeInterval(-activeWindowSeconds)
    var count = 0
    for dir in entries {
      guard
        let vals = try? dir.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey]),
        vals.isDirectory == true
      else {
        continue
      }
      var newest = vals.contentModificationDate ?? .distantPast
      let workspaceSubdir = dir.appendingPathComponent("workspace", isDirectory: true)
      if let wsVals = try? workspaceSubdir.resourceValues(forKeys: [.contentModificationDateKey]),
        let wsMtime = wsVals.contentModificationDate,
        wsMtime > newest
      {
        newest = wsMtime
      }
      if newest >= cutoff {
        count += 1
      }
    }
    return count
  }
}
