import Foundation

@main
struct LanguageTests {
  @MainActor
  static func main() {
    let cases: [(String, String)] = [
      ("ja-JP", "ja"), ("en-GB", "en"), ("zh-CN", "zh-Hans"),
      ("zh-TW", "zh-Hant"), ("zh-HK", "zh-Hant"), ("ko-KR", "ko"),
      ("es-MX", "es"), ("fr-CA", "fr"), ("de-AT", "de"),
      ("pt-BR", "pt-BR"), ("pt-PT", "pt-BR"), ("vi-VN", "vi"), ("th-TH", "th"), ("tr-TR", "tr"),
    ]
    for (device, expected) in cases {
      assert(
        L10n.resolve(selection: "system", preferredLanguages: [device]) == expected,
        "Device language \(device) must resolve to \(expected)")
    }
    assert(L10n.resolve(selection: nil, preferredLanguages: ["xx-XX"]) == "en")
    assert(L10n.resolve(selection: "system", preferredLanguages: ["it-IT", "fr-FR"]) == "fr")
    assert(L10n.resolve(selection: "de", preferredLanguages: ["ja-JP"]) == "de")
    assert(L10n.resolve(selection: nil, preferredLanguages: ["pt-PT", "fr"]) == "pt-BR")
    assert(L10n.resolve(selection: nil, preferredLanguages: ["fr", "pt-PT"]) == "fr")
    assert(L10n.resolve(selection: "pt-PT", preferredLanguages: ["en"]) == "pt-BR")
    assert(AppLanguage.portugueseBrazil.name == "Português (Brasil)")
    assert(AppLanguage.vietnamese.name == "Tiếng Việt")
    assert(AppLanguage.thai.name == "ไทย")
    assert(AppLanguage.turkish.name == "Türkçe")
    let generations = [
      "en": "3rd generation", "ja": "第3世代", "zh-Hans": "第3代", "zh-Hant": "第3代",
      "ko": "3세대", "es": "3.ª generación", "fr": "3e génération", "de": "3. Generation",
      "pt-BR": "3ª geração", "vi": "thế hệ thứ 3", "th": "รุ่นที่ 3", "tr": "3. nesil",
    ]
    assert(Set(generations.keys) == Set(L10n.supportedLanguages))
    for (language, generation) in generations {
      assert(L10n.resolve(selection: language, preferredLanguages: ["ja-JP"]) == language)
      let name = DeviceNameLocalizer.localizedName(for: "iPhone SE (第3世代)", language: language)
      assert(name == "iPhone SE (\(generation))", "\(language): \(name)")
    }
    assert(Set(AppLanguage.allCases.map(\.rawValue)) == Set(["system"] + L10n.supportedLanguages))
    print(
      "PASS: device language matching, unsupported language fallback, explicit override, names and generations in 12 languages"
    )
  }
}
