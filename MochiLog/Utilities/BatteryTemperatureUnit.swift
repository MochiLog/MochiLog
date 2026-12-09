import Foundation

nonisolated enum BatteryTemperatureUnit: String {
  case automatic
  case celsius
  case fahrenheit

  static let preferenceKey = "batteryTemperatureUnit"

  func format(
    celsius value: Double, fractionDigits: Int = 1, locale: Locale = .autoupdatingCurrent
  ) -> String {
    let temperature = Measurement(value: value, unit: UnitTemperature.celsius)
    let displayedTemperature =
      self == .fahrenheit ? temperature.converted(to: .fahrenheit) : temperature
    // Weather usage supplies the region's familiar temperature unit.
    let usage: MeasurementFormatUnitUsage<UnitTemperature> =
      self == .automatic ? .weather : .asProvided
    let style = Measurement<UnitTemperature>.FormatStyle(
      width: .abbreviated,
      locale: locale,
      usage: usage,
      numberFormatStyle: .number.precision(.fractionLength(fractionDigits))
    )
    return displayedTemperature.formatted(style)
  }
}
