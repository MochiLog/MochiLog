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
    let message: Message?
    // モデル名はルートにあることが多いが、headerから取るか、ここにあれば使う
    let hardwareModel: String?  // "iPhone14,2" etc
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
    // iOS 27以降の正常ログでは BatteryPackID=0（実測行・DOFUあり）の後に
    // BatteryPackID=255（6時間タイマーによるキャッシュ再送行・DOFU欠落）が出力される。
    // 実測行（BatteryPackID == 0）を最優先し、次に旧OS向け（BatteryPackID未指定 / 255以外）、
    // 最後にキャッシュ再送行（BatteryPackID == 255）へフォールバックする。
    typealias BatteryMatch = (obj: BatteryJSON, msg: BatteryJSON.Message)
    var primaryPackMatch: BatteryMatch?
    var unspecifiedPackMatch: BatteryMatch?
    var otherNonCachedPackMatch: BatteryMatch?
    var cachedPackMatch: BatteryMatch?

    for candidate in batteryJSONCandidates.reversed() {
      guard let data = candidate.data(using: .utf8),
        let battery = try? decoder.decode(BatteryJSON.self, from: data),
        let message = battery.message,
        message.last_value_CycleCount != nil,
        let nominal = message.last_value_NominalChargeCapacity, nominal > 0,
        let raw = message.last_value_AppleRawMaxCapacity, raw > 0
      else { continue }

      switch message.BatteryPackID {
      case 0:
        if primaryPackMatch == nil { primaryPackMatch = (battery, message) }
      case nil:
        if unspecifiedPackMatch == nil { unspecifiedPackMatch = (battery, message) }
      case 255:
        if cachedPackMatch == nil { cachedPackMatch = (battery, message) }
      default:
        if otherNonCachedPackMatch == nil { otherNonCachedPackMatch = (battery, message) }
      }

      // 最優先の BatteryPackID == 0 が見つかれば探索を打ち切る
      if primaryPackMatch != nil { break }
    }

    let isCachedPackOnly =
      primaryPackMatch == nil && unspecifiedPackMatch == nil && otherNonCachedPackMatch == nil
      && cachedPackMatch != nil
    let matchedBattery =
      primaryPackMatch ?? unspecifiedPackMatch ?? otherNonCachedPackMatch ?? cachedPackMatch

    guard let (batObj, msg) = matchedBattery else {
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

    // 3.5. 過去分キャッシュ再送（Stale）の判定と日付補正
    // バッテリーの最終更新時刻が集計開始時刻より前、またはヘッダー時刻より24時間以上前の場合は
    // 当日の新規実測が存在せず過去キャッシュのみが記録されたログとして扱う。
    if let updateTime = msg.last_value_UpdateTime, updateTime.isFinite, updateTime > 86400 {
      result.measurementUpdateDate = Date(timeIntervalSince1970: updateTime)
    }

    let isOlderThanCollectionWindow: Bool
    if let updateDate = result.measurementUpdateDate {
      if let startDate = metadataStartDate {
        isOlderThanCollectionWindow = updateDate < startDate
      } else if let headerDate = result.headerLogDate {
        isOlderThanCollectionWindow = headerDate.timeIntervalSince(updateDate) >= 86400
      } else {
        isOlderThanCollectionWindow = false
      }
    } else {
      isOlderThanCollectionWindow = false
    }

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

    // 初使用日 (DOFU)
    if let dofu = msg.last_value_DOFU, dofu > 0 {
      let dofuDate = Date(timeIntervalSince1970: dofu)
      // 1970/1/1の場合は無視
      if dofuDate.timeIntervalSince1970 > 86400 {
        result.firstUseDate = dofuDate
      }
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
      let end = line.lastIndex(of: "}")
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
