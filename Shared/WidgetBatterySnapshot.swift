import Foundation

/// アプリ、ウィジェット、ショートカットが共有する読み取り用の記録。
nonisolated struct WidgetBatterySnapshot: Codable, Equatable, Sendable {
  static let currentSchemaVersion = 1
  static let appGroupIdentifier = AppGroupConfiguration.identifier
  static let filename = "widget-battery-snapshot.json"

  let schemaVersion: Int
  let updatedAt: Date
  let analysisDataSource: String
  let accentColor: String
  let appLanguage: String
  let devices: [DeviceSummary]

  nonisolated struct TrendPoint: Codable, Equatable, Sendable {
    let logDate: Date
    let healthPercent: Double
    let cycleCount: Int
  }

  nonisolated struct DeviceSummary: Codable, Equatable, Sendable, Identifiable {
    var id: String { deviceName }
    let deviceName: String
    let modelCode: String?
    let osVersion: String?
    let logDate: Date
    let cycleCount: Int
    let designCapacity: Int
    let nominalCapacity: Int
    let rawCapacity: Int
    let nominalHealthPercent: Double
    let actualHealthPercent: Double
    let settingsDisplayPercent: Int?
    let previousNominalHealthPercent: Double?
    let previousActualHealthPercent: Double?
    let recentNominalPoints: [TrendPoint]
    let recentActualPoints: [TrendPoint]

    /// 保存したログの原文は残し、表示と読み上げにはビルド番号を含めない。
    var displayOSVersion: String? {
      guard let osVersion else { return nil }
      let version = osVersion.prefix { $0 != "(" }.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !version.isEmpty else { return nil }
      let lowercased = version.lowercased()
      for prefix in ["iphone os ", "ipad os ", "watch os "]
      where lowercased == prefix.dropLast() || lowercased.hasPrefix(prefix) {
        let number = version.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        guard !number.isEmpty else { return nil }
        if prefix == "watch os " { return "watchOS " + number }
        let isPad = prefix == "ipad os " || modelCode?.lowercased().hasPrefix("ipad") == true
          || deviceName.lowercased().contains("ipad")
        return (isPad ? "iPadOS " : "iOS ") + number
      }
      return version
    }

    func displayedHealthPercent(for dataSource: String) -> Double {
      dataSource == "actual" ? actualHealthPercent : nominalHealthPercent
    }

    func displayedCapacity(for dataSource: String) -> Int {
      dataSource == "actual" ? rawCapacity : nominalCapacity
    }

    func previousDisplayedHealthPercent(for dataSource: String) -> Double? {
      dataSource == "actual" ? previousActualHealthPercent : previousNominalHealthPercent
    }

    func healthDeltaPercent(for dataSource: String) -> Double? {
      previousDisplayedHealthPercent(for: dataSource).map {
        displayedHealthPercent(for: dataSource) - $0
      }
    }

    func recentPoints(for dataSource: String) -> [TrendPoint] {
      dataSource == "actual" ? recentActualPoints : recentNominalPoints
    }
  }

  static func defaultDirectoryURL(fileManager: FileManager = .default) -> URL? {
    if let container = fileManager.containerURL(
      forSecurityApplicationGroupIdentifier: appGroupIdentifier)
    {
      return container.appendingPathComponent("Library/Application Support", isDirectory: true)
    }
    // 共有コンテナを使えない署名でもアプリ内のショートカットから読み取れるようにする。
    return fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
  }

  static func load(from directoryURL: URL? = defaultDirectoryURL()) -> WidgetBatterySnapshot? {
    guard let url = directoryURL?.appendingPathComponent(filename),
      let data = try? Data(contentsOf: url),
      let snapshot = try? JSONDecoder().decode(Self.self, from: data),
      snapshot.schemaVersion == currentSchemaVersion
    else { return nil }
    return snapshot
  }

  static func save(_ snapshot: WidgetBatterySnapshot, to directoryURL: URL? = defaultDirectoryURL())
    throws
  {
    guard let directoryURL else { throw CocoaError(.fileNoSuchFile) }
    try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    var options: Data.WritingOptions = .atomic
    #if os(iOS)
      options.insert(.completeFileProtectionUntilFirstUserAuthentication)
    #endif
    try JSONEncoder().encode(snapshot).write(
      to: directoryURL.appendingPathComponent(filename), options: options)
  }

  typealias Entry = (
    deviceName: String, modelCode: String?, osVersion: String?, logDate: Date, cycleCount: Int,
    designCapacity: Int, nominalCapacity: Int, rawCapacity: Int, nominalHealthPercent: Double,
    actualHealthPercent: Double, settingsDisplayPercent: Int?
  )

  static func build(
    from entries: [Entry], analysisDataSource: String, accentColor: String, appLanguage: String,
    updatedAt: Date = Date(), maxTrendPoints: Int = 14
  ) -> WidgetBatterySnapshot {
    let limit = min(14, max(0, maxTrendPoints))
    let groups = Dictionary(grouping: entries, by: { $0.deviceName })
    let devices = groups.values.compactMap { records -> DeviceSummary? in
      let sorted = records.sorted {
        ($0.logDate, $0.cycleCount, $0.nominalCapacity, $0.rawCapacity)
          > ($1.logDate, $1.cycleCount, $1.nominalCapacity, $1.rawCapacity)
      }
      guard let latest = sorted.first else { return nil }
      // 最新値、前回値、グラフの全経路で非有限値を除く。
      func finite(_ value: Double) -> Double { value.isFinite ? value : 0 }
      let previous = sorted.dropFirst().first
      let recent = sorted.prefix(limit).reversed()
      return DeviceSummary(
        deviceName: latest.deviceName, modelCode: latest.modelCode, osVersion: latest.osVersion,
        logDate: latest.logDate, cycleCount: latest.cycleCount,
        designCapacity: latest.designCapacity,
        nominalCapacity: latest.nominalCapacity, rawCapacity: latest.rawCapacity,
        nominalHealthPercent: finite(latest.nominalHealthPercent),
        actualHealthPercent: finite(latest.actualHealthPercent),
        settingsDisplayPercent: latest.settingsDisplayPercent,
        previousNominalHealthPercent: previous.map { finite($0.nominalHealthPercent) },
        previousActualHealthPercent: previous.map { finite($0.actualHealthPercent) },
        recentNominalPoints: recent.map {
          TrendPoint(
            logDate: $0.logDate, healthPercent: finite($0.nominalHealthPercent),
            cycleCount: $0.cycleCount)
        },
        recentActualPoints: recent.map {
          TrendPoint(
            logDate: $0.logDate, healthPercent: finite($0.actualHealthPercent),
            cycleCount: $0.cycleCount)
        })
    }.sorted {
      $0.logDate == $1.logDate ? $0.deviceName < $1.deviceName : $0.logDate > $1.logDate
    }
    return Self(
      schemaVersion: currentSchemaVersion, updatedAt: updatedAt,
      analysisDataSource: analysisDataSource, accentColor: accentColor, appLanguage: appLanguage,
      devices: devices)
  }

  /// ギャラリーの表示例も実データと同じ手順で集計する。
  static func makeSample(
    now: Date = Date(), appLanguage: String? = nil, accentColor: String? = nil
  ) -> WidgetBatterySnapshot {
    var entries: [Entry] = []
    let models = [
      ("iPhone 15 Pro", "iPhone16,1", "iOS 18.5", 3274, 215, 96),
      ("iPhone 14", "iPhone14,7", "iOS 18.5", 3279, 487, 89),
      ("Apple Watch Series 9", "Watch7,2", "watchOS 11.5", 308, 312, 93),
    ]
    for (index, model) in models.enumerated() {
      let (name, code, os, design, cycles, health) = model
      for day in 0..<14 {
        let date = now.addingTimeInterval(-Double(day * 86400 + index * 3600))
        let nominal = design * (health * 10 + day) / 1000
        let raw = nominal + design * (day % 5 - 3) / 200
        entries.append(
          (
            name, code, os, date, cycles - day, design, nominal, raw,
            Double(nominal) / Double(design) * 100, Double(raw) / Double(design) * 100,
            health + day / 10
          ))
      }
    }
    return build(
      from: entries, analysisDataSource: "nominal", accentColor: accentColor ?? "green",
      appLanguage: appLanguage ?? "system", updatedAt: now)
  }
}
