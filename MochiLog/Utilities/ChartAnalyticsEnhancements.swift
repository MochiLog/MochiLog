import Foundation

enum HealthChartXAxisMode: String, CaseIterable, Identifiable {
  case date, cycles

  var id: String { rawValue }
}

struct OSUpdateMarker: Identifiable, Equatable {
  let id: String
  let date: Date
  let deviceName: String
  let osVersion: String
  let shortLabel: String
  let previousVersion: String
}

struct CycleComparisonPoint: Identifiable, Equatable {
  let id: String
  let deviceName: String
  let cycleCount: Int
  let healthPercent: Double
  let logDate: Date
}

enum ChartAnalyticsEnhancements {
  private static let platforms = [
    (aliases: ["iphone os ", "ios "], prefix: "iOS ", short: ""),
    (aliases: ["ipad os ", "ipados "], prefix: "iPadOS ", short: ""),
    (aliases: ["watch os ", "watchos "], prefix: "watchOS ", short: "w"),
    (aliases: ["mac os ", "macos "], prefix: "macOS ", short: "m"),
    (aliases: ["vision os ", "visionos "], prefix: "visionOS ", short: "v"),
  ]

  static func normalizeOSVersion(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let version = raw.prefix { $0 != "(" }.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !version.isEmpty else { return nil }
    let lowercased = version.lowercased()
    for platform in platforms {
      if let alias = platform.aliases.first(where: { lowercased.hasPrefix($0) }) {
        return platform.prefix + version.dropFirst(alias.count).trimmingCharacters(in: .whitespaces)
      }
    }
    return version
  }

  static func shortOSLabel(from raw: String) -> String {
    guard let version = normalizeOSVersion(raw) else { return "" }
    return shortLabel(for: version)
  }

  private static func shortLabel(for version: String) -> String {
    guard let platform = platforms.first(where: { version.hasPrefix($0.prefix) }) else {
      return version
    }
    return platform.short + version.dropFirst(platform.prefix.count)
  }

  private struct OSReading {
    let date: Date
    let deviceName: String
    let version: String
    let build: Substring?

    var number: Substring {
      version.drop(while: { !$0.isNumber }).prefix { $0.isNumber || $0 == "." }
    }

    var isBeta: Bool {
      version.lowercased().contains("beta") || build?.lowercased().contains("beta") == true
    }
  }

  private static func priority(of marker: OSUpdateMarker) -> Int {
    if marker.osVersion.hasPrefix("watchOS ") { return 0 }
    let number = marker.shortLabel.drop(while: { !$0.isNumber })
    let parts = number.split(separator: ".", omittingEmptySubsequences: false)
    return parts.count == 2 && Int(parts[0]) != nil && parts[1] == "0" ? 2 : 1
  }

