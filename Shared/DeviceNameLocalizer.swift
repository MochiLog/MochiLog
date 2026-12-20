import Foundation

/// 保存済みの正規名を変えず、表示するときだけ翻訳する。
nonisolated enum DeviceNameLocalizer {
  private static let generationRegex = try! NSRegularExpression(
    pattern: #"第([0-9]+)世代"#, options: [])

  static func localizedName(
    for canonicalName: String, language: String? = nil
  ) -> String {
    let language = language ?? L10n.language
    if language == "ja" {
      return canonicalName
    }
    if canonicalName == "iPhone Air MagSafeバッテリー" {
      // ウィジェットには本体の翻訳カタログがないため、同じ表示名を共有する。
      switch language {
      case "zh-Hans": return "iPhone Air MagSafe电池"
      case "zh-Hant": return "iPhone Air MagSafe電池"
      case "ko": return "iPhone Air MagSafe 배터리"
      case "es": return "Batería MagSafe del iPhone Air"
      case "fr": return "Batterie MagSafe pour iPhone Air"
      case "de": return "iPhone Air MagSafe-Batterie"
      case "pt-BR": return "Bateria MagSafe para iPhone Air"
      case "vi": return "Pin MagSafe cho iPhone Air"
      case "th": return "แบตเตอรี่ MagSafe สำหรับ iPhone Air"
      case "tr": return "iPhone Air MagSafe Pil"
      default: return "iPhone Air MagSafe Battery"
      }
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

  private static func englishOrdinal(_ value: String) -> String {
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
