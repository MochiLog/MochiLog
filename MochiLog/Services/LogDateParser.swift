import Foundation

enum LogDateParser {
  nonisolated private static let lock = NSLock()
  nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()
  nonisolated(unsafe) private static let standard: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
  }()
  nonisolated private static let legacy: [DateFormatter] = {
    ["yyyy-MM-dd HH:mm:ss.SS Z", "yyyy-MM-dd HH:mm:ss.S Z", "yyyy-MM-dd HH:mm:ss Z"].map { format in
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.timeZone = TimeZone(secondsFromGMT: 0)
      formatter.isLenient = false
      formatter.dateFormat = format
      return formatter
    }
  }()

  /// 設定済みフォーマッタを再利用してパースする（入力形式に応じて試行順序を最適化）
  nonisolated static func parse(_ value: String) -> Date? {
    let hasISO8601Separator = value.utf8.contains(UInt8(ascii: "T")) || value.utf8.contains(UInt8(ascii: "t"))
    let hasFractionalDot = value.utf8.contains(UInt8(ascii: "."))

    lock.lock()
    defer { lock.unlock() }

    if hasISO8601Separator {
      if hasFractionalDot {
        if let date = fractional.date(from: value) { return date }
        if let date = standard.date(from: value) { return date }
      } else {
        if let date = standard.date(from: value) { return date }
        if let date = fractional.date(from: value) { return date }
      }
      for formatter in legacy {
        if let date = formatter.date(from: value) { return date }
      }
      return nil
    } else {
      if !hasFractionalDot {
        if let date = legacy[2].date(from: value) { return date }
        if let date = legacy[0].date(from: value) { return date }
        if let date = legacy[1].date(from: value) { return date }
      } else {
        for formatter in legacy {
          if let date = formatter.date(from: value) { return date }
        }
      }
      if let date = fractional.date(from: value) { return date }
      if let date = standard.date(from: value) { return date }
      return nil
    }
  }
}
