import Combine
import Foundation

enum AppLanguage: String, CaseIterable, Identifiable {
  case system, japanese = "ja", english = "en", simplifiedChinese = "zh-Hans"
  case traditionalChinese = "zh-Hant", korean = "ko", spanish = "es", french = "fr", german = "de"
  case portugueseBrazil = "pt-BR", vietnamese = "vi", thai = "th", turkish = "tr"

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
    case .portugueseBrazil: return "Português (Brasil)"
    case .vietnamese: return "Tiếng Việt"
    case .thai: return "ไทย"
    case .turkish: return "Türkçe"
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
  struct Resources {
    let bundle: Bundle
    let locale: Locale
    let fallbackTables: [String: Bundle]

    func bundle(for table: String?) -> Bundle {
      fallbackTables[table ?? "Localizable"] ?? bundle
    }
  }

  private var cache: [String: Resources] = [:]

  init() {}

  func resources(for language: String) -> Resources {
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
    // 個別の lproj を指定すると未翻訳のテーブルはキーを返すため、存在しない場合のみ英語を使う。
    var fallbackTables: [String: Bundle] = [:]
    if language != "en", let url = Bundle.main.url(forResource: "en", withExtension: "lproj"),
      let english = Bundle(url: url)
    {
      for table in ["Localizable", "Settings", "MacTransfer"]
      where localizedBundle.url(forResource: table, withExtension: "strings") == nil {
        fallbackTables[table] = english
      }
    }
    let result = Resources(
      bundle: localizedBundle, locale: Locale(identifier: language), fallbackTables: fallbackTables)

    lock.lock()
    cache[language] = result
    lock.unlock()
    return result
  }
}

enum L10n {
  nonisolated static let preferenceKey = "appLanguage"
  nonisolated static let supportedLanguages = [
    "en", "ja", "zh-Hans", "zh-Hant", "ko", "es", "fr", "de", "pt-BR", "vi", "th", "tr",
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
    // Foundation がポルトガルの地域指定をスキップする場合も、元の優先順を保つ。
    let preferences = preferredLanguages.map { identifier in
      Locale(identifier: identifier).language.languageCode?.identifier == "pt" ? "pt-BR" : identifier
    }
    return Bundle.preferredLocalizations(
      from: supportedLanguages, forPreferences: preferences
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
      localized: key, table: table, bundle: resolved.bundle(for: table), locale: resolved.locale,
      comment: comment)
  }

  nonisolated static func string(
    _ key: StaticString, defaultValue: String.LocalizationValue,
    table: String? = nil, comment: StaticString? = nil
  ) -> String {
    let resolved = resourceCache.resources(for: language)
    return String(
      localized: key, defaultValue: defaultValue, table: table, bundle: resolved.bundle(for: table),
      locale: resolved.locale, comment: comment)
  }

  nonisolated static func text(_ key: String, table: String? = nil) -> String {
    resourceCache.resources(for: language).bundle(for: table).localizedString(
      forKey: key, value: nil, table: table)
  }
}

/// iOS / watchOS 共通のデバイス表示名ローカライザー（DBの日本語正規名を表示言語へ変換する）
enum DeviceNameLocalizer {
  nonisolated private static let generationRegex = try! NSRegularExpression(
    pattern: #"第(\d+)世代"#, options: [])

  nonisolated static func localizedName(
    for canonicalName: String, language: String = L10n.language
  ) -> String {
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
    case "pt-BR": replacement = "\(number)ª geração"
    case "vi": replacement = "thế hệ thứ \(number)"
    case "th": replacement = "รุ่นที่ \(number)"
    case "tr": replacement = "\(number). nesil"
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
