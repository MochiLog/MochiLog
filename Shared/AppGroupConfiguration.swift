import Foundation

/// 再署名時に本体と各拡張の設定に書き込まれた共有グループを使う。
nonisolated enum AppGroupConfiguration: Sendable {
  static let identifier = resolve(
    Bundle.main.object(forInfoDictionaryKey: "MochiLogAppGroupIdentifier") as? String)

  static func resolve(_ configuredIdentifier: String?) -> String {
    guard let value = configuredIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
      !value.isEmpty
    else { return "group.net.ryuya-dev.MochiLog" }
    return value
  }
}
