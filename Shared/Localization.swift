import Combine
import Foundation

enum AppLanguage: String, CaseIterable, Identifiable {
  case system, japanese = "ja", english = "en", simplifiedChinese = "zh-Hans"
  case traditionalChinese = "zh-Hant", korean = "ko", spanish = "es", french = "fr", german = "de"

  nonisolated var id: String { rawValue }
  nonisolated var name: String {
    switch self {
    case .system: return L10n.string("language_system", table: "Language")
    case .japanese: return "日本語"
    case .english: return "English"
    case .simplifiedChinese: return "简体中文"
    case .traditionalChinese: return "繁體中文"
    case .korean: return "한국어"
    case .spanish: return "Español"
    case .french: return "Français"
    case .german: return "Deutsch"
    }
  }
}

@MainActor
final class LanguageSettings: ObservableObject {
  static let shared = LanguageSettings()
  @Published var selection: AppLanguage {
    didSet {
      guard oldValue != selection else { return }
      UserDefaults.standard.set(selection.rawValue, forKey: L10n.preferenceKey)
    }
  }
  init() {
    selection =
      AppLanguage(rawValue: UserDefaults.standard.string(forKey: L10n.preferenceKey) ?? "system")
      ?? .system
  }
}

/// 解決済み言語ごとの Bundle と Locale をスレッドセーフにキャッシュする内部ストア
nonisolated private final class LocalizationResourceCache: @unchecked Sendable {
  private let lock = NSLock()
  private var cache: [String: (bundle: Bundle, locale: Locale)] = [:]

  init() {}

  func resources(for language: String) -> (bundle: Bundle, locale: Locale) {
    lock.lock()
    if let cached = cache[language] {
      lock.unlock()
      return cached
    }
    lock.unlock()

    let localizedBundle: Bundle
    if let path = Bundle.main.path(forResource: language, ofType: "lproj"),
      let bundle = Bundle(path: path)
    {
      localizedBundle = bundle
    } else {
      localizedBundle = .main
    }
    let result = (bundle: localizedBundle, locale: Locale(identifier: language))

    lock.lock()
    cache[language] = result
    lock.unlock()
    return result
  }
}

enum L10n {
  nonisolated static let preferenceKey = "appLanguage"
  nonisolated static let supportedLanguages = [
    "en", "ja", "zh-Hans", "zh-Hant", "ko", "es", "fr", "de",
  ]
  nonisolated private static let supportedLanguageSet = Set(supportedLanguages)
  nonisolated private static let resourceCache = LocalizationResourceCache()

  nonisolated static var language: String {
    let selection = UserDefaults.standard.string(forKey: preferenceKey)
    if let selection, supportedLanguageSet.contains(selection) {
      return selection
    }
    return resolve(selection: selection, preferredLanguages: Locale.preferredLanguages)
  }

  nonisolated static func resolve(selection: String?, preferredLanguages: [String]) -> String {
    if let selection, supportedLanguageSet.contains(selection) { return selection }
    return Bundle.preferredLocalizations(
      from: supportedLanguages, forPreferences: preferredLanguages
    ).first ?? "en"
  }

  nonisolated static var locale: Locale { resourceCache.resources(for: language).locale }

  nonisolated static var bundle: Bundle { resourceCache.resources(for: language).bundle }

  nonisolated static func string(
    _ key: String.LocalizationValue, table: String? = nil,
    comment: StaticString? = nil
  ) -> String {
    let resolved = resourceCache.resources(for: language)
    return String(
      localized: key, table: table, bundle: resolved.bundle, locale: resolved.locale,
      comment: comment)
  }

  nonisolated static func string(
    _ key: StaticString, defaultValue: String.LocalizationValue,
    table: String? = nil, comment: StaticString? = nil
  ) -> String {
    let resolved = resourceCache.resources(for: language)
    return String(
      localized: key, defaultValue: defaultValue, table: table, bundle: resolved.bundle,
      locale: resolved.locale, comment: comment)
  }

  nonisolated static func text(_ key: String, table: String? = nil) -> String {
    resourceCache.resources(for: language).bundle.localizedString(
      forKey: key, value: nil, table: table)
  }
}
