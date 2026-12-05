import Foundation
import OPLFleetAgentCore
import XCTest

final class DualTrackFuelCollectorTests: XCTestCase {
  func testGatewayActiveOverridesLocalSubscriptionAndMarksBackupAvailable() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("dual-track-fuel-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let codexHome = root.appendingPathComponent(".codex", isDirectory: true)
    let claudeHome = root.appendingPathComponent(".claude", isDirectory: true)
    let oplGatewayCreds = root.appendingPathComponent(".opl/state/gateway", isDirectory: true)
    let agySubDir = root.appendingPathComponent(".gemini/antigravity", isDirectory: true)

    try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: claudeHome, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: oplGatewayCreds, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: agySubDir, withIntermediateDirectories: true)

    // Local ChatGPT subscription session exists, AND config.toml points to 模型网关.
    try Data(#"{"tokens":{"access_token":"sub-jwt-placeholder"}}"#.utf8)
      .write(to: codexHome.appendingPathComponent("auth.json"))
    let codexConfig = """
      model_provider = "opl"

      [model_providers.opl]
      base_url = "https://gateway.medopl.com/v1"
      """
    try Data(codexConfig.utf8).write(to: codexHome.appendingPathComponent("config.toml"))

    // Claude has local subscription credentials, AND Gateway routing override is active.
    try Data(#"{"claudeAiOauth":true}"#.utf8)
      .write(to: claudeHome.appendingPathComponent(".credentials.json"))

    // AGY has 模型网关 gemini-credentials.json AND local antigravity dir.
    try Data(#"{"group":"gemini"}"#.utf8)
      .write(to: oplGatewayCreds.appendingPathComponent("gemini-credentials.json"))

    let collector = DualTrackFuelCollector(
      homeDirectory: root,
      codexHome: codexHome,
      claudeHome: claudeHome
    )

    let statuses = collector.collect(
      gatewayRoutingModes: ["claude": "gateway_active"],
      gatewayOriginHost: "gateway.medopl.com"
    )

    let codex = try XCTUnwrap(statuses.first { $0.providerID == "codex" })
    XCTAssertEqual(codex.billingMode, .oplGatewayAPIKey)
    XCTAssertEqual(codex.gatewayGroupSlug, "codex")
    XCTAssertTrue(codex.backupSubscriptionAvailable)
    XCTAssertNil(codex.primaryWindow)

    let claude = try XCTUnwrap(statuses.first { $0.providerID == "claude" })
    XCTAssertEqual(claude.billingMode, .oplGatewayAPIKey)
    XCTAssertEqual(claude.gatewayGroupSlug, "claude")
    XCTAssertTrue(claude.backupSubscriptionAvailable)

    let agy = try XCTUnwrap(statuses.first { $0.providerID == "agy" })
    XCTAssertEqual(agy.billingMode, .oplGatewayAPIKey)
    XCTAssertEqual(agy.gatewayGroupSlug, "gemini")
    XCTAssertTrue(agy.backupSubscriptionAvailable)
  }

  func testOfficialSubscriptionParsesNativeCodexSessionRateLimitsAndCountdowns() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("dual-track-sub-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let codexHome = root.appendingPathComponent(".codex", isDirectory: true)
    let sessionsDir = codexHome.appendingPathComponent("sessions/2026/12/05", isDirectory: true)
    try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)

    try Data(#"{"tokens":{"access_token":"sub-jwt-placeholder"}}"#.utf8)
      .write(to: codexHome.appendingPathComponent("auth.json"))

    let now = Date(timeIntervalSince1970: 1_765_000_000)
    let reset5h = Int(now.addingTimeInterval(2 * 3600 + 15 * 60).timeIntervalSince1970)
    let reset7d = Int(now.addingTimeInterval(3 * 86400 + 4 * 3600).timeIntervalSince1970)
    let sessionLog = """
      {"type":"session_meta","payload":{"id":"s1"}}
      {"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":34.0,"window_minutes":300,"resets_at":\(reset5h)},"secondary":{"used_percent":18.5,"window_minutes":10080,"resets_at":\(reset7d)}}}}
      """
    let logFile = sessionsDir.appendingPathComponent("rollout-test.jsonl")
    try Data(sessionLog.utf8).write(to: logFile)
    try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: logFile.path)

    let collector = DualTrackFuelCollector(homeDirectory: root, codexHome: codexHome)
    let statuses = collector.collect(now: now)

    let codex = try XCTUnwrap(statuses.first { $0.providerID == "codex" })
    XCTAssertEqual(codex.billingMode, .officialSubscription)
    let primary = try XCTUnwrap(codex.primaryWindow)
    XCTAssertEqual(primary.label, "5h 会话窗口")
    XCTAssertEqual(primary.usedPercent, 34.0, accuracy: 0.01)
    XCTAssertEqual(primary.remainingPercent, 66.0, accuracy: 0.01)
    XCTAssertEqual(primary.resetHint, "2h 15m 后重置")

    let secondary = try XCTUnwrap(codex.secondaryWindow)
    XCTAssertEqual(secondary.label, "7d 周限额")
    XCTAssertEqual(secondary.remainingPercent, 81.5, accuracy: 0.01)
    XCTAssertEqual(secondary.resetHint, "3d 4h 后重置")
  }

  func testCustomThirdPartyEndpointResolvesToCustomAPIKey() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("dual-track-custom-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let codexHome = root.appendingPathComponent(".codex", isDirectory: true)
    let claudeHome = root.appendingPathComponent(".claude", isDirectory: true)
    try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: claudeHome, withIntermediateDirectories: true)

    let codexConfig = """
      model_provider = "openrouter"

      [model_providers.openrouter]
      base_url = "https://openrouter.ai/api/v1"
      """
    try Data(codexConfig.utf8).write(to: codexHome.appendingPathComponent("config.toml"))
    try Data(#"{"env":{"ANTHROPIC_BASE_URL":"https://api.deepseek.com/anthropic"}}"#.utf8)
      .write(to: claudeHome.appendingPathComponent("settings.json"))

    let collector = DualTrackFuelCollector(
      homeDirectory: root,
      codexHome: codexHome,
      claudeHome: claudeHome
    )
    let statuses = collector.collect()

    let codex = try XCTUnwrap(statuses.first { $0.providerID == "codex" })
    XCTAssertEqual(codex.billingMode, .customAPIKey)
    XCTAssertEqual(codex.accountOrEndpointLabel, "API Key · openrouter.ai")

    let claude = try XCTUnwrap(statuses.first { $0.providerID == "claude" })
    XCTAssertEqual(claude.billingMode, .customAPIKey)
    XCTAssertEqual(claude.accountOrEndpointLabel, "API Key · api.deepseek.com")
  }
}
