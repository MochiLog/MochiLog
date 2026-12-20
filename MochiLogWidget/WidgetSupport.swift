import SwiftUI
import WidgetKit

typealias WidgetDevice = WidgetBatterySnapshot.DeviceSummary

struct WidgetL10n {
  let locale: Locale
  private let bundle: Bundle

  init(language: String? = nil) {
    let selected =
      language
      ?? UserDefaults(suiteName: WidgetBatterySnapshot.appGroupIdentifier)?
      .string(forKey: "appLanguage")
    if let selected, selected != "system",
      let url = Bundle.main.url(forResource: selected, withExtension: "lproj"),
      let localized = Bundle(url: url)
    {
      bundle = localized
      locale = Locale(identifier: selected)
    } else {
      bundle = .main
      locale = .autoupdatingCurrent
    }
  }

  func string(_ key: String) -> String {
    bundle.localizedString(forKey: key, value: nil, table: nil)
  }

  func percent(_ value: Double, signed: Bool = false) -> String {
    let style = FloatingPointFormatStyle<Double>.Percent()
      .precision(.fractionLength(1)).locale(locale)
    return (value / 100).formatted(signed ? style.sign(strategy: .always()) : style)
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
