import Foundation
import OPLMacMenuBarKit

enum AppUpdateConfiguration {
  static let feedURLKey = OPLUpdateConfiguration.feedURLKey
  static let publicEDKey = OPLUpdateConfiguration.publicEDKey
  static let automaticChecksKey = OPLUpdateConfiguration.automaticChecksKey
  static let scheduledCheckIntervalKey = OPLUpdateConfiguration.scheduledCheckIntervalKey
  static let canonicalFeedURL =
    "https://github.com/gaofeng21cn/opl-fleet-agent/releases/latest/download/appcast.xml"
  static let scheduledCheckIntervalSeconds = OPLUpdateConfiguration.scheduledCheckIntervalSeconds

  static func canStartSparkle(
    bundle: Bundle = .main,
    processArguments: [String] = ProcessInfo.processInfo.arguments,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Bool {
    OPLUpdateConfiguration.canStartSparkle(
      bundle: bundle,
      processArguments: processArguments,
      environment: environment
    )
  }
}

typealias AppUpdater = OPLAppUpdater
