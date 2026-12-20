import Foundation

/// 物理パックごとの測定値。容量は mAh、温度は摂氏、電圧は mV で保持する。
nonisolated struct BatteryCellMeasurement: Codable, Equatable, Hashable, Sendable, Identifiable {
  let packID: Int
  let cycleCount: Int
  var designCapacity: Int?
  let nominalCapacity: Int
  let rawCapacity: Int
  var lowRateCapacity: Int?
  var settingsDisplayPercent: Int?
  var deflator: Double?
  var avgTemp: Double?
  var maxTemp: Double?
  var minTemp: Double?
  var maxVoltage: Double?
  var minVoltage: Double?
  var minSoC: Int?
  var maxSoC: Int?
  var firstUseDate: Date?

  var id: Int { packID }

  /// 比較時にログの行順やキー順の影響を受けないようにする。
  static func encodeJSON(_ cells: [Self]) -> String? {
    guard cells.count >= 2 else { return nil }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    guard let data = try? encoder.encode(cells.sorted { $0.packID < $1.packID }) else { return nil }
    return String(decoding: data, as: UTF8.self)
  }

  static func decodeJSON(_ json: String?) -> [Self] {
    guard let json else { return [] }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let cells = try? decoder.decode([Self].self, from: Data(json.utf8)),
      cells.count >= 2, Set(cells.map(\.packID)).count == cells.count,
      !cells.contains(where: { $0.packID == 255 })
    else { return [] }
    return cells
  }
}

struct LogParser {

  // 解析結果の入れ物
  nonisolated struct ParseResult: Sendable {
    // --- 基本 ---
    var failureDescription: String?
    var logDate: Date?
    /// ログ先頭ヘッダーに記載された元の日時（過去キャッシュ補正前の値）
    var headerLogDate: Date?
    /// バッテリー行の last_value_UpdateTime から復元した実測更新日時
    var measurementUpdateDate: Date?
    /// 集計期間より前に更新された過去分キャッシュのみを含むログか
    var isStaleCachedMeasurement: Bool = false
    var osVersion: String?
    var deviceModelCode: String?
    var productSku: String?

    // --- ハードウェア ---
    var storage: String?  // GB
    var ram: String?  // GB

    // --- バッテリー ---
    var batteryCells: [BatteryCellMeasurement] = []
    var cycleCount: Int?
    var designCapacity: Int?  // 設計
    var nominalCapacity: Int?  // 公称
    var rawCapacity: Int?  // 実測
    var lowRateCapacity: Int?  // 低レート

    // --- 計算値 ---
    var nominalRatio: Double?  // 公称 / 設計 (%)
    var rawRatio: Double?  // 実測 / 設計 (%)
    var lowRateRatio: Double?  // 低レート / 設計 (%)
    var deflator: Double?  // デフレータ
    var settingsDisplayPercent: Int?  // 設定上の表示

    // --- その他 ---
    var firstUseDate: Date?
    var avgTemp: Double?
    var maxTemp: Double?
    var minTemp: Double?
    var maxVoltage: Double?
    var minVoltage: Double?
    var dailyMaxSoC: Int?
    var dailyMinSoC: Int?

    /// 温度・電圧・SoC などの補助測定値が1つ以上取得できたか
    var hasAuxiliaryMetrics: Bool {
      avgTemp != nil || maxTemp != nil || minTemp != nil || maxVoltage != nil || minVoltage != nil
        || dailyMinSoC != nil || dailyMaxSoC != nil
    }

    /// MagSafe バッテリーには実測容量、低レート容量、初回使用日の測定値がない。
    var isMagSafeBatteryCandidate: Bool {
      rawCapacity == 0 && (lowRateCapacity ?? 0) == 0 && firstUseDate == nil
        && deflator == nil && (nominalCapacity ?? 0) > 0
    }

    var diagnosticResult: String?
    // 検出された識別子 (board id -> identifier から決定される場合あり)
    var detectedIdentifier: String?
    // 検出された board id (ログ中に直接見つかった文字列)
    var detectedBoardId: String?

    // バリデーション
    var isCapacityMismatch: Bool = false
    // エラーログが保存されたか
    var hasErrorSaved: Bool = false
  }

