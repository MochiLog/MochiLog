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
      mirrorShareLanguage()
    }
  }
  init() {
    selection =
      AppLanguage(rawValue: UserDefaults.standard.string(forKey: L10n.preferenceKey) ?? "system")
      ?? .system
    mirrorShareLanguage()
  }

  private func mirrorShareLanguage() {
    #if os(iOS)
      UserDefaults(suiteName: "group.net.ryuya-dev.MochiLog")?.set(
        selection.rawValue, forKey: L10n.preferenceKey)
    #endif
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

/// iOS / watchOS 共通のデバイス表示名ローカライザー（DBの日本語正規名を表示言語へ変換する）
enum DeviceNameLocalizer {
  nonisolated private static let generationRegex = try! NSRegularExpression(
    pattern: #"第(\d+)世代"#, options: [])

  nonisolated static func localizedName(for canonicalName: String) -> String {
    let language = L10n.language
    if language == "ja" {
      return canonicalName
    }
    if canonicalName == "iPhone Air MagSafeバッテリー" {
      return "iPhone Air MagSafe Battery"
    }
    guard canonicalName.contains("第"),
      let match = generationRegex.firstMatch(
        in: canonicalName, range: NSRange(canonicalName.startIndex..., in: canonicalName)),
      let numberRange = Range(match.range(at: 1), in: canonicalName),
      let wholeRange = Range(match.range(at: 0), in: canonicalName)
    else {
      return canonicalName
    }
    let number = String(canonicalName[numberRange])
    let replacement: String
    switch language {
    case "de": replacement = "\(number). Generation"
    case "es": replacement = "\(number).ª generación"
    case "fr": replacement = "\(number)e génération"
    case "ko": replacement = "\(number)세대"
    case "zh-Hans", "zh-Hant": replacement = "第\(number)代"
    default: replacement = "\(englishOrdinal(number)) generation"
    }
    return canonicalName.replacingCharacters(in: wholeRange, with: replacement)
  }

  nonisolated private static func englishOrdinal(_ value: String) -> String {
    guard let number = Int(value) else { return value }
    let lastTwo = number % 100
    let suffix: String
    if 11...13 ~= lastTwo {
      suffix = "th"
    } else {
      switch number % 10 {
      case 1: suffix = "st"
      case 2: suffix = "nd"
      case 3: suffix = "rd"
      default: suffix = "th"
      }
    }
    return "\(number)\(suffix)"
  }
}