  static func osUpdateMarkers(
    from records: [(date: Date, deviceName: String, osVersion: String?)],
    startDay: Date, endDay: Date, maxMarkers: Int = 5,
    badgesOverlap: ((Date, Date) -> Bool)? = nil
  ) -> [OSUpdateMarker] {
    let calendar = Calendar.current
    let start = calendar.startOfDay(for: startDay)
    guard maxMarkers > 0,
      let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: endDay)),
      start < end
    else { return [] }

    // 同時刻の同一端末は数値順で最後の版にまとめ、架空の中間遷移を作らない。
    let readings = records.compactMap { record -> OSReading? in
      guard record.date < end, let raw = record.osVersion,
        let version = normalizeOSVersion(raw)
      else { return nil }
      let build = raw.firstIndex(of: "(").map { raw[$0...].prefix { $0 != ")" } }
      return OSReading(
        date: record.date, deviceName: record.deviceName, version: version, build: build)
    }.sorted { left, right in
      if left.date != right.date { return left.date < right.date }
      if left.deviceName != right.deviceName { return left.deviceName < right.deviceName }
      let order = left.version.compare(right.version, options: .numeric)
      if order != .orderedSame { return order == .orderedAscending }
      if left.version != right.version { return left.version < right.version }
      return (left.build ?? "") < (right.build ?? "")
    }

    // 表示開始前の履歴も調べ、期間内の最初の記録での更新を拾う。
    var previous: [String: OSReading] = [:]
    var pendingRollback: [String: OSReading] = [:]
    var candidates: [OSUpdateMarker] = []
    for (index, reading) in readings.enumerated() {
      let name = reading.deviceName
      if index + 1 < readings.count, readings[index + 1].date == reading.date,
        readings[index + 1].deviceName == name
      {
        continue
      }
      guard var last = previous[name] else {
        previous[name] = reading
        continue
      }

      // 単発の古いログは保留する。旧版の再観測や、別ビルドでの復帰で巻き戻しを確定する。
      if let pending = pendingRollback.removeValue(forKey: name) {
        if reading.version == pending.version
          || (reading.version == last.version && last.build != nil && reading.build != nil
            && reading.build != last.build)
        {
          last = pending
        }
      }
      if reading.version == last.version {
        previous[name] = reading
        continue
      }
      if !reading.number.isEmpty, !last.number.isEmpty,
        reading.number.compare(last.number, options: .numeric) == .orderedAscending
      {
        if last.isBeta {
          previous[name] = reading
        } else {
          pendingRollback[name] = reading
        }
        continue
      }
      previous[name] = reading
      guard reading.date >= start else { continue }
      candidates.append(
        OSUpdateMarker(
          id: "\(name):\(reading.date.timeIntervalSinceReferenceDate)",
          date: reading.date, deviceName: name, osVersion: reading.version,
          shortLabel: shortLabel(for: reading.version), previousVersion: last.version))
    }

    // 日付と実際のバッジ幅の両方で競合を判定し、描画時の再間引きで優先順位が逆転するのを防ぐ。
    let spacing = end.timeIntervalSince(start) * 0.12
    func overlaps(_ newer: OSUpdateMarker, _ older: OSUpdateMarker) -> Bool {
      newer.date.timeIntervalSince(older.date) < spacing
        || badgesOverlap?(newer.date, older.date) == true
    }

    var selected: [OSUpdateMarker] = []
    while let newest = candidates.popLast() {
      var winner = newest
      while let other = candidates.last, overlaps(winner, other) {
        candidates.removeLast()
        if previous.count > 1 && priority(of: other) > priority(of: winner) {
          winner = other
        }
      }
      selected.append(winner)
      if selected.count == maxMarkers { break }
    }
    return selected.reversed()
  }

  private typealias Reading = (
    date: Date, deviceName: String, cycleCount: Int, healthPercent: Double
  )

  private static func latestBatteryPoints(_ records: [Reading]) -> [CycleComparisonPoint] {
    let sorted = records.sorted { left, right in
      if left.date != right.date { return left.date < right.date }
      if left.cycleCount != right.cycleCount { return left.cycleCount < right.cycleCount }
      return left.healthPercent < right.healthPercent
    }
    var latest: [Int: Reading] = [:]
    var maximum = 0
    var previous = 0
    var pendingReset: Reading?
    for record in sorted {
      let count = record.cycleCount
      // 同時刻の重複は確認に使わず、次の記録でも低下幅の半分以上が残れば交換とみなす。
      if let pending = pendingReset, record.date > pending.date,
        count <= previous - (previous - pending.cycleCount) / 2
      {
        latest = [pending.cycleCount: pending]
        maximum = pending.cycleCount
        previous = pending.cycleCount
      }
      let drop = previous - count
      if maximum >= 50, drop >= 20, Double(drop) / Double(previous) >= 0.3 {
        pendingReset = record
        continue
      }
      pendingReset = nil
      previous = count
      maximum = max(maximum, count)
      latest[count] = record
    }
    return latest.values.sorted { $0.cycleCount < $1.cycleCount }.map { record in
      CycleComparisonPoint(
        id: "\(record.deviceName):\(record.cycleCount)", deviceName: record.deviceName,
        cycleCount: record.cycleCount,
        healthPercent: record.healthPercent, logDate: record.date)
    }
  }

  static func cycleComparisonPoints(
    from records: [(date: Date, deviceName: String, cycleCount: Int, healthPercent: Double)],
    maxPointsPerDevice: Int = 120
  ) -> [CycleComparisonPoint] {
    guard maxPointsPerDevice > 0 else { return [] }
    let groups = Dictionary(
      grouping: records.filter { $0.cycleCount >= 0 && $0.healthPercent.isFinite },
      by: \.deviceName)
    var result: [CycleComparisonPoint] = []
    for name in groups.keys.sorted() {
      let points = latestBatteryPoints(groups[name] ?? [])
      if points.count <= maxPointsPerDevice {
        result.append(contentsOf: points)
      } else if maxPointsPerDevice == 1 {
        result.append(contentsOf: points.suffix(1))
      } else {
        // 両端を含む等間隔の位置を、最も近い記録の添字に丸める。
        let step = Double(points.count - 1) / Double(maxPointsPerDevice - 1)
        for index in 0..<maxPointsPerDevice {
          result.append(points[Int((Double(index) * step).rounded())])
        }
      }
    }
    return result
  }

  static func cycleXDomain(for points: [CycleComparisonPoint]) -> ClosedRange<Int> {
    let maximum = points.lazy.map(\.cycleCount).max() ?? 0
    let step = maximum < 100 ? 10.0 : (maximum < 500 ? 50.0 : 100.0)
    let padded = ceil(Double(maximum) * 1.05 / step) * step
    return 0...(padded >= Double(Int.max) ? Int.max : max(50, Int(padded)))
  }
}