  // JSONデコード用の構造体（ログの中身に合わせる）
  private nonisolated struct HeaderJSON: Codable {
    let timestamp: String?
    let os_version: String?
    let bug_type: String?
  }

  private nonisolated struct MetadataJSON: Codable {
    let startTimestamp: String?
  }

  private nonisolated struct HardwareJSON: Codable {
    let deviceCapacity: Int?  // GB
    let dramSize: Double?  // GB（7.5のような小数を含む）
    let productSku: String?
  }

  private nonisolated struct BatteryJSON: Codable {
    struct Message: Codable {
      let BatteryPackID: Int?
      let last_value_CycleCount: Int?
      let last_value_DesignCapacity: Int?
      let last_value_NominalChargeCapacity: Int?
      let last_value_AppleRawMaxCapacity: Int?
      let last_value_MinimumQmax: Int?
      let last_value_MaximumCapacityPercent: Int?

      let last_value_AverageTemperature: Double?
      let last_value_MaximumTemperature: Double?
      let last_value_MinimumTemperature: Double?

      let last_value_MaximumPackVoltage: Double?
      let last_value_MinimumPackVoltage: Double?

      let last_value_DailyMaxSoc: Int?
      let last_value_DailyMinSoc: Int?

      let last_value_DOFU: Double?  // UNIX Time
      let last_value_UpdateTime: Double?  // UNIX Time（バッテリー構成の最終更新時刻）
      let last_value_TotalOperatingTime: Double?  // おそらくHours?
    }
    let name: String?
    let message: Message?
    // モデル名はルートにあることが多いが、headerから取るか、ここにあれば使う
    let hardwareModel: String?  // "iPhone14,2" etc
  }

  /// 実測容量のある端末の行を常に優先し、同じ条件ならイベント種別と鮮度で比較する。
  private nonisolated struct BatteryCandidateRank: Comparable {
    let hasRawCapacity: Int
    let isConfigEvent: Int
    let freshnessPriority: Int
    let hasAuxiliaryMetrics: Int
    let eventPriority: Int
    let packPriority: Int
    let auxiliaryMetricCount: Int
    let updateTime: Double
    let lineIndex: Int

    static func < (lhs: Self, rhs: Self) -> Bool {
      if lhs.hasRawCapacity != rhs.hasRawCapacity { return lhs.hasRawCapacity < rhs.hasRawCapacity }
      if lhs.isConfigEvent != rhs.isConfigEvent { return lhs.isConfigEvent < rhs.isConfigEvent }
      if lhs.freshnessPriority != rhs.freshnessPriority {
        return lhs.freshnessPriority < rhs.freshnessPriority
      }
      if lhs.hasAuxiliaryMetrics != rhs.hasAuxiliaryMetrics {
        return lhs.hasAuxiliaryMetrics < rhs.hasAuxiliaryMetrics
      }
      if lhs.eventPriority != rhs.eventPriority { return lhs.eventPriority < rhs.eventPriority }
      if lhs.packPriority != rhs.packPriority { return lhs.packPriority < rhs.packPriority }
      if lhs.auxiliaryMetricCount != rhs.auxiliaryMetricCount {
        return lhs.auxiliaryMetricCount < rhs.auxiliaryMetricCount
      }
      if lhs.updateTime != rhs.updateTime { return lhs.updateTime < rhs.updateTime }
      return lhs.lineIndex < rhs.lineIndex
    }
  }

  /// CoreAnalytics イベント名からバッテリー構成計測としての信頼度ランクを返す
  private nonisolated static func batteryEventPriority(for name: String?) -> Int {
    guard let name else {
      // 旧形式や最小テストフィクスチャなど name 未指定行は標準候補として扱う
      return 1
    }
    switch name {
    case "BatteryConfigValueHistogramFinal_V2":
      return 5
    case "BatteryConfigValueHistogram_DOFU":
      return 4
    case "BatteryConfigValueHistogramFinal_V1":
      return 3
    case "BatteryConfigValueHistogram_WithAllSafetyKeys_V2":
      return 2
    default:
      if name.hasPrefix("BatteryConfigValueHistogram") { return 1 }
      // シャットダウン系や別目的イベントは BatteryConfig 行より常に低く扱う
      return 0
    }
  }

