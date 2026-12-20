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
  static func normalizeOSVersion(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let version = raw.prefix { $0 != "(" }.trimmingCharacters(in: .whitespacesAndNewlines)
    return version.isEmpty ? nil : version
  }

  static func shortOSLabel(from raw: String) -> String {
    guard let version = normalizeOSVersion(raw) else { return "" }
    let lowercased = version.lowercased()
    for prefix in ["watchos ", "watch os ", "iphone os ", "ios ", "ipad os ", "ipados "]
    where lowercased.hasPrefix(prefix) {
      let number = version.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
      return prefix.hasPrefix("watch") ? "w" + number : number
    }
    return version
  }

  static func osUpdateMarkers(
    from records: [(date: Date, deviceName: String, osVersion: String?)],
    startDay: Date, endDay: Date, maxMarkers: Int = 5
  ) -> [OSUpdateMarker] {
    let calendar = Calendar.current
    let start = calendar.startOfDay(for: startDay)
    guard maxMarkers > 0,
      let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: endDay)),
      start < end
    else { return [] }

    // 表示開始前の履歴も調べ、期間内の最初の記録での更新を拾う。
    var previous: [String: String] = [:]
    var seen: [String: Set<String>] = [:]
    var candidates: [OSUpdateMarker] = []
    for record in records.sorted(by: { $0.date < $1.date }) {
      if record.date >= end { break }
      guard let version = normalizeOSVersion(record.osVersion) else { continue }
      let name = record.deviceName
      let last = previous.updateValue(version, forKey: name)
      guard seen[name, default: []].insert(version).inserted,
        let last, last != version, record.date >= start
      else { continue }
      candidates.append(
        OSUpdateMarker(
          id: "\(name):\(record.date.timeIntervalSinceReferenceDate)",
          date: record.date, deviceName: name, osVersion: version,
          shortLabel: shortOSLabel(from: version), previousVersion: last))
    }

    // 端末をまたいで新しい順に採用し、最後に描画順に戻す。
    let spacing = end.timeIntervalSince(start) * 0.12
    var selected: [OSUpdateMarker] = []
    for marker in candidates.reversed() {
      if let newer = selected.last, newer.date.timeIntervalSince(marker.date) < spacing { continue }
      selected.append(marker)
      if selected.count == maxMarkers { break }
    }
    return selected.reversed()
  }

  static func cycleComparisonPoints(
    from records: [(date: Date, deviceName: String, cycleCount: Int, healthPercent: Double)],
    maxPointsPerDevice: Int = 120
  ) -> [CycleComparisonPoint] {
    guard maxPointsPerDevice > 0 else { return [] }
    var latest: [String: [Int: CycleComparisonPoint]] = [:]
    for record in records where record.cycleCount >= 0 && record.healthPercent.isFinite {
      let name = record.deviceName
      let count = record.cycleCount
      if let point = latest[name]?[count], point.logDate > record.date { continue }
      latest[name, default: [:]][count] = CycleComparisonPoint(
        id: "\(name):\(count)", deviceName: name, cycleCount: count,
        healthPercent: record.healthPercent, logDate: record.date)
    }

    var result: [CycleComparisonPoint] = []
    for name in latest.keys.sorted() {
      guard let group = latest[name] else { continue }
      let points = group.values.sorted { $0.cycleCount < $1.cycleCount }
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
