import Foundation

/// 本体、時計、ウィジェット、共有拡張で同じ優先順位で表示言語を決める。
nonisolated enum L10n {
  static let preferenceKey = "appLanguage"
  static let supportedLanguages = [
    "en", "ja", "zh-Hans", "zh-Hant", "ko", "es", "fr", "de", "pt-BR", "vi", "th", "tr",
  ]
  private static let supportedLanguageSet = Set(supportedLanguages)

  static var language: String {
    let selection = UserDefaults.standard.string(forKey: preferenceKey)
    if let selection, supportedLanguageSet.contains(selection) {
      return selection
    }
    return resolve(selection: selection, preferredLanguages: Locale.preferredLanguages)
  }

  /// スナップショットの system は端末言語を指定する。未設定時だけ共有設定を読む。
  static func resolveWidgetLanguage(
    _ language: String?, sharedSelection: @autoclosure () -> String?,
    preferredLanguages: [String] = Locale.preferredLanguages
  ) -> String {
    let selection = language?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return resolve(
      selection: selection.isEmpty ? sharedSelection() : selection,
      preferredLanguages: preferredLanguages)
  }

  static func resolve(selection: String?, preferredLanguages: [String]) -> String {
    if let selection, supportedLanguageSet.contains(selection) { return selection }
    if let selection, Locale(identifier: selection).language.languageCode?.identifier == "pt" {
      return "pt-BR"
    }
    // Foundation がポルトガルの地域指定をスキップする場合も、元の優先順を保つ。
    let preferences = preferredLanguages.map { identifier in
      Locale(identifier: identifier).language.languageCode?.identifier == "pt"
        ? "pt-BR" : identifier
    }
    return Bundle.preferredLocalizations(
      from: supportedLanguages, forPreferences: preferences
    ).first ?? "en"
  }
}