  /// 温度・電圧・SoC などの補助測定値がいくつ揃っているかを返す
  private nonisolated static func auxiliaryMetricCount(in message: BatteryJSON.Message) -> Int {
    var count = 0
    if message.last_value_AverageTemperature != nil { count += 1 }
    if message.last_value_MaximumTemperature != nil { count += 1 }
    if message.last_value_MinimumTemperature != nil { count += 1 }
    if message.last_value_MaximumPackVoltage != nil { count += 1 }
    if message.last_value_MinimumPackVoltage != nil { count += 1 }
    if message.last_value_DailyMaxSoc != nil { count += 1 }
    if message.last_value_DailyMinSoc != nil { count += 1 }
    return count
  }

  /// last_value_UpdateTime が集計期間より古い過去分キャッシュかを判定する
  private nonisolated static func isUpdateDateStale(
    _ updateDate: Date,
    metadataStartDate: Date?,
    headerLogDate: Date?
  ) -> Bool {
    if let startDate = metadataStartDate {
      return updateDate < startDate
    }
    if let headerDate = headerLogDate {
      return headerDate.timeIntervalSince(updateDate) >= 86400
    }
    return false
  }

  private typealias BatteryMatch = (
    obj: BatteryJSON, msg: BatteryJSON.Message, rank: BatteryCandidateRank
  )

  /// 同じ鮮度の構成イベントだけを使い、別の集計日の測定値を混ぜない。
  private nonisolated static func matchingPacks(
    best: BatteryMatch, byPack: [Int: BatteryMatch]
  ) -> [BatteryMatch] {
    guard byPack.count >= 2, best.rank.isConfigEvent == 1, best.msg.BatteryPackID != 255
    else { return [] }
    return byPack.values.filter { candidate in
      guard candidate.rank.isConfigEvent == 1,
        candidate.rank.freshnessPriority == best.rank.freshnessPriority
      else { return false }
      let first = best.rank.updateTime
      let second = candidate.rank.updateTime
      guard first < 0 || abs(second - first) < 86_400 else { return false }
      guard best.rank.freshnessPriority == 0 else { return true }
      // 過去の再送行は、日付補正後も同じ UTC 集計窓に属する場合だけ合算する。
      return first > 0 && second > 0
        && resolvedDailyWindowEndDate(for: Date(timeIntervalSince1970: first))
          == resolvedDailyWindowEndDate(for: Date(timeIntervalSince1970: second))
    }
  }

  private nonisolated static func cellMeasurement(from match: BatteryMatch) -> BatteryCellMeasurement? {
    let message = match.msg
    guard let packID = message.BatteryPackID, let cycles = message.last_value_CycleCount,
      let nominal = message.last_value_NominalChargeCapacity,
      let raw = message.last_value_AppleRawMaxCapacity
    else { return nil }
    return BatteryCellMeasurement(
      packID: packID, cycleCount: cycles,
      designCapacity: message.last_value_DesignCapacity.flatMap { $0 > 0 ? $0 : nil },
      nominalCapacity: nominal, rawCapacity: raw,
      lowRateCapacity: message.last_value_MinimumQmax.flatMap { $0 > 0 ? $0 : nil },
      settingsDisplayPercent: message.last_value_MaximumCapacityPercent,
      deflator: Double(nominal) / Double(raw) * 100,
      avgTemp: message.last_value_AverageTemperature,
      maxTemp: message.last_value_MaximumTemperature.map { $0 / 10 },
      minTemp: message.last_value_MinimumTemperature.map { $0 / 10 },
      maxVoltage: message.last_value_MaximumPackVoltage,
      minVoltage: message.last_value_MinimumPackVoltage,
      minSoC: message.last_value_DailyMinSoc, maxSoC: message.last_value_DailyMaxSoc,
      firstUseDate: message.last_value_DOFU.flatMap {
        $0.isFinite && $0 > 86_400 ? Date(timeIntervalSince1970: $0) : nil
      })
  }

  /// 全セルの値が揃った容量だけを合算する。異常な入力による整数の桁あふれも除外する。
  private nonisolated static func totalCapacity(_ capacities: [Int?]) -> Int? {
    var total = 0
    for capacity in capacities {
      guard let capacity, capacity > 0, capacity <= Int.max - total else { return nil }
      total += capacity
    }
    return total
  }

