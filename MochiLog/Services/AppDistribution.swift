import Foundation

/// 未署名 IPA は再署名後もビルド時の区分を維持する。実機では別の Bundle ID も検出する。
nonisolated enum AppDistribution {
  enum Channel: String, Equatable {
    case official, sideload
  }

  static let officialBundleIdentifier = "net.ryuya-dev.MochiLog"

  static func resolve(
    isUnsignedBuild: Bool, bundleIdentifier: String?, isSimulator: Bool, testOverride: String? = nil
  ) -> Channel {
    if isSimulator, let testOverride, let channel = Channel(rawValue: testOverride) {
      return channel
    }
    if isUnsignedBuild { return .sideload }
    if !isSimulator && bundleIdentifier != officialBundleIdentifier { return .sideload }
    return .official
  }

  static var channel: Channel {
    #if MOCHILOG_UNSIGNED_BUILD
      let isUnsignedBuild = true
    #else
      let isUnsignedBuild = false
    #endif
    #if targetEnvironment(simulator)
      let isSimulator = true
    #else
      let isSimulator = false
    #endif
    // 実機やリリースビルドでは環境変数による上書きを許可しない。
    #if DEBUG && targetEnvironment(simulator)
      let testOverride = ProcessInfo.processInfo.environment["MOCHI_TEST_DISTRIBUTION"]
    #else
      let testOverride: String? = nil
    #endif
    return resolve(
      isUnsignedBuild: isUnsignedBuild, bundleIdentifier: Bundle.main.bundleIdentifier,
      isSimulator: isSimulator, testOverride: testOverride)
  }

  static var isSideloaded: Bool { channel == .sideload }
  static var supportsICloudSync: Bool { !isSideloaded }
  static var supportsInAppPurchases: Bool { !isSideloaded }
  static var supportReportValue: String { isSideloaded ? "unsigned-sideload" : "official" }
}
