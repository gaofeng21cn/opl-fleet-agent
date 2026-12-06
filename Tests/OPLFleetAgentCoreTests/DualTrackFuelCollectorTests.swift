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
      claudeHome: claudeHome,
      enableLiveAntigravityServerProbe: false
    )

    let statuses = collector.collect(
      gatewayRoutingModes: ["claude": "gateway_active"],
      gatewayOriginHost: "gateway.medopl.com"
    )

    let codex = try XCTUnwrap(statuses.first { $0.providerID == FuelProviderID.codex })
    XCTAssertEqual(codex.displayName, "Codex")
    XCTAssertEqual(codex.billingMode, .oplGatewayAPIKey)
    XCTAssertEqual(codex.accountOrEndpointLabel, "OPL Gateway")
    XCTAssertEqual(codex.gatewayGroupSlug, "codex")
    XCTAssertTrue(codex.backupSubscriptionAvailable)
    XCTAssertNil(codex.primaryWindow)

    let claude = try XCTUnwrap(statuses.first { $0.providerID == FuelProviderID.claude })
    XCTAssertEqual(claude.billingMode, .oplGatewayAPIKey)
    XCTAssertEqual(claude.accountOrEndpointLabel, "OPL Gateway")
    XCTAssertEqual(claude.gatewayGroupSlug, "claude")
    XCTAssertTrue(claude.backupSubscriptionAvailable)

    let agyCLI = try XCTUnwrap(statuses.first { $0.providerID == FuelProviderID.antigravityCLI })
    XCTAssertEqual(agyCLI.displayName, "Antigravity CLI")
    XCTAssertEqual(agyCLI.billingMode, .oplGatewayAPIKey)
    XCTAssertEqual(agyCLI.accountOrEndpointLabel, "OPL Gateway")
    XCTAssertEqual(agyCLI.gatewayGroupSlug, "gemini")
    XCTAssertFalse(agyCLI.backupSubscriptionAvailable)
    XCTAssertNil(statuses.first { $0.providerID == FuelProviderID.antigravity })
    XCTAssertNil(statuses.first { $0.providerID == FuelProviderID.geminiApp })
  }

  func testOfficialSubscriptionParsesNativeCodexSessionRateLimitsAndCountdowns() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("dual-track-sub-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let codexHome = root.appendingPathComponent(".codex", isDirectory: true)
    let sessionsDir = codexHome.appendingPathComponent("sessions/2026/12/05", isDirectory: true)
    try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)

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

    let collector = DualTrackFuelCollector(
      homeDirectory: root,
      codexHome: codexHome,
      enableLiveAntigravityServerProbe: false
    )
    let statuses = collector.collect(now: now)

    let codex = try XCTUnwrap(statuses.first { $0.providerID == FuelProviderID.codex })
    XCTAssertEqual(codex.billingMode, .officialSubscription)
    XCTAssertEqual(codex.sourcePluginID, "codex-session-jsonl")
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
      claudeHome: claudeHome,
      enableLiveAntigravityServerProbe: false
    )
    let statuses = collector.collect()

    let codex = try XCTUnwrap(statuses.first { $0.providerID == FuelProviderID.codex })
    XCTAssertEqual(codex.displayName, "Codex")
    XCTAssertEqual(codex.billingMode, .customAPIKey)
    XCTAssertEqual(codex.accountOrEndpointLabel, "API")

    let claude = try XCTUnwrap(statuses.first { $0.providerID == FuelProviderID.claude })
    XCTAssertEqual(claude.billingMode, .customAPIKey)
    XCTAssertEqual(claude.accountOrEndpointLabel, "API")
  }

  func testSeparatesCodexAntigravityAndGeminiAppQuotasAndRejectsLegacyGeminiCLI() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("dual-track-three-pools-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let now = Date(timeIntervalSince1970: 1_765_000_000)
    let iso = ISO8601DateFormatter()
    let nowISO = iso.string(from: now.addingTimeInterval(-60))
    let reset5hISO = iso.string(from: now.addingTimeInterval(3 * 3600))
    let reset7dISO = iso.string(from: now.addingTimeInterval(5 * 86400))

    // 1. Codex native JSONL session rate limits (used 20% / 10%)
    let codexHome = root.appendingPathComponent(".codex", isDirectory: true)
    let sessionsDir = codexHome.appendingPathComponent("sessions/2026/12/05", isDirectory: true)
    try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
    let reset5hEpoch = Int(now.addingTimeInterval(4 * 3600).timeIntervalSince1970)
    let reset7dEpoch = Int(now.addingTimeInterval(6 * 86400).timeIntervalSince1970)
    let codexLog = """
      {"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":20.0,"window_minutes":300,"resets_at":\(reset5hEpoch)},"secondary":{"used_percent":10.0,"window_minutes":10080,"resets_at":\(reset7dEpoch)}}}}
      """
    let logURL = sessionsDir.appendingPathComponent("rollout-1.jsonl")
    try Data(codexLog.utf8).write(to: logURL)
    try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: logURL.path)

    // 2. Antigravity local language_server RetrieveUserQuotaSummary response (remaining 72% 5h / 85% weekly -> used 28% / 15%)
    let agyServerJSON = """
      {
        "response": {
          "groups": [
            {
              "displayName": "Gemini Models",
              "buckets": [
                { "bucketId": "gemini-5h", "displayName": "Five Hour Limit", "window": "5h", "remainingFraction": 0.72, "resetTime": "\(reset5hISO)" },
                { "bucketId": "gemini-weekly", "displayName": "Weekly Limit", "window": "weekly", "remainingFraction": 0.85, "resetTime": "\(reset7dISO)" }
              ]
            }
          ]
        }
      }
      """
    let agySnap = try XCTUnwrap(
      AntigravityLocalServerQuotaPlugin.parseQuotaResponseData(
        Data(agyServerJSON.utf8),
        now: now
      )
    )

    // 3. CodexBar widget-snapshot.json providing Gemini App (`source: "web"`) AND Antigravity backup (verify Antigravity does NOT overwrite Gemini App)
    let codexBarURL = root.appendingPathComponent("widget-snapshot.json")
    let widgetJSON = """
      {
        "generatedAt": "\(nowISO)",
        "enabledProviders": ["gemini", "antigravity"],
        "entries": [
          {
            "provider": "gemini",
            "source": "web",
            "primary": { "usedPercent": 12.0, "resetsAt": "\(reset5hISO)" },
            "secondary": { "usedPercent": 39.0, "resetsAt": "\(reset7dISO)" }
          },
          {
            "provider": "antigravity",
            "primary": { "usedPercent": 55.0, "resetsAt": "\(reset5hISO)" },
            "secondary": { "usedPercent": 60.0, "resetsAt": "\(reset7dISO)" }
          }
        ]
      }
      """
    try Data(widgetJSON.utf8).write(to: codexBarURL)

    let collector = DualTrackFuelCollector(
      homeDirectory: root,
      codexHome: codexHome,
      codexBarCacheURL: codexBarURL,
      plugins: [
        AntigravityLocalServerQuotaPlugin(enableLiveProcessProbe: false) { _ in agySnap },
        CodexBarQuotaPlugin(homeDirectory: root, explicitCacheURL: codexBarURL),
        CodexSessionQuotaPlugin(codexHome: codexHome),
      ]
    )

    let statuses = collector.collect(now: now)
    XCTAssertEqual(statuses.map(\.providerID), ["codex", "antigravity", "gemini_app"])

    let codex = try XCTUnwrap(statuses.first { $0.providerID == "codex" })
    XCTAssertEqual(try XCTUnwrap(codex.primaryWindow?.remainingPercent), 80.0, accuracy: 0.01)

    let antigravity = try XCTUnwrap(statuses.first { $0.providerID == "antigravity" })
    XCTAssertEqual(antigravity.displayName, "Antigravity")
    XCTAssertEqual(antigravity.sourcePluginID, "antigravity-local-server")
    XCTAssertEqual(try XCTUnwrap(antigravity.primaryWindow?.remainingPercent), 72.0, accuracy: 0.01)
    XCTAssertEqual(
      try XCTUnwrap(antigravity.secondaryWindow?.remainingPercent), 85.0, accuracy: 0.01)

    let geminiApp = try XCTUnwrap(statuses.first { $0.providerID == "gemini_app" })
    XCTAssertEqual(geminiApp.displayName, "Gemini App")
    XCTAssertEqual(geminiApp.sourcePluginID, "codexbar")
    XCTAssertEqual(try XCTUnwrap(geminiApp.primaryWindow?.remainingPercent), 88.0, accuracy: 0.01)
    XCTAssertEqual(
      try XCTUnwrap(geminiApp.secondaryWindow?.remainingPercent), 61.0, accuracy: 0.01)

    // Verify legacy `gemini` CLI source (`source: "cli"`) is strictly rejected rather than masquerading as Gemini App.
    let cliOnlyJSON = """
      {
        "generatedAt": "\(nowISO)",
        "entries": [
          {
            "provider": "gemini",
            "source": "cli",
            "primary": { "usedPercent": 50.0, "resetsAt": "\(reset5hISO)" }
          }
        ]
      }
      """
    let cliParsed = CodexBarQuotaPlugin.parseSnapshotData(Data(cliOnlyJSON.utf8), now: now)
    XCTAssertNil(cliParsed[FuelProviderID.geminiApp])
  }

  func testFailOpenHidesUnavailableOrStalePluginQuotasWithoutErrors() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("dual-track-fail-open-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let now = Date(timeIntervalSince1970: 1_765_000_000)
    let iso = ISO8601DateFormatter()

    // Simulate CodexBar stopped 3 hours ago (snapshot older than 45m TTL) + Antigravity local dirs present but app closed.
    let agyDir = root.appendingPathComponent(".gemini/antigravity", isDirectory: true)
    try FileManager.default.createDirectory(at: agyDir, withIntermediateDirectories: true)

    let staleURL = root.appendingPathComponent("stale-widget-snapshot.json")
    let staleISO = iso.string(from: now.addingTimeInterval(-3 * 3600))
    let resetISO = iso.string(from: now.addingTimeInterval(2 * 3600))
    let staleJSON = """
      {
        "generatedAt": "\(staleISO)",
        "entries": [
          { "provider": "gemini", "source": "web", "primary": { "usedPercent": 15.0, "resetsAt": "\(resetISO)" } },
          { "provider": "antigravity", "primary": { "usedPercent": 25.0, "resetsAt": "\(resetISO)" } }
        ]
      }
      """
    try Data(staleJSON.utf8).write(to: staleURL)

    let collector = DualTrackFuelCollector(
      homeDirectory: root,
      codexBarCacheURL: staleURL,
      enableLiveAntigravityServerProbe: false,
      snapshotTTL: 45 * 60
    )

    // Both stale CodexBar entries and closed Antigravity server fail open cleanly -> empty list, zero crash/error.
    let statuses = collector.collect(now: now)
    XCTAssertTrue(statuses.isEmpty)

    // Corrupted JSON file also fails open silently.
    try Data("{broken-json".utf8).write(to: staleURL)
    XCTAssertTrue(collector.collect(now: now).isEmpty)
  }

  func testSidecarPluginParsesGeminiAppGXUPoolsAndTaskCounterFailsOpen() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("dual-track-gxu-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let now = Date(timeIntervalSince1970: 1_765_000_000)
    let iso = ISO8601DateFormatter()
    let nowISO = iso.string(from: now.addingTimeInterval(-30))
    let r5h = iso.string(from: now.addingTimeInterval(90 * 60))
    let r7d = iso.string(from: now.addingTimeInterval(2 * 86400))

    let sidecarDir = root.appendingPathComponent("fuel-plugins", isDirectory: true)
    try FileManager.default.createDirectory(at: sidecarDir, withIntermediateDirectories: true)
    let gxuPayload = """
      {
        "updatedAt": "\(nowISO)",
        "data": {
          "viewer": {
            "rpcs": {
              "getUsageInfo": {
                "pools": [
                  { "budgetPoolType": "GXU_FIVE_HOURLY", "percentageUsed": 0.25, "gxu": { "windowRefreshesAt": "\(r5h)" } },
                  { "budgetPoolType": "GXU_WEEKLY", "percentageUsed": 0.40, "gxu": { "windowRefreshesAt": "\(r7d)" } }
                ]
              }
            }
          }
        }
      }
      """
    try Data(gxuPayload.utf8).write(to: sidecarDir.appendingPathComponent("gemini_app.json"))

    let collector = DualTrackFuelCollector(
      homeDirectory: root,
      sidecarDirectoryURL: sidecarDir,
      enableLiveAntigravityServerProbe: false
    )
    let statuses = collector.collect(now: now)
    let gemini = try XCTUnwrap(statuses.first { $0.providerID == FuelProviderID.geminiApp })
    XCTAssertEqual(gemini.sourcePluginID, "opl-fuel-sidecar")
    XCTAssertEqual(try XCTUnwrap(gemini.primaryWindow?.remainingPercent), 75.0, accuracy: 0.01)
    XCTAssertEqual(gemini.primaryWindow?.resetHint, "1h 30m 后重置")
    XCTAssertEqual(try XCTUnwrap(gemini.secondaryWindow?.remainingPercent), 60.0, accuracy: 0.01)

    // Verify GeminiAppTaskSessionCounter counts only active (< 2m) task workspaces and fails open on missing root.
    let missingCounter = GeminiAppTaskSessionCounter(
      tasksRootURL: root.appendingPathComponent("missing-tasks", isDirectory: true)
    )
    XCTAssertEqual(missingCounter.activeSessionCount(now: now), 0)

    let tasksRoot = root.appendingPathComponent(".gemini/tasks", isDirectory: true)
    let activeWS = tasksRoot.appendingPathComponent("c_active1/workspace", isDirectory: true)
    let idleWS = tasksRoot.appendingPathComponent("c_idle2/workspace", isDirectory: true)
    try FileManager.default.createDirectory(at: activeWS, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: idleWS, withIntermediateDirectories: true)
    try FileManager.default.setAttributes(
      [.modificationDate: now.addingTimeInterval(-30)],
      ofItemAtPath: activeWS.path
    )
    try FileManager.default.setAttributes(
      [.modificationDate: now.addingTimeInterval(-600)],
      ofItemAtPath: idleWS.deletingLastPathComponent().path
    )
    try FileManager.default.setAttributes(
      [.modificationDate: now.addingTimeInterval(-600)],
      ofItemAtPath: idleWS.path
    )

    let counter = GeminiAppTaskSessionCounter(tasksRootURL: tasksRoot)
    XCTAssertEqual(counter.activeSessionCount(now: now), 1)
  }

  func testGatewayActiveRetainsOfficialSubscriptionWindowsAndNormalizesCodexBarQuirks() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("dual-track-codexbar-cli-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let now = Date(timeIntervalSince1970: 1_796_478_000)
    let iso = ISO8601DateFormatter()
    let reset5hISO = iso.string(from: now.addingTimeInterval(3 * 3600))
    let reset7dISO = iso.string(from: now.addingTimeInterval(3 * 86_400))

    let codexHome = root.appendingPathComponent(".codex", isDirectory: true)
    try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
    try Data(#"{"tokens":{"access_token":"sub-jwt-placeholder"}}"#.utf8)
      .write(to: codexHome.appendingPathComponent("auth.json"))
    let codexConfig = """
      model_provider = "opl"

      [model_providers.opl]
      base_url = "https://gateway.medopl.com/v1"
      """
    try Data(codexConfig.utf8).write(to: codexHome.appendingPathComponent("config.toml"))

    // Exact live `codexbar usage --format json` array shape:
    // - antigravity reports 10080m weekly in `primary` and 300m 5h in `secondary` with sentinel `1970-01-01T00:00:00Z`
    // - gemini reports `"source": "Gemini app"`
    // - codex reports `"source": "oauth"`
    let liveCLIJSON = """
      [
        {
          "provider": "antigravity",
          "source": "cli",
          "error": null,
          "primary": { "windowMinutes": 10080, "resetsAt": "\(reset7dISO)", "usedPercent": 79.5 },
          "secondary": { "windowMinutes": 300, "resetsAt": "1970-01-01T00:00:00Z", "usedPercent": 0 }
        },
        {
          "provider": "gemini",
          "source": "Gemini app",
          "error": null,
          "primary": { "windowMinutes": 300, "resetsAt": "\(reset5hISO)", "usedPercent": 16.0 },
          "secondary": { "windowMinutes": 10080, "resetsAt": "\(reset7dISO)", "usedPercent": 35.0 }
        },
        {
          "provider": "codex",
          "source": "oauth",
          "error": null,
          "primary": { "windowMinutes": 300, "resetsAt": "\(reset5hISO)", "usedPercent": 5.0 },
          "secondary": { "windowMinutes": 10080, "resetsAt": "\(reset7dISO)", "usedPercent": 12.0 }
        }
      ]
      """

    let cliPlugin = CodexBarQuotaPlugin(
      homeDirectory: root,
      customCLIRunner: { Data(liveCLIJSON.utf8) }
    )
    // Verify zero TCC-sensitive cross-app container paths are ever probed.
    for path in cliPlugin.nonTCCSnapshotCandidatePaths() {
      XCTAssertFalse(path.contains("Group Containers"))
      XCTAssertFalse(path.contains("Application Support/CodexBar"))
    }

    let collector = DualTrackFuelCollector(
      homeDirectory: root,
      codexHome: codexHome,
      plugins: [cliPlugin]
    )

    let statuses = collector.collect(
      gatewayRoutingModes: ["codex": "gateway_active", "agy": "gateway_active"],
      gatewayOriginHost: "gateway.medopl.com",
      now: now
    )

    let codex = try XCTUnwrap(statuses.first { $0.providerID == FuelProviderID.codex })
    XCTAssertEqual(codex.displayName, "Codex")
    XCTAssertEqual(codex.billingMode, .oplGatewayAPIKey)
    XCTAssertEqual(codex.accountOrEndpointLabel, "OPL Gateway")
    XCTAssertEqual(try XCTUnwrap(codex.primaryWindow?.remainingPercent), 95.0, accuracy: 0.01)
    XCTAssertEqual(try XCTUnwrap(codex.secondaryWindow?.remainingPercent), 88.0, accuracy: 0.01)

    let agy = try XCTUnwrap(statuses.first { $0.providerID == FuelProviderID.antigravity })
    XCTAssertEqual(agy.displayName, "Antigravity")
    XCTAssertEqual(agy.billingMode, .officialSubscription)
    XCTAssertEqual(agy.accountOrEndpointLabel, "Google AI 订阅")
    // Normalized: 5h window in primaryWindow (100% remaining, idle sentinel hint), 7d weekly in secondaryWindow (20.5% remaining).
    XCTAssertEqual(agy.primaryWindow?.label, "5h 会话窗口")
    XCTAssertEqual(try XCTUnwrap(agy.primaryWindow?.remainingPercent), 100.0, accuracy: 0.01)
    XCTAssertNil(agy.primaryWindow?.resetsAt)
    XCTAssertEqual(agy.primaryWindow?.resetHint, "未消耗 · 按需起算")
    XCTAssertEqual(agy.secondaryWindow?.label, "7d 周限额")
    XCTAssertEqual(try XCTUnwrap(agy.secondaryWindow?.remainingPercent), 20.5, accuracy: 0.01)

    let agyCLI = try XCTUnwrap(statuses.first { $0.providerID == FuelProviderID.antigravityCLI })
    XCTAssertEqual(agyCLI.displayName, "Antigravity CLI")
    XCTAssertEqual(agyCLI.billingMode, .oplGatewayAPIKey)
    XCTAssertEqual(agyCLI.accountOrEndpointLabel, "OPL Gateway")
    XCTAssertNil(agyCLI.primaryWindow)
    XCTAssertFalse(agyCLI.backupSubscriptionAvailable)

    let geminiApp = try XCTUnwrap(statuses.first { $0.providerID == FuelProviderID.geminiApp })
    XCTAssertEqual(geminiApp.billingMode, .officialSubscription)
    XCTAssertEqual(geminiApp.accountOrEndpointLabel, "Google AI 订阅")
    XCTAssertEqual(try XCTUnwrap(geminiApp.primaryWindow?.remainingPercent), 84.0, accuracy: 0.01)
    XCTAssertEqual(try XCTUnwrap(geminiApp.secondaryWindow?.remainingPercent), 65.0, accuracy: 0.01)

    // Verify `extraRateWindows` selects active Gemini 5-hour bucket over idle Claude/GPT secondary bucket.
    let extraWindowsJSON = """
      [
        {
          "provider": "antigravity",
          "source": "cli",
          "usage": {
            "primary": { "windowMinutes": 10080, "resetsAt": "\(reset7dISO)", "usedPercent": 80.0 },
            "secondary": { "windowMinutes": 300, "resetsAt": "1970-01-01T00:00:00Z", "usedPercent": 0 },
            "extraRateWindows": [
              { "id": "antigravity-quota-summary-gemini-5h", "title": "Gemini 5-hour", "window": { "windowMinutes": 300, "resetsAt": "\(reset5hISO)", "usedPercent": 2.0 } },
              { "id": "antigravity-quota-summary-3p-5h", "title": "Claude/GPT 5-hour", "window": { "windowMinutes": 300, "resetsAt": "1970-01-01T00:00:00Z", "usedPercent": 0 } }
            ]
          }
        }
      ]
      """
    let parsedExtra = CodexBarQuotaPlugin.parseSnapshotData(Data(extraWindowsJSON.utf8), now: now)
    let agyExtra = try XCTUnwrap(parsedExtra[FuelProviderID.antigravity])
    XCTAssertEqual(try XCTUnwrap(agyExtra.primaryWindow?.remainingPercent), 98.0, accuracy: 0.01)
    XCTAssertEqual(try XCTUnwrap(agyExtra.secondaryWindow?.remainingPercent), 20.0, accuracy: 0.01)
  }

  func testSplitsAntigravityDesktopSubscriptionAndCLIGatewayIndependently() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("dual-track-agy-split-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let now = Date(timeIntervalSince1970: 1_796_480_000)
    let iso = ISO8601DateFormatter()
    let reset5hISO = iso.string(from: now.addingTimeInterval(2 * 3600))
    let reset7dISO = iso.string(from: now.addingTimeInterval(5 * 86_400))

    let crommaBin = root.appendingPathComponent(".crommacode/bin", isDirectory: true)
    let crommaKeys = root.appendingPathComponent(".crommacode/keys", isDirectory: true)
    try FileManager.default.createDirectory(at: crommaBin, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: crommaKeys, withIntermediateDirectories: true)
    let wrapper = crommaBin.appendingPathComponent("agy-opl-gateway")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: wrapper)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
    try Data("sk-test".utf8).write(
      to: crommaKeys.appendingPathComponent("agent.antigravity-opl-gateway.apiKey.key"))

    let agySnap = FuelQuotaPluginSnapshot(
      pluginID: "antigravity-local-server",
      primaryWindow: SubscriptionRateWindow(
        label: "5h 会话窗口",
        usedPercent: 11.0,
        resetsAt: iso.date(from: reset5hISO),
        resetHint: "2h 0m 后重置"
      ),
      secondaryWindow: SubscriptionRateWindow(
        label: "7d 周限额",
        usedPercent: 4.0,
        resetsAt: iso.date(from: reset7dISO),
        resetHint: "5d 0h 后重置"
      )
    )

    let collector = DualTrackFuelCollector(
      homeDirectory: root,
      plugins: [AntigravityLocalServerQuotaPlugin(enableLiveProcessProbe: false) { _ in agySnap }]
    )
    let statuses = collector.collect(gatewayRoutingModes: ["agy": "gateway_active"], now: now)

    let desktop = try XCTUnwrap(statuses.first { $0.providerID == FuelProviderID.antigravity })
    XCTAssertEqual(desktop.displayName, "Antigravity")
    XCTAssertEqual(desktop.billingMode, .officialSubscription)
    XCTAssertEqual(desktop.accountOrEndpointLabel, "Google AI 订阅")
    XCTAssertEqual(try XCTUnwrap(desktop.primaryWindow?.remainingPercent), 89.0, accuracy: 0.01)

    let cli = try XCTUnwrap(statuses.first { $0.providerID == FuelProviderID.antigravityCLI })
    XCTAssertEqual(cli.displayName, "Antigravity CLI")
    XCTAssertEqual(cli.billingMode, .oplGatewayAPIKey)
    XCTAssertEqual(cli.accountOrEndpointLabel, "OPL Gateway")
    XCTAssertNil(cli.primaryWindow)
    XCTAssertFalse(cli.backupSubscriptionAvailable)
  }

  func testCodexBarFreshCacheMissDoesNotInvokeFallbackOrClobberGeminiApp() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("dual-track-no-clobber-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let now = Date(timeIntervalSince1970: 1_796_481_000)
    let iso = ISO8601DateFormatter()
    let reset5hISO = iso.string(from: now.addingTimeInterval(2 * 3600))
    let reset7dISO = iso.string(from: now.addingTimeInterval(4 * 86_400))

    let cacheDir = root.appendingPathComponent(".local/state/opl-fleet/fuel-plugins", isDirectory: true)
    try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    let hostCacheURL = cacheDir.appendingPathComponent(".codexbar-cli-cache.json")
    let hostWrittenJSON = """
      [
        {
          "provider": "codex",
          "source": "oauth",
          "primary": { "windowMinutes": 300, "resetsAt": "\(reset5hISO)", "usedPercent": 0.0 }
        },
        {
          "provider": "gemini",
          "source": "Gemini app",
          "primary": { "windowMinutes": 300, "resetsAt": "\(reset5hISO)", "usedPercent": 98.0 },
          "secondary": { "windowMinutes": 10080, "resetsAt": "\(reset7dISO)", "usedPercent": 42.0 }
        }
      ]
      """
    try Data(hostWrittenJSON.utf8).write(to: hostCacheURL)
    try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: hostCacheURL.path)

    final class CounterBox: @unchecked Sendable {
      var calls = 0
    }
    let counter = CounterBox()
    let plugin = CodexBarQuotaPlugin(
      homeDirectory: root,
      customCLIRunner: {
        counter.calls += 1
        return Data(#"[{"provider":"codex","source":"oauth"}]"#.utf8)
      }
    )

    XCTAssertNil(plugin.fetchQuota(for: FuelProviderID.claude, now: now))
    XCTAssertEqual(counter.calls, 0)
    let gemini = try XCTUnwrap(plugin.fetchQuota(for: FuelProviderID.geminiApp, now: now))
    XCTAssertEqual(try XCTUnwrap(gemini.primaryWindow?.remainingPercent), 2.0, accuracy: 0.01)
  }

  func testMultiSourceScannerSeparatesAntigravityDesktopAndCLISnapshots() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("multi-source-agy-split-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let now = Date()
    let ts = now.addingTimeInterval(-5).formatted(.iso8601)
    let desktopBrain = root.appendingPathComponent(".gemini/antigravity/brain", isDirectory: true)
    let cliBrain = root.appendingPathComponent(".gemini/antigravity-cli/brain", isDirectory: true)
    let desktopLog = desktopBrain.appendingPathComponent("c1/.system_generated/logs", isDirectory: true)
    let cliLog = cliBrain.appendingPathComponent("c2/.system_generated/logs", isDirectory: true)
    try FileManager.default.createDirectory(at: desktopLog, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: cliLog, withIntermediateDirectories: true)

    let desktopLine =
      #"{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"\#(ts)","model":"gemini-4-neon","input_tokens":600,"cache_read_tokens":600,"output_tokens":0}"#
      + "\n"
    let cliLine =
      #"{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"\#(ts)","model":"gemini-4-neon","input_tokens":300,"cache_read_tokens":300,"output_tokens":0}"#
      + "\n"
    let dFile = desktopLog.appendingPathComponent("transcript.jsonl")
    let cFile = cliLog.appendingPathComponent("transcript.jsonl")
    try Data(desktopLine.utf8).write(to: dFile)
    try Data(cliLine.utf8).write(to: cFile)
    try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: dFile.path)
    try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: cFile.path)

    let scanner = MultiSourceSessionScanner(
      configuration: UsageSourceConfiguration(
        codexEnabled: false,
        antigravityEnabled: true,
        codexHome: root.appendingPathComponent(".codex", isDirectory: true),
        antigravityBrainRoots: [desktopBrain, cliBrain]
      )
    )
    let multi = await scanner.refresh(now: now)
    XCTAssertEqual(multi.antigravityDesktop?.oneMinute.totalTokens, 1_200)
    XCTAssertEqual(multi.antigravityDesktop?.activeSessions, 1)
    XCTAssertEqual(multi.antigravityCLI?.oneMinute.totalTokens, 600)
    XCTAssertEqual(multi.antigravityCLI?.activeSessions, 1)
    XCTAssertEqual(multi.breakdown(for: .antigravity)?.snapshot.oneMinute.totalTokens, 1_800)
    XCTAssertEqual(multi.breakdown(for: .antigravity)?.snapshot.activeSessions, 2)
  }
}
