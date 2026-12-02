import Foundation
import XCTest

@testable import OPLFleetAgentCore

final class CrommaCodeSessionCounterTests: XCTestCase {
  func testParsesActiveSessionsAndNormalizesHarnessKeysSafely() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let json = #"""
      {
        "schema": "crommacode.sessions.v1",
        "version": 1,
        "sessions": [
          {
            "agent": "codex",
            "updated": 1799999990,
            "title": "sensitive prompt title that must be ignored",
            "id": "sess-secret-id",
            "session_uid": "uid-secret",
            "home": "/private/secret/home",
            "root": "/private/secret/repo"
          },
          {
            "agent": "antigravity",
            "updated": 1799999940
          },
          {
            "agent": "agy",
            "updated": 1799999900
          },
          {
            "agent": "claude-code",
            "updated": 1799999980000
          },
          {
            "agent": "gemini-cli",
            "updated": 1799999880
          },
          {
            "agent": "opencode",
            "updated": 1799999970
          },
          {
            "agent": "cursor",
            "updated": 1799999995
          },
          {
            "agent": "kimi",
            "updated": 1799999950
          },
          {
            "agent": "codex",
            "updated": 1799999879
          },
          {
            "agent": "   ",
            "updated": 1799999999
          }
        ]
      }
      """#

    let counts = CrommaCodeSessionCounter.parseActiveSessionsByHarness(
      from: Data(json.utf8),
      now: now,
      activeWindowSeconds: 120
    )

    XCTAssertEqual(
      counts,
      [
        "codex": 1,
        "antigravity": 2,
        "claude": 1,
        "gemini": 1,
        "opencode": 1,
        "cursor": 1,
        "other": 1,
      ]
    )
  }

  func testReturnsEmptyMapForMissingOrMalformedSessionsFile() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("cromma-counter-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let missingURL = tempDir.appendingPathComponent("missing.json")
    XCTAssertEqual(
      CrommaCodeSessionCounter(sessionsFileURL: missingURL).activeSessionsByHarness(), [:])

    let corruptURL = tempDir.appendingPathComponent("corrupt.json")
    try Data("{bad-json".utf8).write(to: corruptURL)
    XCTAssertEqual(
      CrommaCodeSessionCounter(sessionsFileURL: corruptURL).activeSessionsByHarness(), [:])
  }

  func testDefaultSessionsFileURLHonorsCrommaCodeHomeEnvironment() {
    let customURL = CrommaCodeSessionCounter.defaultSessionsFileURL(
      environment: ["CROMMACODE_HOME": "/tmp/custom-crommacode"]
    )
    XCTAssertEqual(customURL.standardizedFileURL.path, "/tmp/custom-crommacode/sessions.json")
  }
}
