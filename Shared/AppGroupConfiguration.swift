import Foundation

/// 再署名時に本体と各拡張の設定に書き込まれた共有グループを使う。
nonisolated enum AppGroupConfiguration: Sendable {
  private static let defaultIdentifier = "group.net.ryuya-dev.MochiLog"
  static let identifier = resolve(
    altAppGroups: Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String],
    configuredIdentifier: Bundle.main.object(forInfoDictionaryKey: "MochiLogAppGroupIdentifier") as? String,
    canAccess: { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil })

  static func resolve(_ configuredIdentifier: String?) -> String {
    resolve(altAppGroups: nil, configuredIdentifier: configuredIdentifier, canAccess: { _ in true })
  }

  /// AltSign が書き換えた候補から順に実コンテナを確認し、権限のない環境では先頭を維持する。
  static func resolve(
    altAppGroups: [String]?, configuredIdentifier: String?, canAccess: (String) -> Bool
  ) -> String {
    var seen = Set<String>()
    let candidates = ((altAppGroups ?? []) + [configuredIdentifier ?? "", defaultIdentifier])
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty && seen.insert($0).inserted }
    return candidates.first(where: canAccess) ?? candidates.first ?? defaultIdentifier
  }
}