  private nonisolated static func aggregatePacks(_ packs: [BatteryMatch], into result: inout ParseResult) {
    guard packs.count >= 2 else { return }
    let cells = packs.compactMap(cellMeasurement).sorted { $0.packID < $1.packID }

    func weightedAverage(_ value: (BatteryCellMeasurement) -> Int?) -> Int? {
      var sum = 0.0
      var weight = 0.0
      for cell in cells {
        guard let measurement = value(cell) else { continue }
        sum += Double(measurement) * Double(cell.nominalCapacity)
        weight += Double(cell.nominalCapacity)
      }
      return weight > 0 ? Int(exactly: (sum / weight).rounded()) : nil
    }

    guard cells.count == packs.count,
      let nominal = totalCapacity(cells.map(\.nominalCapacity)),
      let raw = totalCapacity(cells.map(\.rawCapacity)),
      let cycles = weightedAverage(\.cycleCount)
    else { return }

    result.batteryCells = cells
    result.nominalCapacity = nominal
    result.rawCapacity = raw
    result.lowRateCapacity = totalCapacity(cells.map(\.lowRateCapacity))
    result.designCapacity = totalCapacity(cells.map(\.designCapacity))
    result.cycleCount = cycles
    result.settingsDisplayPercent = weightedAverage(\.settingsDisplayPercent)
    let averages = cells.compactMap(\.avgTemp)
    result.avgTemp = averages.isEmpty ? nil : averages.reduce(0, +) / Double(averages.count)
    result.maxTemp = cells.compactMap(\.maxTemp).max()
    result.minTemp = cells.compactMap(\.minTemp).min()
    result.maxVoltage = cells.compactMap(\.maxVoltage).max()
    result.minVoltage = cells.compactMap(\.minVoltage).min()
    result.dailyMaxSoC = cells.compactMap(\.maxSoC).max()
    result.dailyMinSoC = cells.compactMap(\.minSoC).min()
    result.firstUseDate = cells.compactMap(\.firstUseDate).min()
    if let latest = packs.map({ $0.rank.updateTime }).max(), latest > 0 {
      result.measurementUpdateDate = Date(timeIntervalSince1970: latest)
    }
  }

  static func parse(
    text: String,
    enableValidation: Bool = true,
    validationThreshold: Double = 10.0
  ) -> ParseResult {
    parse(text: text, enableValidation: enableValidation, validationThreshold: validationThreshold,
      saveErrorLog: true) { identifier, sku in
        guard let identifier, !identifier.isEmpty,
          let name = DeviceLibrary.getDeviceName(for: identifier) else { return nil }
        return DeviceProfileStore.shared.capacityVariant(for: name, productSku: sku)?.capacity
          ?? DeviceLibrary.getCapacity(for: name)
      }
  }

