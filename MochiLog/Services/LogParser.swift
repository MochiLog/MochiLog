import Foundation

struct LogParser {

  // 解析結果の入れ物
  struct ParseResult {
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
  private struct HeaderJSON: Codable {
    let timestamp: String?
    let os_version: String?
    let bug_type: String?
  }

  private struct MetadataJSON: Codable {
    let startTimestamp: String?
  }

  private struct HardwareJSON: Codable {
    let deviceCapacity: Int?  // GB
    let dramSize: Double?  // GB（7.5のような小数を含む）
    let productSku: String?
  }

  private struct BatteryJSON: Codable {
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

  /// バッテリー候補行の優先順位（構成イベント有無 → 鮮度 → 補助測定値の有無 → イベント詳細優先度 → BatteryPackID → 補助項目数 → 更新時刻 → 出現順）
  private struct BatteryCandidateRank: Comparable {
    let isConfigEvent: Int
    let freshnessPriority: Int
    let hasAuxiliaryMetrics: Int
    let eventPriority: Int
    let packPriority: Int
    let auxiliaryMetricCount: Int
    let updateTime: Double
    let lineIndex: Int

    static func < (lhs: Self, rhs: Self) -> Bool {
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
  private static func batteryEventPriority(for name: String?) -> Int {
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
  private static func auxiliaryMetricCount(in message: BatteryJSON.Message) -> Int {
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
  private static func isUpdateDateStale(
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

  // ★メインの解析関数
  static func parse(
    text: String,
    enableValidation: Bool = true,
    validationThreshold: Double = 10.0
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
    // イベント種別 → 鮮度 → 補助測定値の有無 → BatteryPackID → 更新時刻 → 出現順で最良行を選ぶ。
    typealias BatteryMatch = (
      obj: BatteryJSON, msg: BatteryJSON.Message, rank: BatteryCandidateRank
    )
    var bestMatch: BatteryMatch?
    // 採用行に DOFU が欠落していた場合、同ログ内の新鮮な他 BatteryConfigValueHistogram 行から補完する
    var fallbackDOFU: (value: Double, priority: Int, updateTime: Double)?

    for (index, candidate) in batteryJSONCandidates.enumerated() {
      guard let data = candidate.data(using: .utf8),
        let battery = try? decoder.decode(BatteryJSON.self, from: data),
        let message = battery.message,
        message.last_value_CycleCount != nil,
        let nominal = message.last_value_NominalChargeCapacity, nominal > 0,
        let raw = message.last_value_AppleRawMaxCapacity, raw > 0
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
        isConfigEvent: isConfigEvent,
        freshnessPriority: freshnessPriority,
        hasAuxiliaryMetrics: auxCount > 0 ? 1 : 0,
        eventPriority: eventPriority,
        packPriority: packPriority,
        auxiliaryMetricCount: auxCount,
        updateTime: validUpdateTime ?? -1,
        lineIndex: index
      )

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
      // デバッグログは常に保存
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

    // 識別子から機種名を解決して設計容量を取得（まずはライブラリを参照、無ければログの設計容量をフォールバック）
    if let id = result.deviceModelCode,
      !id.isEmpty,
      let name = DeviceLibrary.getDeviceName(for: id),
      let cap = DeviceProfileStore.shared.capacityVariant(for: name, productSku: result.productSku)?
        .capacity ?? DeviceLibrary.getCapacity(for: name)
    {
      result.designCapacity = cap
    }

    // 各種容量
    let nominal = msg.last_value_NominalChargeCapacity ?? 0
    let raw = msg.last_value_AppleRawMaxCapacity ?? 0
    let lowRate = msg.last_value_MinimumQmax ?? 0

    // バリデーション: ライブラリの設計容量とログ内の値を比較（閾値はパーセント差）
    if enableValidation, let libraryCap = result.designCapacity, libraryCap > 0 {
      let logCapToCheck = msg.last_value_DesignCapacity ?? nominal
      if logCapToCheck > 0 {
        let diffPercent =
          abs(Double(logCapToCheck) - Double(libraryCap)) / Double(libraryCap) * 100.0
        if diffPercent > validationThreshold {
          result.isCapacityMismatch = true
        }
      }
    }

    result.cycleCount = msg.last_value_CycleCount
    result.nominalCapacity = nominal
    result.rawCapacity = raw
    result.lowRateCapacity = lowRate
    result.settingsDisplayPercent = msg.last_value_MaximumCapacityPercent

    // --- 計算処理 ---

    if let designCap = result.designCapacity, designCap > 0 {
      // 割合計算: (値 / 設計) * 100
      result.nominalRatio = (Double(nominal) / Double(designCap)) * 100
      result.rawRatio = (Double(raw) / Double(designCap)) * 100
      result.lowRateRatio = (Double(lowRate) / Double(designCap)) * 100
    }

    // デフレーター: 公称 / 実測
    if raw > 0 {
      result.deflator = (Double(nominal) / Double(raw)) * 100
    }

    // 温度 (maxとminは10で割る、avgは生値を使用)
    if let avgT = msg.last_value_AverageTemperature { result.avgTemp = avgT }
    if let maxT = msg.last_value_MaximumTemperature { result.maxTemp = maxT / 10.0 }
    if let minT = msg.last_value_MinimumTemperature { result.minTemp = minT / 10.0 }

    // 電圧
    result.maxVoltage = msg.last_value_MaximumPackVoltage
    result.minVoltage = msg.last_value_MinimumPackVoltage

    // SoC
    result.dailyMaxSoC = msg.last_value_DailyMaxSoc
    result.dailyMinSoC = msg.last_value_DailyMinSoc

    // 初使用日 (DOFU): 採用行に欠落している場合、新鮮な同ログ内の他構成イベント行から補完する
    if let dofu = msg.last_value_DOFU, dofu.isFinite, dofu > 86400 {
      result.firstUseDate = Date(timeIntervalSince1970: dofu)
    } else if !result.isStaleCachedMeasurement, let fallback = fallbackDOFU?.value {
      result.firstUseDate = Date(timeIntervalSince1970: fallback)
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
    if result.rawCapacity == nil || result.rawCapacity == 0 { missingFields.append("rawCapacity") }
    if !missingFields.isEmpty {
      let format = L10n.string("log_parse_error_missing_fields", table: "Support")
      let message = String(format: format, missingFields.joined(separator: ", "))
      ErrorLogStore.shared.saveLog(message: message, rawText: text)
      NotificationCenter.default.post(name: NSNotification.Name("ParseErrorSaved"), object: nil)
      result.hasErrorSaved = true
    }

    return result
  }

  // --- ヘルパー関数: 行内のJSONブロック抽出 ---
  private static func extractJSON(from line: String) -> String? {
    guard let start = line.firstIndex(of: "{"),
      let end = line.lastIndex(of: "}"),
      start <= end
    else {
      return nil
    }
    return String(line[start...end])
  }

  // 日付パース用
  private static func parseDate(_ str: String) -> Date? {
    LogDateParser.parse(str)
  }

  /// 実測更新時刻が属する UTC 日次 Analytics 集計窓の終了時刻（UTC 翌日 00:00:00）を算出する
  static func resolvedDailyWindowEndDate(for updateDate: Date) -> Date {
    var utcCalendar = Calendar(identifier: .gregorian)
    utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let startOfUTCDay = utcCalendar.startOfDay(for: updateDate)
    return utcCalendar.date(byAdding: .day, value: 1, to: startOfUTCDay) ?? updateDate
  }
}
