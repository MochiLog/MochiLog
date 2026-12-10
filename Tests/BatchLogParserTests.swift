import Foundation

struct FileImportResult {}
@MainActor final class AppSettings {
  static let shared = AppSettings()
  var selectedTabIndex = 0
}
enum L10n { static func string(_ key: String, table: String) -> String { key } }
enum DeviceLibrary {
  static func getDeviceName(for identifier: String) -> String? { "Test Device" }
  static func getCapacity(for name: String) -> Int? { 4000 }
}
enum DeviceProfileStore {
  static let shared = DeviceProfileStoreStub()
}
struct DeviceProfileStoreStub {
  struct Variant { let capacity: Int? }
  func capacityVariant(for name: String, productSku: String?) -> Variant? { nil }
}
final class ErrorLogStore {
  static let shared = ErrorLogStore()
  func saveLog(message: String, rawText: String?) {}
}

@main
struct BatchLogParserTests {
  @MainActor static func main() throws {
    for (value, expectedRAM) in [
      ("8", "8 GB"), ("7.5", "7.5 GB"), ("0", "0 GB"), ("-1", nil),
      ("1e100", nil), ("9223372036854775808", nil),
      ("9223372036854774784", "9223372036854774784 GB"),
    ] {
      let text = """
        {"timestamp":"2026-11-18T09:00:00+0900"}
        {"deviceCapacity":256,"dramSize":\(value),"productSku":"C/A"}
        {"hardwareModel":"iPhone99,1","message":{"last_value_CycleCount":42,"last_value_NominalChargeCapacity":3900,"last_value_AppleRawMaxCapacity":3950}}
        """
      let parsed = LogParser.parse(text: text, enableValidation: false)
      assert(parsed.failureDescription == nil && parsed.cycleCount == 42)
      assert(parsed.ram == expectedRAM, "RAM boundary \(value) must not trap or corrupt formatting")
      assert(parsed.storage == "256 GB" && parsed.productSku == "C/A")
      assert(parsed.nominalCapacity == 3900 && parsed.rawCapacity == 3950)
    }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let queue = SharedImportQueue()
    for index in 1...8 {
      let header = "{\"timestamp\":\"2026-09-0\(index) 09:00:00.00 +0900\",\"bug_type\":\"211\"}"
      let metadata = "{\"deviceCapacity\":256,\"dramSize\":7.5,\"productSku\":\"C/A\"}"
      let battery =
        "{\"hardwareModel\":\"iPhone99,1\",\"message\":{\"last_value_CycleCount\":42,\"last_value_NominalChargeCapacity\":3900,\"last_value_AppleRawMaxCapacity\":3950}}"
      let unrelated = "{\"message\":{\"Count\":1,\"errorCode\":0}}"
      let url = directory.appendingPathComponent("Analytics-\(index).ips.ca.synced")
      try (header + "\n" + metadata + "\n" + (index == 8 ? unrelated : battery)).write(
        to: url, atomically: true, encoding: .utf8)
      queue.enqueue(url)
    }
    assert(queue.begin())
    let urls = queue.takeNext()
    assert(urls.count == 8, "All eight inputs must remain queued")
    var valid = 0
    var unsupported = 0
    for url in urls {
      let parsed = LogParser.parse(text: try LogTextReader.read(url), enableValidation: false)
      if parsed.failureDescription == "import_no_battery_measurements" {
        unsupported += 1
      } else {
        assert(parsed.logDate != nil && parsed.cycleCount == 42 && parsed.nominalCapacity == 3900)
        assert(parsed.productSku == "C/A" && parsed.storage == "256 GB" && parsed.ram == "7.5 GB")
        valid += 1
      }
      queue.acknowledge(url)
    }
    queue.finish()
    assert(
      valid == 7 && unsupported == 1, "One nonbattery file must not invalidate seven valid logs")
    let malformed = LogParser.parse(
      text: "{\"message\":{\"last_value_NominalChargeCapacity\":\"invalid\"}}")
    assert(malformed.failureDescription == "import_invalid_battery_format")
    let watchHeader =
      "{\"timestamp\":\"2026-09-29 09:00:00.00 +0900\",\"os_version\":\"Watch OS 27.2\"}"
    let watchBattery =
      "{\"name\":\"BatteryConfigValueHistogramFinal_V2\",\"message\":{\"last_value_CycleCount\":205,\"last_value_NominalChargeCapacity\":366,\"last_value_AppleRawMaxCapacity\":353}}"
    let watchShutdown =
      "{\"name\":\"BatteryShutdownHistogram\",\"message\":{\"last_value_CycleCount\":null,\"last_value_NominalChargeCapacity\":366,\"last_value_AppleRawMaxCapacity\":null}}"
    let watchResult = LogParser.parse(
      text: [watchHeader, watchBattery, watchShutdown].joined(separator: "\n"),
      enableValidation: false)
    assert(
      watchResult.failureDescription == nil && watchResult.cycleCount == 205
        && watchResult.nominalCapacity == 366 && watchResult.rawCapacity == 353,
      "A later Watch shutdown row must not replace a complete battery measurement")

    // Generation research: model metadata and measurement availability are
    // independent. Short, complete NDJSON must remain a valid parser input.
    let generationHeader =
      "{\"timestamp\":\"2026-11-19 09:00:00.00 +0900\",\"os_version\":\"iPhone OS 27.2\",\"bug_type\":\"211\"}"
    let completeMessage: [String: Any] = [
      "last_value_CycleCount": 0,
      "last_value_NominalChargeCapacity": 3900,
      "last_value_AppleRawMaxCapacity": 3950,
    ]
    for model in [nil, "iPhone99,1"] as [String?] {
      var row: [String: Any] = ["message": completeMessage]
      if let model { row["hardwareModel"] = model }
      let json = String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self)
      for separator in ["\n", "\r\n"] {
        let result = LogParser.parse(
          text: generationHeader + separator + json, enableValidation: false)
        assert(result.failureDescription == nil && result.cycleCount == 0)
        assert(result.deviceModelCode == model && result.nominalCapacity == 3900)
      }
    }
    for replacement in [NSNull(), "3900", 0] as [Any] {
      var message = completeMessage
      message["last_value_NominalChargeCapacity"] = replacement
      let row: [String: Any] = ["hardwareModel": "iPhone99,1", "message": message]
      let json = String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self)
      let result = LogParser.parse(text: generationHeader + "\n" + json, enableValidation: false)
      assert(result.failureDescription == "import_invalid_battery_format")
    }
    let metadataOnly = LogParser.parse(
      text: generationHeader + "\n{\"hardwareModel\":\"iPhone99,1\",\"message\":{\"Count\":1}}",
      enableValidation: false)
    assert(metadataOnly.failureDescription == "import_no_battery_measurements")
    assert(metadataOnly.deviceModelCode == nil, "Battery failure precedes model assignment")

    // iOS 27 以降の正常ログ: BatteryPackID=0（実測・DOFUあり）が BatteryPackID=255（キャッシュ再送・DOFUなし）より優先されること
    let freshPackLog = """
      {"timestamp":"2026-12-03 09:00:00.00 +0900","os_version":"iPhone OS 27.0.1 (24A446)","bug_type":"211"}
      {"_marker":"<metadata>","startTimestamp":"2026-12-02T00:00:00Z","deviceCapacity":256,"dramSize":8}
      {"name":"BatteryConfigValueHistogramFinal_V2","message":{"BatteryPackID":0,"Count":1,"last_value_CycleCount":170,"last_value_NominalChargeCapacity":3684,"last_value_AppleRawMaxCapacity":3738,"last_value_DOFU":1764201600.0,"last_value_UpdateTime":1796224455,"last_value_DailyMaxSoc":24,"last_value_DailyMinSoc":1}}
      {"name":"BatteryConfigValueHistogramFinal_V2","message":{"BatteryPackID":255,"Count":6,"last_value_CycleCount":170,"last_value_NominalChargeCapacity":3684,"last_value_AppleRawMaxCapacity":3738,"last_value_DOFU":null,"last_value_UpdateTime":1796224455,"last_value_DailyMaxSoc":24,"last_value_DailyMinSoc":1}}
      """
    let freshParsed = LogParser.parse(text: freshPackLog, enableValidation: false)
    assert(freshParsed.failureDescription == nil, "正常なiOS 27ログは解析成功すること")
    assert(!freshParsed.isStaleCachedMeasurement, "集計窓内の実測行は過去キャッシュ判定されないこと")
    assert(
      freshParsed.firstUseDate == Date(timeIntervalSince1970: 1_764_201_600),
      "BatteryPackID=0からDOFU（初使用日）が取得されること")
    assert(
      freshParsed.logDate == freshParsed.headerLogDate,
      "正常ログのlogDateはヘッダー日時のままであること")

    // iOS 27 以降の過去キャッシュ再送ログ（1日前）: BatteryPackID=255 のみで UpdateTime < startTimestamp
    let staleOneDayLog = """
      {"timestamp":"2026-12-04 09:00:00.00 +0900","os_version":"iPhone OS 27.0.1 (24A446)","bug_type":"211"}
      {"_marker":"<metadata>","startTimestamp":"2026-12-03T00:00:00Z","deviceCapacity":256,"dramSize":8}
      {"name":"BatteryConfigValueHistogramFinal_V2","message":{"BatteryPackID":255,"Count":4,"last_value_CycleCount":170,"last_value_NominalChargeCapacity":3684,"last_value_AppleRawMaxCapacity":3738,"last_value_DOFU":null,"last_value_UpdateTime":1796224455,"last_value_DailyMaxSoc":24,"last_value_DailyMinSoc":1}}
      """
    let staleOneDayParsed = LogParser.parse(text: staleOneDayLog, enableValidation: false)
    assert(staleOneDayParsed.failureDescription == nil)
    assert(staleOneDayParsed.isStaleCachedMeasurement, "前日キャッシュのみのログはstale判定されること")
    assert(
      staleOneDayParsed.logDate == freshParsed.headerLogDate,
      "過去キャッシュログのlogDateは実測日が属する本来の日次窓終了時刻（12/03 09:00 JST）へ補正されること")

    // 2日前のキャッシュ再送ログ（+55h遅延）でも2日前の本来日付へ補正されること
    let staleTwoDaysLog = """
      {"timestamp":"2026-11-29 09:00:00.00 +0900","os_version":"iPhone OS 27.0.1 (24A446)","bug_type":"211"}
      {"_marker":"<metadata>","startTimestamp":"2026-11-28T00:00:00Z"}
      {"name":"BatteryConfigValueHistogramFinal_V2","message":{"BatteryPackID":255,"Count":5,"last_value_CycleCount":165,"last_value_NominalChargeCapacity":3684,"last_value_AppleRawMaxCapacity":3722,"last_value_UpdateTime":1795709360}}
      """
    let staleTwoDaysParsed = LogParser.parse(text: staleTwoDaysLog, enableValidation: false)
    let expectedNov27 = LogDateParser.parse("2026-11-27 09:00:00.00 +0900")
    assert(staleTwoDaysParsed.isStaleCachedMeasurement)
    assert(
      staleTwoDaysParsed.logDate == expectedNov27,
      "2日前のキャッシュは2日前の日次窓終了時刻へ補正されること")

    // startTimestamp がない場合でも header - updateTime >= 24h なら stale 判定されること
    let staleNoMetadataLog = """
      {"timestamp":"2026-12-04 09:00:00.00 +0900","os_version":"iPhone OS 26.5"}
      {"name":"BatteryConfigValueHistogramFinal_V2","message":{"last_value_CycleCount":170,"last_value_NominalChargeCapacity":3684,"last_value_AppleRawMaxCapacity":3738,"last_value_UpdateTime":1796224455}}
      """
    let staleNoMetadataParsed = LogParser.parse(text: staleNoMetadataLog, enableValidation: false)
    assert(staleNoMetadataParsed.isStaleCachedMeasurement)
    assert(staleNoMetadataParsed.logDate == freshParsed.headerLogDate)

    // BatteryPackID=255 のみかつ UpdateTime 欠損の場合は偽の最新日付で保存せずエラーになること
    let staleWithoutUpdateTimeLog = """
      {"timestamp":"2026-12-04 09:00:00.00 +0900","os_version":"iPhone OS 27.0.1 (24A446)"}
      {"_marker":"<metadata>","startTimestamp":"2026-12-03T00:00:00Z"}
      {"name":"BatteryConfigValueHistogramFinal_V2","message":{"BatteryPackID":255,"Count":4,"last_value_CycleCount":170,"last_value_NominalChargeCapacity":3684,"last_value_AppleRawMaxCapacity":3738}}
      """
    let staleNoTimeParsed = LogParser.parse(
      text: staleWithoutUpdateTimeLog, enableValidation: false)
    assert(staleNoTimeParsed.isStaleCachedMeasurement)
    assert(staleNoTimeParsed.failureDescription == "import_stale_battery_measurement")
    print("PASS: stale cached battery detection, UTC window date resolution, and BatteryPackID=0 DOFU preservation")

    // Watch OS 26 等で BatteryConfigValueHistogramFinal_V2 の後ろに別イベントや補助測定値欠落行が並んでも、
    // イベント種別・鮮度・補助測定値完備を優先して正常実測行を選ぶこと
    let watchConfigPlusNoiseLog = """
      {"timestamp":"2026-12-08 09:00:00.00 +0900","os_version":"Watch OS 26.6.1 (23U95)","bug_type":"211"}
      {"_marker":"<metadata>","startTimestamp":"2026-12-07T00:00:00Z","deviceCapacity":32,"dramSize":1.5,"productSku":"LL/A"}
      {"name":"BatteryConfigValueHistogramFinal_V2","message":{"last_value_CycleCount":68,"last_value_NominalChargeCapacity":289,"last_value_AppleRawMaxCapacity":287,"last_value_MinimumQmax":291,"last_value_MaximumCapacityPercent":98,"last_value_AverageTemperature":26,"last_value_MaximumPackVoltage":4341,"last_value_DailyMinSoc":41,"last_value_UpdateTime":1796646820}}
      {"name":"BatteryConfigValueHistogramFinal_V2","message":{"last_value_CycleCount":1,"last_value_NominalChargeCapacity":305,"last_value_AppleRawMaxCapacity":301,"last_value_MinimumQmax":311,"last_value_MaximumCapacityPercent":104}}
      {"name":"BatteryShutdownHistogram","message":{"last_value_CycleCount":1,"last_value_NominalChargeCapacity":305,"last_value_AppleRawMaxCapacity":301,"last_value_MinimumQmax":311,"last_value_MaximumCapacityPercent":104}}
      """
    let watchConfigParsed = LogParser.parse(text: watchConfigPlusNoiseLog, enableValidation: false)
    assert(watchConfigParsed.failureDescription == nil)
    assert(
      watchConfigParsed.cycleCount == 68 && watchConfigParsed.nominalCapacity == 289
        && watchConfigParsed.rawCapacity == 287 && watchConfigParsed.hasAuxiliaryMetrics,
      "補助測定値・更新時刻が揃った BatteryConfigValueHistogramFinal_V2 が後続の不完全行・別イベントより優先されること")

    // iOS 26 の V1 / DOFU / Final_V2 が並ぶログでも Final_V2 を優先すること
    let multiVersionConfigLog = """
      {"timestamp":"2025-12-18 09:00:00.00 +0900","os_version":"iPhone OS 26.1 (23B85)","bug_type":"211"}
      {"name":"BatteryConfigValueHistogramFinal_V2","message":{"last_value_CycleCount":10,"last_value_NominalChargeCapacity":3703,"last_value_AppleRawMaxCapacity":3700,"last_value_AverageTemperature":23,"last_value_DOFU":1764201600.0}}
      {"name":"BatteryConfigValueHistogramFinal_V1","message":{"last_value_CycleCount":10,"last_value_NominalChargeCapacity":3703,"last_value_AppleRawMaxCapacity":3700,"last_value_AverageTemperature":23}}
      """
    let multiVersionParsed = LogParser.parse(text: multiVersionConfigLog, enableValidation: false)
    assert(
      multiVersionParsed.failureDescription == nil
        && multiVersionParsed.firstUseDate == Date(timeIntervalSince1970: 1_764_201_600),
      "Final_V2 が後続の Final_V1 より優先され DOFU を保持すること")
    print("PASS: battery candidate ranking prefers fresh/complete BatteryConfigValueHistogramFinal_V2 over incomplete/other events")

    // M2回帰テスト: `}` が `{` より先に出現する不正行でもクラッシュせず安全に処理すること
    let reversedBracesLog = """
      } timestamp { malformed
      {"timestamp":"2025-12-18 09:00:00.00 +0900","os_version":"iPhone OS 26.1 (23B85)","bug_type":"211"}
      } NominalChargeCapacity { broken line
      {"name":"BatteryConfigValueHistogramFinal_V2","message":{"last_value_CycleCount":10,"last_value_NominalChargeCapacity":3703,"last_value_AppleRawMaxCapacity":3700,"last_value_AverageTemperature":23}}
      """
    let reversedBracesParsed = LogParser.parse(text: reversedBracesLog, enableValidation: false)
    assert(
      reversedBracesParsed.failureDescription == nil && reversedBracesParsed.cycleCount == 10,
      "括弧順序が逆転した行があってもクラッシュせず正常行を解析できること")

    // M3回帰テスト: 古い Final_V2 より新鮮・完全な Final_V1 を優先し、同ログの他構成イベントからDOFUを補完すること
    let freshV1OverStaleV2Log = """
      {"timestamp":"2025-12-18 09:00:00.00 +0900","os_version":"iPhone OS 26.1 (23B85)","bug_type":"211"}
      {"startTimestamp":"2025-12-17 09:00:00.00 +0900"}
      {"name":"BatteryConfigValueHistogramFinal_V2","message":{"BatteryPackID":255,"last_value_CycleCount":9,"last_value_NominalChargeCapacity":3700,"last_value_AppleRawMaxCapacity":3695,"last_value_UpdateTime":1765800000.0}}
      {"name":"BatteryConfigValueHistogramFinal_V1","message":{"BatteryPackID":0,"last_value_CycleCount":10,"last_value_NominalChargeCapacity":3703,"last_value_AppleRawMaxCapacity":3700,"last_value_AverageTemperature":23,"last_value_UpdateTime":1766000000.0}}
      {"name":"BatteryConfigValueHistogram_DOFU","message":{"BatteryPackID":0,"last_value_CycleCount":10,"last_value_NominalChargeCapacity":3703,"last_value_AppleRawMaxCapacity":3700,"last_value_DOFU":1764201600.0,"last_value_UpdateTime":1766000000.0}}
      """
    let freshV1Parsed = LogParser.parse(text: freshV1OverStaleV2Log, enableValidation: false)
    assert(
      freshV1Parsed.failureDescription == nil
        && freshV1Parsed.cycleCount == 10
        && !freshV1Parsed.isStaleCachedMeasurement
        && freshV1Parsed.firstUseDate == Date(timeIntervalSince1970: 1_764_201_600),
      "鮮度・補助測定値で新鮮な Final_V1 が古い Final_V2 に勝ち、DOFUも同ログから補完されること")

    print("PASS: generation matrix: model present/absent, LF/CRLF, zero cycles, missing/invalid measurements")
    if let path = CommandLine.arguments.dropFirst().first {
      let result = LogParser.parse(text: try LogTextReader.read(URL(fileURLWithPath: path)))
      assert(result.failureDescription == "import_no_battery_measurements")
      print("PASS: supplied failure contains no battery measurements")
    }
    print(
      "PASS: eight inputs, seven valid logs plus one nonbattery log, malformed format distinguished"
    )
  }
}