  /// 保管ログは保存済みの端末情報で解決し、ワーカーから画面の設定を参照しない。
  nonisolated static func parse(
    text: String, enableValidation: Bool, validationThreshold: Double = 10,
    saveErrorLog: Bool, resolveCapacity: (String?, String?) -> Int?
  ) -> ParseResult {
    var result = ParseResult()
    var headerJSONString: String?
    var metadataJSONString: String?
    var hardwareJSONString: String?
    var batteryJSONCandidates: [String] = []

    // 1パスで必要なJSONを走査する（バッテリー候補は収集のみ行い、後段で優先度順にデコードする）
    text.enumerateLines { line, _ in
      if headerJSONString == nil, line.contains("timestamp") {
        headerJSONString = extractJSON(from: line)
      }

      if metadataJSONString == nil, line.contains("startTimestamp") {
        metadataJSONString = extractJSON(from: line)
      }

      if hardwareJSONString == nil, line.contains("deviceCapacity") {
        hardwareJSONString = extractJSON(from: line)
      }

      if line.contains("NominalChargeCapacity") {
        if let json = extractJSON(from: line) {
          batteryJSONCandidates.append(json)
        }
      }
    }

    let decoder = JSONDecoder()

    // 1. ヘッダー情報の取得 (timestamp, os_version)
    if let headerMatch = headerJSONString,
      let headerData = headerMatch.data(using: .utf8),
      let header = try? decoder.decode(HeaderJSON.self, from: headerData)
    {

      if let ts = header.timestamp {
        // ISO8601などの変換が必要だが、ここでは簡易的にFormatterを使用
        let parsedHeaderDate = parseDate(ts)
        result.logDate = parsedHeaderDate
        result.headerLogDate = parsedHeaderDate
      }
      result.osVersion = header.os_version
    }

    // 1.5. メタデータ行の集計開始時刻 (startTimestamp) を取得
    let metadataStartDate: Date? = {
      guard let metaMatch = metadataJSONString,
        let metaData = metaMatch.data(using: .utf8),
        let meta = try? decoder.decode(MetadataJSON.self, from: metaData),
        let startTimestamp = meta.startTimestamp
      else { return nil }
      return parseDate(startTimestamp)
    }()

    // 2. スペック情報の取得 (deviceCapacity, dramSize)
    if let hwMatch = hardwareJSONString,
      let hwData = hwMatch.data(using: .utf8),
      let hw = try? decoder.decode(HardwareJSON.self, from: hwData)
    {

      if let cap = hw.deviceCapacity { result.storage = "\(cap) GB" }
      if let dram = hw.dramSize {
        if dram.isFinite, dram >= 0 {
          if dram.rounded() == dram {
            // JSONの数値がInt.maxを超える場合はこの任意項目のみ破棄し、計測本体は保持する
            if let whole = Int(exactly: dram) { result.ram = "\(whole) GB" }
          } else {
            result.ram = "\(dram) GB"
          }
        }
      }
      result.productSku = hw.productSku?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // 3. バッテリー情報の取得
    // CoreAnalytics ログには BatteryConfigValueHistogramFinal_V2 以外にも別イベントや
    // BatteryPackID=255（6時間タイマーによるキャッシュ再送行・DOFU欠落）、
    // 温度・電圧・SoCが欠落した不完全行が混在し得るため、
    // 実測容量の有無 → イベント種別 → 鮮度 → 補助測定値の有無などの順で最良行を選ぶ。
    var bestMatch: BatteryMatch?
    var bestMatchByPack: [Int: BatteryMatch] = [:]
    // 採用行に DOFU が欠落していた場合、同ログ内の新鮮な他 BatteryConfigValueHistogram 行から補完する
    var fallbackDOFU: (value: Double, priority: Int, updateTime: Double)?

    for (index, candidate) in batteryJSONCandidates.enumerated() {
      guard let data = candidate.data(using: .utf8),
        let battery = try? decoder.decode(BatteryJSON.self, from: data),
        let message = battery.message,
        message.last_value_CycleCount != nil,
        let nominal = message.last_value_NominalChargeCapacity, nominal > 0,
        let raw = message.last_value_AppleRawMaxCapacity, raw >= 0,
        raw > 0 || ((message.last_value_MinimumQmax ?? 0) == 0 && message.last_value_DOFU == nil)
      else { continue }

      let eventPriority = Self.batteryEventPriority(for: battery.name)
      let isConfigEvent = eventPriority >= 1 ? 1 : 0

      let validUpdateTime: Double? = {
        guard let updateTime = message.last_value_UpdateTime,
          updateTime.isFinite, updateTime > 86400
        else { return nil }
        return updateTime
      }()

      let freshnessPriority: Int
      if let updateTime = validUpdateTime {
        let updateDate = Date(timeIntervalSince1970: updateTime)
        freshnessPriority =
          Self.isUpdateDateStale(
            updateDate, metadataStartDate: metadataStartDate, headerLogDate: result.headerLogDate)
          ? 0 : 2
      } else {
        freshnessPriority = 1
      }

      if isConfigEvent == 1, freshnessPriority >= 1, message.BatteryPackID != 255,
        let dofu = message.last_value_DOFU, dofu.isFinite, dofu > 86400
      {
        let candidateTime = validUpdateTime ?? -1
        if let current = fallbackDOFU {
          if eventPriority > current.priority
            || (eventPriority == current.priority && candidateTime > current.updateTime)
          {
            fallbackDOFU = (dofu, eventPriority, candidateTime)
          }
        } else {
          fallbackDOFU = (dofu, eventPriority, candidateTime)
        }
      }

      let auxCount = Self.auxiliaryMetricCount(in: message)
      let packPriority: Int
      switch message.BatteryPackID {
      case 0: packPriority = 3
      case nil: packPriority = 2
      case 255: packPriority = 0
      default: packPriority = 1
      }

      let rank = BatteryCandidateRank(
        hasRawCapacity: raw > 0 ? 1 : 0,
        isConfigEvent: isConfigEvent,
        freshnessPriority: freshnessPriority,
        hasAuxiliaryMetrics: auxCount > 0 ? 1 : 0,
        eventPriority: eventPriority,
        packPriority: packPriority,
        auxiliaryMetricCount: auxCount,
        updateTime: validUpdateTime ?? -1,
        lineIndex: index
      )

      if raw > 0, let packID = message.BatteryPackID, packID != 255,
        bestMatchByPack[packID].map({ $0.rank < rank }) ?? true
      {
        bestMatchByPack[packID] = (battery, message, rank)
      }
      if bestMatch == nil || bestMatch!.rank < rank {
        bestMatch = (battery, message, rank)
      }
    }

    // 採用された候補自身が BatteryPackID == 255（キャッシュ再送行）かどうかで判定する
    let isCachedPackOnly = bestMatch?.msg.BatteryPackID == 255

    guard let matched = bestMatch else {
      let msg =
        batteryJSONCandidates.isEmpty
        ? L10n.string("import_no_battery_measurements", table: "Home")
        : L10n.string("import_invalid_battery_format", table: "Home")
      result.failureDescription = msg
      // 原本の再解析中は別の保管場所に複製しない。
      guard saveErrorLog else { return result }
      ErrorLogStore.shared.saveLog(message: msg, rawText: text)
      NotificationCenter.default.post(name: NSNotification.Name("ParseErrorSaved"), object: nil)
      result.hasErrorSaved = true
      return result
    }
    let batObj = matched.obj
    let msg = matched.msg

    // 3.5. 過去分キャッシュ再送（Stale）の判定と日付補正
    // バッテリーの最終更新時刻が集計開始時刻より前、またはヘッダー時刻より24時間以上前の場合は
    // 当日の新規実測が存在せず過去キャッシュのみが記録されたログとして扱う。
    if let updateTime = msg.last_value_UpdateTime, updateTime.isFinite, updateTime > 86400 {
      result.measurementUpdateDate = Date(timeIntervalSince1970: updateTime)
    }

    let isOlderThanCollectionWindow =
      result.measurementUpdateDate.map {
        Self.isUpdateDateStale(
          $0, metadataStartDate: metadataStartDate, headerLogDate: result.headerLogDate)
      } ?? false

    if isOlderThanCollectionWindow || (isCachedPackOnly && result.measurementUpdateDate == nil) {
      result.isStaleCachedMeasurement = true
      if let updateDate = result.measurementUpdateDate {
        // 本来の実測が属する UTC 日次 Analytics 集計窓の終了時刻（例: JST 翌朝 09:00）へ日付を補正する
        let resolvedWindowEnd = Self.resolvedDailyWindowEndDate(for: updateDate)
        if let headerDate = result.headerLogDate, resolvedWindowEnd < headerDate {
          result.logDate = resolvedWindowEnd
        } else {
          result.logDate = updateDate
        }
      } else {
        // 更新時刻がなく実測日を復元できないキャッシュ行は、誤った最新日付での保存を防ぐため除外する
        result.failureDescription = L10n.string("import_stale_battery_measurement", table: "Home")
        return result
      }
    }

    // --- 値の詰め込み ---

    // 機種名 (HardwareModel) - まずはJSONに含まれるモデルコードを格納
    let modelCode = batObj.hardwareModel
    result.deviceModelCode = modelCode
    result.detectedIdentifier = modelCode

    let packs = matchingPacks(best: matched, byPack: bestMatchByPack)
    aggregatePacks(packs, into: &result)
    if result.batteryCells.isEmpty {
      // 単セルの場合は従来どおり最良の一行を採用する。
      result.cycleCount = msg.last_value_CycleCount
      result.nominalCapacity = msg.last_value_NominalChargeCapacity
      result.rawCapacity = msg.last_value_AppleRawMaxCapacity
      result.lowRateCapacity = msg.last_value_MinimumQmax ?? 0
      result.settingsDisplayPercent = msg.last_value_MaximumCapacityPercent
      result.avgTemp = msg.last_value_AverageTemperature
      result.maxTemp = msg.last_value_MaximumTemperature.map { $0 / 10 }
      result.minTemp = msg.last_value_MinimumTemperature.map { $0 / 10 }
      result.maxVoltage = msg.last_value_MaximumPackVoltage
      result.minVoltage = msg.last_value_MinimumPackVoltage
      result.dailyMaxSoC = msg.last_value_DailyMaxSoc
      result.dailyMinSoC = msg.last_value_DailyMinSoc
      if let dofu = msg.last_value_DOFU, dofu.isFinite, dofu > 86_400 {
        result.firstUseDate = Date(timeIntervalSince1970: dofu)
      }
    }
    if result.firstUseDate == nil, !result.isStaleCachedMeasurement, let fallback = fallbackDOFU?.value {
      result.firstUseDate = Date(timeIntervalSince1970: fallback)
    }

    // 容量の検証と各割合の計算には、端末全体の値を使う。
    let nominal = result.nominalCapacity ?? 0
    let raw = result.rawCapacity ?? 0
    let loggedDesign = result.batteryCells.isEmpty ? msg.last_value_DesignCapacity : result.designCapacity
    if let libraryCap = resolveCapacity(modelCode, result.productSku) {
      result.designCapacity = libraryCap
      let loggedCapacity = loggedDesign ?? nominal
      if enableValidation, libraryCap > 0, loggedCapacity > 0 {
        let ratio = max(
          Double(loggedCapacity) / Double(libraryCap), Double(libraryCap) / Double(loggedCapacity))
        result.isCapacityMismatch = ratio > max(1.0, validationThreshold)
      }
    }
    if let design = result.designCapacity, design > 0 {
      result.nominalRatio = Double(nominal) / Double(design) * 100
      if raw > 0 { result.rawRatio = Double(raw) / Double(design) * 100 }
      result.lowRateRatio = result.lowRateCapacity.map { Double($0) / Double(design) * 100 }
    }
    if raw > 0 {
      result.deflator = Double(nominal) / Double(raw) * 100
    }

    // 診断結果 (簡易ロジック) - ローカライズキーを使用
    if let health = result.rawRatio {
      if health < 80.0 {
        result.diagnosticResult = L10n.string("diag_replace_recommended", table: "Records")
      } else if health < 90.0 {
        result.diagnosticResult = L10n.string("diag_slightly_degraded", table: "Records")
      } else {
        result.diagnosticResult = L10n.string("diag_normal", table: "Records")
      }
    }

    // デバッグ: 重要フィールドが欠けている場合はログを保存
    var missingFields: [String] = []
    if result.logDate == nil { missingFields.append("logDate") }
    if result.cycleCount == nil { missingFields.append("cycleCount") }
    if result.nominalCapacity == nil || result.nominalCapacity == 0 {
      missingFields.append("nominalCapacity")
    }
    if raw == 0 && !result.isMagSafeBatteryCandidate { missingFields.append("rawCapacity") }
    if saveErrorLog && !missingFields.isEmpty {
      let format = L10n.string("log_parse_error_missing_fields", table: "Support")
      let message = String(format: format, missingFields.joined(separator: ", "))
      ErrorLogStore.shared.saveLog(message: message, rawText: text)
      NotificationCenter.default.post(name: NSNotification.Name("ParseErrorSaved"), object: nil)
      result.hasErrorSaved = true
    }

    return result
  }

  // --- ヘルパー関数: 行内のJSONブロック抽出 ---
  private nonisolated static func extractJSON(from line: String) -> String? {
    guard let start = line.firstIndex(of: "{"),
      let end = line.lastIndex(of: "}"),
      start <= end
    else {
      return nil
    }
    return String(line[start...end])
  }

  // 日付パース用
  private nonisolated static func parseDate(_ str: String) -> Date? {
    LogDateParser.parse(str)
  }

  /// 実測更新時刻が属する UTC 日次 Analytics 集計窓の終了時刻（UTC 翌日 00:00:00）を算出する
  nonisolated static func resolvedDailyWindowEndDate(for updateDate: Date) -> Date {
    var utcCalendar = Calendar(identifier: .gregorian)
    utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let startOfUTCDay = utcCalendar.startOfDay(for: updateDate)
    return utcCalendar.date(byAdding: .day, value: 1, to: startOfUTCDay) ?? updateDate
  }
}
