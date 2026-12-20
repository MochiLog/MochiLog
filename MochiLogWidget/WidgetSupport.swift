import SwiftUI
import WidgetKit

typealias WidgetDevice = WidgetBatterySnapshot.DeviceSummary

struct WidgetL10n {
  private static let supportedLanguages = [
    "en", "ja", "zh-Hans", "zh-Hant", "ko", "es", "fr", "de", "pt-BR", "vi", "th", "tr",
  ]
  private static let englishBundle = localizedBundle(for: "en")

  let locale: Locale
  private let bundle: Bundle?

  private static func localizedBundle(for language: String) -> Bundle? {
    Bundle.main.url(forResource: language, withExtension: "lproj").flatMap(Bundle.init(url:))
  }

  private static func resolve(_ selection: String?) -> String {
    if let selection, supportedLanguages.contains(selection) { return selection }
    // 本体と同じ優先順で、ポルトガル語の各地域をブラジル版にまとめる。
    let preferences = Locale.preferredLanguages.map { identifier in
      Locale(identifier: identifier).language.languageCode?.identifier == "pt" ? "pt-BR" : identifier
    }
    return Bundle.preferredLocalizations(
      from: supportedLanguages, forPreferences: preferences
    ).first ?? "en"
  }

  init(language: String? = nil) {
    let selected =
      language
      ?? UserDefaults(suiteName: WidgetBatterySnapshot.appGroupIdentifier)?
      .string(forKey: "appLanguage")
    let resolved = Self.resolve(selected)
    bundle = Self.localizedBundle(for: resolved) ?? Self.englishBundle
    locale = Locale(identifier: resolved)
  }

  func string(_ key: String) -> String {
    if let text = bundle?.localizedString(forKey: key, value: nil, table: nil), text != key {
      return text
    }
    if let text = Self.englishBundle?.localizedString(forKey: key, value: nil, table: nil),
      text != key
    {
      return text
    }
    // 英語のリソースも読めない場合に初回の案内を残し、翻訳キーの露出を防ぐ。
    switch key {
    case "no_records": return "No records yet"
    case "import_guide": return "Open MochiLog and import an analytics log."
    default: return "—"
    }
  }

  func percent(_ value: Double, signed: Bool = false) -> String {
    let style = FloatingPointFormatStyle<Double>.Percent()
      .precision(.fractionLength(1)).locale(locale)
    guard signed else { return (value / 100).formatted(style) }
    if abs(value) < 0.05 { return 0.0.formatted(style) }
    // 境界の ±0.05% が偶数丸めで符号付きのゼロにならないようにする。
    let signedStyle = style.rounded(rule: .toNearestOrAwayFromZero).sign(strategy: .always())
    return (value / 100).formatted(signedStyle)
  }

  func date(_ date: Date, year: Bool = false) -> String {
    let style = Date.FormatStyle().month(.abbreviated).day().locale(locale)
    return date.formatted(year ? style.year() : style)
  }

  func number(_ value: Int) -> String {
    value.formatted(.number.locale(locale))
  }
}

extension WidgetDevice {
  var symbol: String {
    for name in [modelCode, deviceName].compactMap({ $0?.lowercased() }) {
      if name.contains("watch") { return "applewatch" }
      if name.contains("ipad") { return "ipad" }
      if name.contains("iphone") { return "iphone" }
      if name.contains("ipod") { return "ipodtouch" }
      if name.contains("mac") { return "laptopcomputer" }
    }
    return "battery.100"
  }
}

struct BatteryEntry: TimelineEntry {
  let date = Date()
  let snapshot: WidgetBatterySnapshot?
  var deviceID: String?

  var device: WidgetDevice? {
    // 削除された端末の代わりに別の端末の値を表示しない。
    snapshot?.devices.first { deviceID == nil || $0.id == deviceID }
  }

  var source: String { snapshot?.analysisDataSource ?? "nominal" }
  var l10n: WidgetL10n { WidgetL10n(language: snapshot?.appLanguage) }

  var accent: Color {
    switch snapshot?.accentColor {
    case "blue": return .blue
    case "orange": return .orange
    case "purple": return .purple
    default: return .green
    }
  }

  func tint(_ health: Double) -> Color {
    health < 80 ? .red : health < 85 ? .orange : accent
  }

  static func sample() -> Self { Self(snapshot: .makeSample()) }

  static func current(deviceID: String? = nil) -> Self {
    Self(snapshot: .load(), deviceID: deviceID)
  }

  var timeline: Timeline<Self> {
    // 通常は保存時にアプリが更新を通知する。読み込みに失敗した場合も後で再試行する。
    Timeline(
      entries: [self], policy: snapshot == nil ? .after(date.addingTimeInterval(1800)) : .never)
  }
}

struct WidgetCardBackgroundModifier: ViewModifier {
  let accessory: Bool
  let accent: Color

  @ViewBuilder private var background: some View {
    if accessory {
      Color.clear
    } else {
      Color(uiColor: .systemBackground)
        .overlay(
          LinearGradient(
            colors: [accent.opacity(0.12), .clear],
            startPoint: .topLeading, endPoint: .bottomTrailing))
    }
  }

  @ViewBuilder func body(content: Content) -> some View {
    if #available(iOS 17.0, *) {
      content.containerBackground(for: .widget) { background }
    } else {
      content.padding(accessory ? 0 : 12).background(background)
    }
  }
}

struct DeviceLabel: View {
  let device: WidgetDevice

  var body: some View {
    HStack(spacing: 4) {
      Image(systemName: device.symbol)
      Text(verbatim: device.deviceName).truncationMode(.tail)
    }
    .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
  }
}

struct CycleLabel: View {
  let count: Int
  let l10n: WidgetL10n

  var body: some View {
    HStack(spacing: 3) {
      Image(systemName: "arrow.triangle.2.circlepath")
      Text(verbatim: l10n.number(count))
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: l10n.string("cycles")))
    .accessibilityValue(Text(verbatim: l10n.number(count)))
  }
}

struct HealthBar: View {
  let health: Double
  let color: Color

  var body: some View {
    GeometryReader { proxy in
      Capsule().fill(Color.secondary.opacity(0.18))
        .overlay(alignment: .leading) {
          Capsule().fill(color).frame(width: proxy.size.width * min(1, max(0, health / 100)))
        }
    }
    .frame(height: 5)
    .accessibilityHidden(true)
  }
}
