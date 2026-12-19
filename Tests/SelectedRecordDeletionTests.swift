import Foundation

// Standalone adapters for display-only dependencies of the production model.
enum DeviceLibrary {
  static func localizedName(for name: String) -> String { name }
  static func getSoC(for name: String) -> String? { nil }
  static func getDeviceName(for identifier: String) -> String? { "iPhone 17" }
  static func getCapacity(for name: String) -> Int? { 3692 }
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
enum L10n { static func string(_ key: String, table: String) -> String { key } }
final class AppSettings {
  enum Source { case nominal, raw }
  static let shared = AppSettings()
  var analysisDataSource = Source.nominal
}

final class DataStore {
  enum Failure: Error { case diskFull }
  var persisted: [BatteryRecord]
  var recordsDescending: [BatteryRecord] = []
  private var working: [BatteryRecord] = []
  var saveCount = 0
  var failSave = false
  init(_ records: [BatteryRecord]) { persisted = records; refreshRecords() }
  func refreshRecords() { working = persisted; recordsDescending = persisted }
  func delete(_ record: BatteryRecord) { working.removeAll { $0.id == record.id } }
  func deleteBatch(_ records: [BatteryRecord]) {
    for record in records { delete(record) }
  }
  func saveChanges() throws {
    saveCount += 1
    if failSave { refreshRecords(); throw Failure.diskFull }
    persisted = working; recordsDescending = persisted
  }
  @discardableResult
  func repairRecord(
    id: UUID,
    firstUseDateIfMissing: Date?,
    correctedLogDate: Date?
  ) throws -> Bool {
    guard let index = working.firstIndex(where: { $0.id == id }) else { return false }
    let target = working[index]
    var changed = false
    if let firstUseDate = firstUseDateIfMissing, target.firstUseDate == nil {
      target.firstUseDate = firstUseDate
      changed = true
    }
    if let correctedLogDate, abs(target.logDate.timeIntervalSince(correctedLogDate)) >= 1.0 {
      target.logDate = correctedLogDate
      changed = true
    }
    guard changed else { return false }
    try saveChanges()
    return true
  }
}

@main
struct SelectedRecordDeletionTests {
  static func record(id: UUID = UUID(), cycles: Int = 100) -> BatteryRecord {
    BatteryRecord(
      id: id, logDate: Date(timeIntervalSince1970: 1_700_000_000),
      deviceName: "iPhone Test", cycleCount: cycles, designCapacity: 4000,
      nominalCapacity: 3800, rawCapacity: 3800)
  }

  static func testBatteryCellRecords() throws {
    let date = Date(timeIntervalSince1970: 1_797_638_400)
    let deviceID = UUID()
    let small = BatteryCellMeasurement(
      packID: 0, cycleCount: 23, nominalCapacity: 1953, rawCapacity: 1969)
    let large = BatteryCellMeasurement(
      packID: 1, cycleCount: 22, nominalCapacity: 3033, rawCapacity: 3062)
    let duo = BatteryRecord(
      logDate: date, deviceName: "iPhone Duo", physicalDeviceID: deviceID, cycleCount: 22,
      designCapacity: 4883, nominalCapacity: 4986, rawCapacity: 5031, batteryCells: [small, large])
    assert(!duo.isLikelySingleCellPartialRecord)
    let cells = duo.resolvedBatteryCells
    assert(cells.map(\.packID) == [1, 0] && cells.map(\.designCapacity) == [2962, 1921])
    assert(duo.batteryCells.allSatisfy { $0.designCapacity == nil })
    let payload = ExactRecordPayload(duo)
    duo.batteryCells.reverse()
    assert(ExactRecordPayload(duo) == payload)
    duo.batteryCells[0].maxTemp = 44.4
    assert(ExactRecordPayload(duo) != payload)
    duo.batteryCells = [small, large]

    let reversed = record()
    reversed.deviceModelCode = "iPhone19,4"
    reversed.batteryCells = [
      BatteryCellMeasurement(packID: 0, cycleCount: 22, nominalCapacity: 3033, rawCapacity: 3062),
      BatteryCellMeasurement(packID: 1, cycleCount: 23, nominalCapacity: 1953, rawCapacity: 1969),
    ]
    assert(reversed.resolvedBatteryCells.map(\.packID) == [0, 1])
    assert(reversed.resolvedBatteryCells.map(\.designCapacity) == [2962, 1921])
    reversed.batteryCells[0] = BatteryCellMeasurement(
      packID: 0, cycleCount: 22, nominalCapacity: 1953, rawCapacity: 1900)
    assert(reversed.resolvedBatteryCells.map(\.packID) == [1, 0])
    reversed.deviceModelCode = nil
    assert(reversed.resolvedBatteryCells.allSatisfy { $0.designCapacity == nil })

    var parsed = LogParser.ParseResult()
    parsed.logDate = date
    parsed.cycleCount = duo.cycleCount
    parsed.nominalCapacity = duo.nominalCapacity
    parsed.rawCapacity = duo.rawCapacity
    parsed.batteryCells = [small, large]
    parsed.avgTemp = 28.5
    func oldRecord() -> BatteryRecord {
      BatteryRecord(
        logDate: date, deviceName: "iPhone Duo", physicalDeviceID: deviceID, cycleCount: 23,
        designCapacity: 4883, nominalCapacity: 1953, rawCapacity: 1969, avgTemp: 29)
    }
    let old = oldRecord()
    let otherDevice = oldRecord()
    otherDevice.physicalDeviceID = UUID()
    let previous = oldRecord()
    previous.logDate = date.addingTimeInterval(-86_400)
    let store = DataStore([old, otherDevice, previous])
    _ = try LogReimportRepair.attemptRepair(
      parseResult: parsed, transportRecordID: nil, deviceName: duo.deviceName,
      physicalDeviceID: nil, in: store)
    assert(store.saveCount == 0, "個体を特定できない同名端末の記録を削除しないこと")
    let outcome = try LogReimportRepair.attemptRepair(
      parseResult: parsed, transportRecordID: nil, deviceName: duo.deviceName,
      physicalDeviceID: deviceID, in: store)
    guard case .removedBrokenRecordForReimport(let deletedIDs) = outcome else {
      fatalError("片セルだけを保存した旧記録が差し替え対象になっていない")
    }
    assert(deletedIDs == [old.id] && store.persisted == [otherDevice, previous])
    store.persisted.append(duo)
    store.refreshRecords()
    let repeated = try LogReimportRepair.attemptRepair(
      parseResult: parsed, transportRecordID: nil, deviceName: duo.deviceName,
      physicalDeviceID: deviceID, in: store)
    guard case .alreadyUpToDate(let kept) = repeated else { fatalError("合算済みの記録が変更された") }
    assert(kept.id == duo.id && store.saveCount == 1)

    let transported = oldRecord()
    transported.nominalCapacity = 3100
    let remoteStore = DataStore([transported])
    parsed.avgTemp = nil
    let remote = try LogReimportRepair.attemptRepair(
      parseResult: parsed, transportRecordID: transported.id, deviceName: nil,
      physicalDeviceID: nil, in: remoteStore)
    guard case .removedBrokenRecordForReimport = remote else { fatalError("転送元の旧記録が残った") }
    assert(remoteStore.persisted.isEmpty)

    let singleStore = DataStore([old])
    parsed.batteryCells = []
    _ = try LogReimportRepair.attemptRepair(
      parseResult: parsed, transportRecordID: nil, deviceName: duo.deviceName,
      physicalDeviceID: deviceID, in: singleStore)
    assert(singleStore.persisted == [old] && old.batteryCellsJSON == nil)
    print("PASS: セル別設計容量、重複判定、旧片セル記録の再取り込みと誤削除防止")
  }

  static func testSingleCellPartialRecords() {
    func sample(
      day: Int = 19, deviceName: String = "iPhone Duo", design: Int = 4883,
      nominal: Int = 1953, raw: Int = 1969, display: Int? = 103
    ) -> BatteryRecord {
      let date = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 12, day: day)
      return BatteryRecord(
        logDate: date.date!, deviceName: deviceName, cycleCount: 23, designCapacity: design,
        nominalCapacity: nominal, rawCapacity: raw, settingsDisplayPercent: display)
    }

    let december12 = sample(day: 12, nominal: 3031, raw: 3070, display: 104)
    let december19 = sample(day: 19, nominal: 1953, raw: 1969, display: 103)
    assert(december12.isLikelySingleCellPartialRecord)
    assert(december19.isLikelySingleCellPartialRecord)
    assert(!sample(nominal: 3400, raw: 3350, display: 70).isLikelySingleCellPartialRecord)
    assert(!sample(deviceName: "iPhone 17", design: 3692).isLikelySingleCellPartialRecord)

    // 内訳があれば、合計容量が低い場合でも片セル扱いにしない。
    let modelOnly = sample(deviceName: "Unknown", display: nil)
    modelOnly.deviceModelCode = "iPhone19,4"
    assert(modelOnly.isLikelySingleCellPartialRecord)
    modelOnly.batteryCells = [
      BatteryCellMeasurement(packID: 0, cycleCount: 23, nominalCapacity: 1953, rawCapacity: 1969)
    ]
    assert(!modelOnly.isLikelySingleCellPartialRecord)

    // 設定表示は75%以上を含み、公称容量と実測容量はどちらも75%未満に限る。
    assert(sample(display: 75).isLikelySingleCellPartialRecord)
    assert(!sample(display: 74).isLikelySingleCellPartialRecord)
    assert(!sample(design: 4000, nominal: 3000).isLikelySingleCellPartialRecord)
    assert(!sample(design: 4000, raw: 3000).isLikelySingleCellPartialRecord)
    for invalid in [0, -1] {
      assert(!sample(design: invalid).isLikelySingleCellPartialRecord)
      assert(!sample(nominal: invalid).isLikelySingleCellPartialRecord)
      assert(!sample(raw: invalid).isLikelySingleCellPartialRecord)
    }
    print("PASS: 旧版の片セル記録と劣化した記録の区別、機種・セル内訳・容量の境界条件")
  }

  static func testFormattedRAM() {
    let sample = record()
    for (reported, expected) in [
      ("7 GB", "8 GB"), ("7.5 GB", "8 GB"), ("11 GB", "12 GB"), ("11.5 GB", "12 GB"),
      ("15 GB", "16 GB"), ("15.5 GB", "16 GB"), ("23 GB", "24 GB"), ("23.5 GB", "24 GB"),
      ("1.5 GB", "1.5 GB"), ("3 GB", "3 GB"), ("4 GB", "4 GB"), ("6 GB", "6 GB"),
      ("11.75gb", "12 GB"), ("12.5 GB", "12.5 GB"),
    ] {
      sample.ram = reported
      assert(sample.formattedRAM == expected, "RAM 表示が一致しない: \(reported)")
    }
    print("PASS: RAM の容量帯別の丸めと小容量端末の表示維持")
  }

  static func main() throws {
    testFormattedRAM()
    try testBatteryCellRecords()
    testSingleCellPartialRecords()
    let a = record(), b = record(), c = record()
    let store = DataStore([a, b, c])
    let plan = SelectedRecordDeletion.Plan(ids: [a.id, c.id], records: store.recordsDescending)
    // Another device deletes one selected record and inserts an identical log
    // with a different ID before the user confirms. It must never be substituted.
    let replacement = record()
    store.persisted = [replacement, c, b]
    let result = try SelectedRecordDeletion.delete(plan, from: store)
    assert(result.deleted == 1 && result.skipped == 1)
    assert(Set(store.persisted.map(\.id)) == [replacement.id, b.id])
    assert(store.saveCount == 1, "Bulk deletion saves once")
    let repeated = try SelectedRecordDeletion.delete(plan, from: store)
    assert(
      repeated.deleted == 0 && store.saveCount == 1,
      "Repeating a confirmation must not delete a replacement or a remaining record")

    let edited = record(), unchanged = record()
    let editStore = DataStore([edited, unchanged])
    let editPlan = SelectedRecordDeletion.Plan(
      ids: [edited.id, unchanged.id], records: editStore.recordsDescending)
    edited.rawCapacity += 1
    let changed = try SelectedRecordDeletion.delete(editPlan, from: editStore)
    assert(
      changed.deleted == 1 && changed.skipped == 1 && editStore.persisted[0].id == edited.id,
      "Synced changes during confirmation are preserved")

    let duplicate = record(id: b.id)
    let ambiguousStore = DataStore([b, duplicate])
    let ambiguous = SelectedRecordDeletion.Plan(
      ids: [b.id], records: ambiguousStore.recordsDescending)
    let ambiguousResult = try SelectedRecordDeletion.delete(ambiguous, from: ambiguousStore)
    assert(ambiguousResult.deleted == 0)
    assert(ambiguousStore.persisted.count == 2 && ambiguousStore.saveCount == 0)

    let failedStore = DataStore([a, b])
    let failedPlan = SelectedRecordDeletion.Plan(
      ids: [a.id], records: failedStore.recordsDescending)
    failedStore.failSave = true
    do {
      _ = try SelectedRecordDeletion.delete(failedPlan, from: failedStore)
      fatalError("A rolled-back save must not report successful deletion")
    } catch DataStore.Failure.diskFull {}
    assert(failedStore.persisted.count == 2 && failedStore.recordsDescending.count == 2)

    let many = (0..<1000).map { _ in record() }
    let manyStore = DataStore(many)
    let manyPlan = SelectedRecordDeletion.Plan(ids: Set(many.prefix(750).map(\.id)), records: many)
    let later = record(); manyStore.persisted.insert(later, at: 0)
    let manyResult = try SelectedRecordDeletion.delete(manyPlan, from: manyStore)
    assert(manyResult.deleted == 750 && manyStore.persisted.count == 251)
    assert(manyStore.persisted.contains { $0.id == later.id })
    assert(manyStore.saveCount == 1)
    print(
      "PASS: stable IDs, concurrent deletion/insertion, changed values, ambiguous IDs, save rollback, and 750-record batch"
    )

    // 過去データ持ち越し（StaleCarryoverRecords）の検出・整理テスト
    let deviceA = UUID()
    let deviceB = UUID()
    let baseTime: TimeInterval = 1_790_812_800  // 2026-10-01 00:00:00 UTC
    func measuredRecord(
      dayOffset: Int,
      deviceID: UUID? = deviceA,
      deviceName: String = "iPad Pro 13 (M4)",
      cycles: Int = 180,
      nominal: Int = 9403,
      raw: Int = 9168,
      minSoC: Int? = 62,
      maxSoC: Int? = 91
    ) -> BatteryRecord {
      BatteryRecord(
        logDate: Date(timeIntervalSince1970: baseTime + Double(dayOffset) * 86_400),
        deviceName: deviceName,
        deviceModelCode: "iPad16,6",
        physicalDeviceID: deviceID,
        cycleCount: cycles,
        designCapacity: 10209,
        nominalCapacity: nominal,
        rawCapacity: raw,
        lowRateCapacity: 9918,
        settingsDisplayPercent: 93,
        avgTemp: 23.0,
        maxTemp: 45.3,
        minTemp: 8.8,
        minSoC: minSoC,
        maxSoC: maxSoC
      )
    }

    var utcCalendar = Calendar(identifier: .gregorian)
    utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!

    let day1 = measuredRecord(dayOffset: 0)
    let day2Carry = measuredRecord(dayOffset: 1)
    let day3Carry = measuredRecord(dayOffset: 2)
    let day4Changed = measuredRecord(dayOffset: 3, cycles: 181, raw: 9200, minSoC: 40, maxSoC: 100)
    let day1SameDayDup = measuredRecord(dayOffset: 0)  // 同日完全一致は ExactDuplicateRecords 側の責務
    let otherDeviceSameValues = measuredRecord(dayOffset: 1, deviceID: deviceB)
    let farApartSameValues = measuredRecord(dayOffset: 15, cycles: 181, raw: 9200, minSoC: 40, maxSoC: 100)
    let minimalNoAux1 = measuredRecord(dayOffset: 20, cycles: 200, raw: 9100, minSoC: nil, maxSoC: nil)
    minimalNoAux1.avgTemp = nil
    minimalNoAux1.maxTemp = nil
    minimalNoAux1.minTemp = nil
    let minimalNoAux2 = measuredRecord(dayOffset: 21, cycles: 200, raw: 9100, minSoC: nil, maxSoC: nil)
    minimalNoAux2.avgTemp = nil
    minimalNoAux2.maxTemp = nil
    minimalNoAux2.minTemp = nil

    let staleStore = DataStore([
      day1, day2Carry, day3Carry, day4Changed, day1SameDayDup,
      otherDeviceSameValues, farApartSameValues, minimalNoAux1, minimalNoAux2,
    ])
    let detected = StaleCarryoverRecords.groups(in: staleStore.recordsDescending, calendar: utcCalendar)
    assert(detected.count == 1, "3日連続の持ち越しは1グループとして検出されること")
    assert(detected[0].originRecord.id == day1.id || detected[0].originRecord.id == day1SameDayDup.id)
    assert(
      Set(detected[0].carryoverRecords.map(\.id)) == [day2Carry.id, day3Carry.id],
      "同日重複・別端末・7日超・補助値なしのレコードは誤検出しないこと")

    let removedCarryover = try StaleCarryoverRecords.removeSelected(
      [detected[0].id], from: staleStore, calendar: utcCalendar)
    assert(removedCarryover == 2, "後続2日分の持ち越し記録だけが削除されること")
    assert(
      !staleStore.persisted.contains { $0.id == day2Carry.id || $0.id == day3Carry.id },
      "持ち越し記録がストアから削除されていること")
    assert(
      staleStore.persisted.contains { $0.id == day1.id }
        && staleStore.persisted.contains { $0.id == day4Changed.id }
        && staleStore.persisted.contains { $0.id == otherDeviceSameValues.id },
      "元の記録と正常記録・別端末記録は保持されること")
    print("PASS: stale carryover detection and deterministic cleanup")

    // PC保管庫からの原本再送による自動修復（DOFU復元・過去キャッシュ誤日付の削除/修正）テスト
    let freshLogText = """
      {"timestamp":"2026-12-03 09:00:00.00 +0900","os_version":"iPhone OS 27.0.1 (24A446)","bug_type":"211"}
      {"_marker":"<metadata>","startTimestamp":"2026-12-02T00:00:00Z","deviceCapacity":256,"dramSize":8}
      {"name":"BatteryConfigValueHistogramFinal_V2","message":{"BatteryPackID":0,"Count":1,"last_value_CycleCount":170,"last_value_NominalChargeCapacity":3684,"last_value_AppleRawMaxCapacity":3738,"last_value_DOFU":1764201600.0,"last_value_UpdateTime":1796224455,"last_value_DailyMaxSoc":24,"last_value_DailyMinSoc":1}}
      {"name":"BatteryConfigValueHistogramFinal_V2","message":{"BatteryPackID":255,"Count":6,"last_value_CycleCount":170,"last_value_NominalChargeCapacity":3684,"last_value_AppleRawMaxCapacity":3738,"last_value_DOFU":null,"last_value_UpdateTime":1796224455,"last_value_DailyMaxSoc":24,"last_value_DailyMinSoc":1}}
      """
    let staleLogText = """
      {"timestamp":"2026-12-04 09:00:00.00 +0900","os_version":"iPhone OS 27.0.1 (24A446)","bug_type":"211"}
      {"_marker":"<metadata>","startTimestamp":"2026-12-03T00:00:00Z","deviceCapacity":256,"dramSize":8}
      {"name":"BatteryConfigValueHistogramFinal_V2","message":{"BatteryPackID":255,"Count":4,"last_value_CycleCount":170,"last_value_NominalChargeCapacity":3684,"last_value_AppleRawMaxCapacity":3738,"last_value_DOFU":null,"last_value_UpdateTime":1796224455,"last_value_DailyMaxSoc":24,"last_value_DailyMinSoc":1}}
      """
    let freshResult = LogParser.parse(text: freshLogText, enableValidation: false)
    let staleResult = LogParser.parse(text: staleLogText, enableValidation: false)
    let dec03Date = LogDateParser.parse("2026-12-03 09:00:00.00 +0900")!
    let dec04Date = LogDateParser.parse("2026-12-04 09:00:00.00 +0900")!
    let expectedDOFU = Date(timeIntervalSince1970: 1_764_201_600)

    // シナリオ1: 12/03（DOFU欠落）と12/04（誤日付のStale）が両方存在する状態で再送 → DOFU復元＋12/04削除
    let phoneID = UUID()
    let idDec03 = UUID()
    let idDec04 = UUID()
    let recDec03 = BatteryRecord(
      id: idDec03, logDate: dec03Date, deviceName: "iPhone 17",
      physicalDeviceID: phoneID, firstUseDate: nil,
      cycleCount: 170, designCapacity: 3692, nominalCapacity: 3684, rawCapacity: 3738)
    let recDec04Stale = BatteryRecord(
      id: idDec04, logDate: dec04Date, deviceName: "iPhone 17",
      physicalDeviceID: phoneID, firstUseDate: nil,
      cycleCount: 170, designCapacity: 3692, nominalCapacity: 3684, rawCapacity: 3738)
    let repairStore1 = DataStore([recDec04Stale, recDec03])

    let out1 = try LogReimportRepair.attemptRepair(
      parseResult: staleResult, transportRecordID: idDec04,
      deviceName: nil, physicalDeviceID: phoneID, in: repairStore1, calendar: utcCalendar)
    if case .removedStaleDuplicate(let deletedID, let kept) = out1 {
      assert(deletedID == idDec04 && kept.id == idDec03)
    } else {
      fatalError("前日記録が存在するStale原本再送では誤日付記録を削除すべき")
    }
    assert(repairStore1.persisted.count == 1 && repairStore1.persisted[0].id == idDec03)

    let out2 = try LogReimportRepair.attemptRepair(
      parseResult: freshResult, transportRecordID: idDec03,
      deviceName: nil, physicalDeviceID: phoneID, in: repairStore1, calendar: utcCalendar)
    if case .repairedFirstUseDate(let updated) = out2 {
      assert(updated.firstUseDate == expectedDOFU)
    } else {
      fatalError("正常原本再送では欠落していたDOFUが補完されるべき")
    }

    // すでにDOFUが入っている場合は再送しても上書きせず .alreadyUpToDate になること
    let out3 = try LogReimportRepair.attemptRepair(
      parseResult: freshResult, transportRecordID: idDec03,
      deviceName: nil, physicalDeviceID: phoneID, in: repairStore1, calendar: utcCalendar)
    if case .alreadyUpToDate = out3 {
    } else {
      fatalError("修復済み記録の再送はalreadyUpToDateを返すべき")
    }

    // シナリオ2: 12/03が欠測しており12/04（誤日付のStale）だけ存在 → 12/04再送で12/03へ日付修正 → 12/03再送でDOFU補完
    let recOnlyDec04 = BatteryRecord(
      id: idDec04, logDate: dec04Date, deviceName: "iPhone 17",
      physicalDeviceID: phoneID, firstUseDate: nil,
      cycleCount: 170, designCapacity: 3692, nominalCapacity: 3684, rawCapacity: 3738)
    let repairStore2 = DataStore([recOnlyDec04])
    let relocated = try LogReimportRepair.attemptRepair(
      parseResult: staleResult, transportRecordID: idDec04,
      deviceName: nil, physicalDeviceID: phoneID, in: repairStore2, calendar: utcCalendar)
    if case .relocatedStaleRecord(let moved) = relocated {
      assert(moved.id == idDec04 && moved.logDate == dec03Date)
    } else {
      fatalError("前日欠測時のStale原本再送では本来の測定日へ日付修正されるべき")
    }
    // その後 12/03 正常原本（別transportID）を再送しても、同日・同端末・同測定値の既存記録へDOFUが補完されること
    let patched = try LogReimportRepair.attemptRepair(
      parseResult: freshResult, transportRecordID: idDec03,
      deviceName: "iPhone 17", physicalDeviceID: phoneID, in: repairStore2, calendar: utcCalendar)
    if case .repairedFirstUseDate(let updated) = patched {
      assert(updated.id == idDec04 && updated.firstUseDate == expectedDOFU && updated.logDate == dec03Date)
    } else {
      fatalError("日付修正済み記録へ正常原本からDOFUが補完されるべき")
    }
    print("PASS: reimport repair (DOFU restoration, stale duplicate removal, missing-day relocation)")

    // シナリオ3: 何度再送されても平気（完全冪等性）＆誤日付に複数コピーがあっても一掃されること
    let dupCopy1 = BatteryRecord(
      id: UUID(), logDate: dec04Date, deviceName: "iPhone 17",
      physicalDeviceID: phoneID, firstUseDate: nil,
      cycleCount: 170, designCapacity: 3692, nominalCapacity: 3684, rawCapacity: 3738)
    let dupCopy2 = BatteryRecord(
      id: UUID(), logDate: dec04Date, deviceName: "iPhone 17",
      physicalDeviceID: phoneID, firstUseDate: nil,
      cycleCount: 170, designCapacity: 3692, nominalCapacity: 3684, rawCapacity: 3738)
    let origDec03 = BatteryRecord(
      id: idDec03, logDate: dec03Date, deviceName: "iPhone 17",
      physicalDeviceID: phoneID, firstUseDate: nil,
      cycleCount: 170, designCapacity: 3692, nominalCapacity: 3684, rawCapacity: 3738)
    let idempotentStore = DataStore([dupCopy1, dupCopy2, origDec03])

    // 1回目のStale再送で誤日付2件がまとめて消えること
    let cleaned = try LogReimportRepair.attemptRepair(
      parseResult: staleResult, transportRecordID: dupCopy1.id,
      deviceName: "iPhone 17", physicalDeviceID: phoneID, in: idempotentStore, calendar: utcCalendar)
    if case .removedStaleDuplicate = cleaned {
      assert(idempotentStore.persisted.count == 1 && idempotentStore.persisted[0].id == idDec03)
    } else {
      fatalError("誤日付の複数コピーが一括で削除されるべき")
    }

    // 正常原本でDOFU復元
    let restored = try LogReimportRepair.attemptRepair(
      parseResult: freshResult, transportRecordID: idDec03,
      deviceName: "iPhone 17", physicalDeviceID: phoneID, in: idempotentStore, calendar: utcCalendar)
    if case .repairedFirstUseDate(let updated) = restored {
      assert(updated.firstUseDate == expectedDOFU)
    } else {
      fatalError("DOFUが復元されるべき")
    }

    // その後さらに5回ずつ再送されてもレコード数・内容・保存回数が一切変わらないこと
    let savesBefore = idempotentStore.saveCount
    for _ in 0..<5 {
      let rFresh = try LogReimportRepair.attemptRepair(
        parseResult: freshResult, transportRecordID: idDec03,
        deviceName: "iPhone 17", physicalDeviceID: phoneID, in: idempotentStore, calendar: utcCalendar)
      if case .alreadyUpToDate = rFresh {} else { fatalError("再送2回目以降はalreadyUpToDateであるべき") }

      let rStale = try LogReimportRepair.attemptRepair(
        parseResult: staleResult, transportRecordID: dupCopy1.id,
        deviceName: "iPhone 17", physicalDeviceID: phoneID, in: idempotentStore, calendar: utcCalendar)
      if case .noMatch = rStale {} else { fatalError("削除済みStaleの再送はnoMatchであるべき") }
    }
    assert(
      idempotentStore.saveCount == savesBefore && idempotentStore.persisted.count == 1
        && idempotentStore.persisted[0].firstUseDate == expectedDOFU,
      "何度再送されても追加の書き込みや重複発生がないこと")
    print("PASS: repeated resend idempotency and multi-copy stale cleanup")

    // シナリオ4: Apple Watch SE (第2世代) 実データ再現（補助測定値なし cycleCount=1 の間欠巻き戻りスパイク検出・グラフ除外・整理）
    let watchPID = UUID(uuidString: "CF903BB4-FED3-5DB0-A648-8DD8607DDF91")!
    func utcDate(_ year: Int, _ month: Int, _ day: Int) -> Date {
      var comps = DateComponents()
      comps.year = year
      comps.month = month
      comps.day = day
      return utcCalendar.date(from: comps)!
    }
    func watchRecord(
      _ y: Int, _ m: Int, _ d: Int,
      model: String = "Watch6,11",
      pid: UUID? = watchPID,
      cycles: Int,
      nominal: Int,
      raw: Int,
      low: Int = 291,
      disp: Int = 98,
      hasAux: Bool = true
    ) -> BatteryRecord {
      BatteryRecord(
        logDate: utcDate(y, m, d),
        deviceName: "Apple Watch SE (第2世代) (44mm)",
        deviceModelCode: model,
        osVersion: "Watch OS 26.6.1 (23U95)",
        physicalDeviceID: pid,
        cycleCount: cycles,
        designCapacity: 296,
        nominalCapacity: nominal,
        rawCapacity: raw,
        lowRateCapacity: low,
        settingsDisplayPercent: disp,
        avgTemp: hasAux ? 26.0 : nil,
        maxTemp: hasAux ? 47.9 : nil,
        minTemp: hasAux ? 10.9 : nil,
        maxVoltage: hasAux ? 4341.0 : nil,
        minVoltage: hasAux ? 3616.0 : nil,
        minSoC: hasAux ? 50 : nil,
        maxSoC: hasAux ? 99 : nil
      )
    }

    let watchDay1 = watchRecord(2026, 7, 27, model: "Watch6,17", pid: nil, cycles: 1, nominal: 305, raw: 301, low: 311, disp: 104, hasAux: false)
    let watchDay2 = watchRecord(2026, 7, 28, model: "Watch6,17", pid: nil, cycles: 1, nominal: 305, raw: 301, low: 311, disp: 104, hasAux: false)
    let watchNormalJul29 = watchRecord(2026, 7, 29, model: "Watch6,17", pid: nil, cycles: 2, nominal: 303, raw: 302, low: 309, disp: 104, hasAux: true)
    let watchSpikeAug14 = watchRecord(2026, 8, 14, pid: nil, cycles: 1, nominal: 305, raw: 301, low: 311, disp: 104, hasAux: false)
    let watchSpikeAug15 = watchRecord(2026, 8, 15, pid: nil, cycles: 1, nominal: 305, raw: 301, low: 311, disp: 104, hasAux: false)
    let watchNormalAug16 = watchRecord(2026, 8, 16, pid: nil, cycles: 11, nominal: 304, raw: 300, low: 309, disp: 104, hasAux: true)
    let watchNormalOct02 = watchRecord(2026, 10, 2, pid: nil, cycles: 35, nominal: 288, raw: 285, low: 293, disp: 98, hasAux: true)
    let watchSpikeOct03 = watchRecord(2026, 10, 3, pid: nil, cycles: 1, nominal: 305, raw: 301, low: 311, disp: 104, hasAux: false)
    let watchSpikeOct05 = watchRecord(2026, 10, 5, pid: nil, cycles: 1, nominal: 305, raw: 301, low: 311, disp: 104, hasAux: false)
    let watchNormalOct18 = watchRecord(2026, 10, 18, pid: nil, cycles: 44, nominal: 289, raw: 285, hasAux: true)
    let watchSpikeOct20 = watchRecord(2026, 10, 20, pid: watchPID, cycles: 1, nominal: 305, raw: 301, low: 311, disp: 104, hasAux: false)
    let watchNormalOct21 = watchRecord(2026, 10, 21, pid: nil, cycles: 45, nominal: 287, raw: 284, hasAux: true)
    let watchSpikeOct24 = watchRecord(2026, 10, 24, pid: watchPID, cycles: 1, nominal: 305, raw: 301, low: 311, disp: 104, hasAux: false)
    let watchNormalOct26 = watchRecord(2026, 10, 26, pid: watchPID, cycles: 48, nominal: 287, raw: 282, hasAux: true)
    let watchNormalNov13 = watchRecord(2026, 11, 13, pid: watchPID, cycles: 56, nominal: 288, raw: 283, hasAux: true)
    let watchSpikeNov15 = watchRecord(2026, 11, 15, pid: watchPID, cycles: 1, nominal: 305, raw: 301, low: 311, disp: 104, hasAux: false)
    let watchNormalNov16 = watchRecord(2026, 11, 16, pid: watchPID, cycles: 58, nominal: 289, raw: 286, hasAux: true)
    let watchNormalNov29 = watchRecord(2026, 11, 29, pid: watchPID, cycles: 64, nominal: 289, raw: 281, hasAux: true)
    let watchSpikeNov30 = watchRecord(2026, 11, 30, pid: watchPID, cycles: 1, nominal: 305, raw: 301, low: 311, disp: 104, hasAux: false)
    let watchNormalDec03 = watchRecord(2026, 12, 3, pid: watchPID, cycles: 66, nominal: 289, raw: 286, hasAux: true)
    let watchSpikeDec05 = watchRecord(2026, 12, 5, pid: watchPID, cycles: 1, nominal: 305, raw: 301, low: 311, disp: 104, hasAux: false)
    let watchNormalDec06 = watchRecord(2026, 12, 6, pid: watchPID, cycles: 68, nominal: 289, raw: 287, hasAux: true)
    let watchSpikeDec08 = watchRecord(2026, 12, 8, pid: watchPID, cycles: 1, nominal: 305, raw: 301, low: 311, disp: 104, hasAux: false)
    let watchNormalDec09 = watchRecord(2026, 12, 9, pid: watchPID, cycles: 69, nominal: 289, raw: 286, hasAux: true)

    let expectedSpikeIDs: Set<UUID> = [
      watchSpikeAug14.id, watchSpikeAug15.id, watchSpikeOct03.id, watchSpikeOct05.id,
      watchSpikeOct20.id, watchSpikeOct24.id, watchSpikeNov15.id, watchSpikeNov30.id,
      watchSpikeDec05.id, watchSpikeDec08.id,
    ]
    let fullWatchTimeline = [
      watchDay1, watchDay2, watchNormalJul29, watchSpikeAug14, watchSpikeAug15, watchNormalAug16,
      watchNormalOct02, watchSpikeOct03, watchSpikeOct05, watchNormalOct18, watchSpikeOct20,
      watchNormalOct21, watchSpikeOct24, watchNormalOct26, watchNormalNov13, watchSpikeNov15,
      watchNormalNov16, watchNormalNov29, watchSpikeNov30, watchNormalDec03, watchSpikeDec05,
      watchNormalDec06, watchSpikeDec08, watchNormalDec09,
    ]
    let detectedSpikeIDs = StaleCarryoverRecords.anomalousRegressionRecordIDs(
      in: fullWatchTimeline, calendar: utcCalendar)
    assert(
      detectedSpikeIDs == expectedSpikeIDs,
      "Watch SE の異常サイクル巻き戻り10件だけが正確に検出され、初日(7/27,28)や正常記録は除外されないこと")

    let watchStore = DataStore(fullWatchTimeline)
    let watchGroups = StaleCarryoverRecords.groups(
      in: watchStore.recordsDescending, calendar: utcCalendar)
    assert(
      watchGroups.count == 1 && watchGroups[0].kind == .anomalousCycleRegression
        && watchGroups[0].removableCount == 10,
      "異常巻き戻り10件が1つの anomalousCycleRegression グループに集約されること")
    let deletedSpikes = try StaleCarryoverRecords.removeSelected(
      [watchGroups[0].id], from: watchStore, calendar: utcCalendar)
    assert(deletedSpikes == 10)
    assert(
      Set(watchStore.persisted.map(\.id)).isDisjoint(with: expectedSpikeIDs)
        && watchStore.persisted.contains { $0.id == watchDay1.id }
        && watchStore.persisted.contains { $0.id == watchNormalDec09.id },
      "異常スパイク10件のみが削除され、初日記録と正常記録がすべて保持されること")

    // 最新日がスパイク（12/08）で12/09がまだ届いていない状態でも検出されること
    let trailingWatchTimeline = fullWatchTimeline.filter { $0.id != watchNormalDec09.id }
    let trailingDetected = StaleCarryoverRecords.anomalousRegressionRecordIDs(
      in: trailingWatchTimeline, calendar: utcCalendar)
    assert(
      trailingDetected.contains(watchSpikeDec08.id),
      "最新日付側の異常巻き戻りスパイク(12/08)も翌日ログ到着前に検出されること")

    // 先頭側がスパイク（10/20 cyc=1 の2日後に 10/26 cyc=48）でも検出されること
    let leadingDetected = StaleCarryoverRecords.anomalousRegressionRecordIDs(
      in: [watchSpikeOct20, watchSpikeOct24, watchNormalOct26], calendar: utcCalendar)
    assert(
      leadingDetected == [watchSpikeOct20.id, watchSpikeOct24.id],
      "先頭側にある物理的に不可能な急増直前の無補助記録も検出されること")

    // 新規取り込み時ガード: 既存履歴が cyc=68 の端末へ無補助 cyc=1 が来た場合はブロックし、正常 cyc=69 は通すこと
    var badIncoming = LogParser.ParseResult()
    badIncoming.logDate = utcDate(2026, 12, 10)
    badIncoming.cycleCount = 1
    badIncoming.nominalCapacity = 305
    badIncoming.rawCapacity = 301
    badIncoming.lowRateCapacity = 311
    badIncoming.settingsDisplayPercent = 104
    assert(
      StaleCarryoverRecords.isAnomalousRegressionImport(
        parseResult: badIncoming,
        deviceName: "Apple Watch SE (第2世代) (44mm)",
        physicalDeviceID: watchPID,
        existingRecords: [watchNormalDec06, watchNormalDec09],
        calendar: utcCalendar),
      "無補助の異常サイクル巻き戻りログの新規取り込みは拒否されること")

    var goodIncoming = badIncoming
    goodIncoming.cycleCount = 70
    goodIncoming.nominalCapacity = 289
    goodIncoming.rawCapacity = 286
    goodIncoming.avgTemp = 26.0
    assert(
      !StaleCarryoverRecords.isAnomalousRegressionImport(
        parseResult: goodIncoming,
        deviceName: "Apple Watch SE (第2世代) (44mm)",
        physicalDeviceID: watchPID,
        existingRecords: [watchNormalDec06, watchNormalDec09],
        calendar: utcCalendar),
      "補助測定値ありの正常ログは通過すること")

    // 誤検出防止1: 実際のバッテリー交換（cyc=400 → cyc=0/1 → cyc=2 → cyc=3）は異常扱いしないこと
    let batteryReplacementNormal = [
      watchRecord(2026, 11, 1, cycles: 400, nominal: 230, raw: 228, hasAux: true),
      watchRecord(2026, 11, 2, cycles: 0, nominal: 305, raw: 304, hasAux: true),
      watchRecord(2026, 11, 3, cycles: 1, nominal: 305, raw: 303, hasAux: true),
      watchRecord(2026, 11, 4, cycles: 2, nominal: 304, raw: 302, hasAux: true),
    ]
    assert(
      StaleCarryoverRecords.anomalousRegressionRecordIDs(
        in: batteryReplacementNormal, calendar: utcCalendar
      ).isEmpty,
      "バッテリー交換による正常なサイクルリセットは誤検出しないこと")

    let batteryReplacementDay1NoAux = [
      watchRecord(2026, 11, 1, cycles: 400, nominal: 230, raw: 228, hasAux: true),
      watchRecord(2026, 11, 2, cycles: 1, nominal: 305, raw: 304, hasAux: false),
      watchRecord(2026, 11, 3, cycles: 2, nominal: 304, raw: 302, hasAux: true),
    ]
    assert(
      StaleCarryoverRecords.anomalousRegressionRecordIDs(
        in: batteryReplacementDay1NoAux, calendar: utcCalendar
      ).isEmpty,
      "交換初日のみ補助値欠落で翌日も低サイクルが継続する場合は誤検出しないこと")

    // 誤検出防止2: 同名モデルの別個体（異なる physicalDeviceID）同士は干渉しないこと
    let watchSecondID = UUID()
    let twoWatchesSameModel = [
      watchRecord(2026, 12, 6, pid: watchPID, cycles: 68, nominal: 289, raw: 287, hasAux: true),
      watchRecord(2026, 12, 8, pid: watchSecondID, cycles: 1, nominal: 305, raw: 301, hasAux: false),
      watchRecord(2026, 12, 9, pid: watchPID, cycles: 69, nominal: 289, raw: 286, hasAux: true),
    ]
    assert(
      StaleCarryoverRecords.anomalousRegressionRecordIDs(
        in: twoWatchesSameModel, calendar: utcCalendar
      ).isEmpty,
      "別 physicalDeviceID を持つ同名端末の低サイクル記録は誤検出しないこと")

    // 原本再取り込み修復: 同日に旧パーサーの無補助 cyc=1 記録がある場合、正常ログ再取り込みで除去され差し替え可能になること
    let brokenDec08 = watchRecord(
      2026, 12, 8, pid: watchPID, cycles: 1, nominal: 305, raw: 301, low: 311, disp: 104,
      hasAux: false)
    let watchRepairStore = DataStore([brokenDec08])
    var fixedDec08Parsed = LogParser.ParseResult()
    fixedDec08Parsed.logDate = utcDate(2026, 12, 8)
    fixedDec08Parsed.cycleCount = 68
    fixedDec08Parsed.nominalCapacity = 289
    fixedDec08Parsed.rawCapacity = 287
    fixedDec08Parsed.avgTemp = 26.0
    let repairBrokenOutcome = try LogReimportRepair.attemptRepair(
      parseResult: fixedDec08Parsed, transportRecordID: nil,
      deviceName: "Apple Watch SE (第2世代) (44mm)", physicalDeviceID: watchPID,
      in: watchRepairStore, calendar: utcCalendar)
    if case .removedBrokenRecordForReimport(let deletedIDs) = repairBrokenOutcome {
      assert(
        deletedIDs == [brokenDec08.id] && watchRepairStore.persisted.isEmpty,
        "同日の破損無補助記録が除去され、呼び出し元で正常記録を保存できる状態になること")
    } else {
      fatalError("破損無補助記録の差し替え時は .removedBrokenRecordForReimport を返すべき")
    }

    // C1回帰テスト: transportRecordID 一致の無補助破損レコード（サイクル差5未満含む）でも .removedBrokenRecordForReimport を返すこと
    let sameTransportID = UUID()
    let brokenSameTransport = BatteryRecord(
      id: sameTransportID,
      logDate: utcDate(2026, 12, 8),
      deviceName: "Apple Watch SE (第2世代) (44mm)",
      physicalDeviceID: watchPID,
      cycleCount: 66,
      designCapacity: 296,
      nominalCapacity: 289,
      rawCapacity: 287
    )
    let transportRepairStore = DataStore([brokenSameTransport])
    let transportBrokenOutcome = try LogReimportRepair.attemptRepair(
      parseResult: fixedDec08Parsed, transportRecordID: sameTransportID,
      deviceName: nil, physicalDeviceID: watchPID,
      in: transportRepairStore, calendar: utcCalendar)
    if case .removedBrokenRecordForReimport(let deletedIDs) = transportBrokenOutcome {
      assert(deletedIDs == [sameTransportID] && transportRepairStore.persisted.isEmpty)
    } else {
      fatalError("同一 transportRecordID の無補助破損レコードも差し替え削除されるべき")
    }

    // H6 + M4回帰テスト: 元記録がDOFUあり・後続持ち越しがDOFUなし（iOS 27過去キャッシュ）かつDay2に2件ある場合も両方検出されること
    let dofuDate = utcDate(2026, 1, 29)
    let originWithDOFU = BatteryRecord(
      id: UUID(), logDate: utcDate(2026, 12, 3), deviceName: "iPhone 17",
      physicalDeviceID: watchPID, firstUseDate: dofuDate, cycleCount: 250,
      designCapacity: 3692, nominalCapacity: 3500, rawCapacity: 3490,
      avgTemp: 25.0, maxVoltage: 4.3, minSoC: 20, maxSoC: 90)
    let staleNoDOFU1 = BatteryRecord(
      id: UUID(), logDate: utcDate(2026, 12, 4), deviceName: "iPhone 17",
      physicalDeviceID: watchPID, firstUseDate: nil, cycleCount: 250,
      designCapacity: 3692, nominalCapacity: 3500, rawCapacity: 3490,
      avgTemp: 25.0, maxVoltage: 4.3, minSoC: 20, maxSoC: 90)
    let staleNoDOFU2 = BatteryRecord(
      id: UUID(), logDate: utcDate(2026, 12, 4).addingTimeInterval(3600), deviceName: "iPhone 17",
      physicalDeviceID: watchPID, firstUseDate: nil, cycleCount: 250,
      designCapacity: 3692, nominalCapacity: 3500, rawCapacity: 3490,
      avgTemp: 25.0, maxVoltage: 4.3, minSoC: 20, maxSoC: 90)
    let dofuStaleGroups = StaleCarryoverRecords.groups(
      in: [originWithDOFU, staleNoDOFU1, staleNoDOFU2], calendar: utcCalendar)
    assert(
      dofuStaleGroups.count == 1 && dofuStaleGroups[0].carryoverRecords.count == 2,
      "DOFU欠落の過去キャッシュ持ち越しとDay2同日2件目がいずれも検出されること")

    // H8回帰テスト: 同名モデル2台（idA, idB）＋旧記録(nil)環境で、新品端末 idB の初回ログが誤拒否されないこと
    let legacyHighCycle = watchRecord(
      2026, 12, 1, pid: nil, cycles: 300, nominal: 280, raw: 275, hasAux: true)
    let deviceAHighCycle = watchRecord(
      2026, 12, 5, pid: watchPID, cycles: 305, nominal: 280, raw: 275, hasAux: true)
    var newDeviceBProbe = LogParser.ParseResult()
    newDeviceBProbe.logDate = utcDate(2026, 12, 8)
    newDeviceBProbe.cycleCount = 1
    newDeviceBProbe.nominalCapacity = 305
    newDeviceBProbe.rawCapacity = 301
    assert(
      !StaleCarryoverRecords.isAnomalousRegressionImport(
        parseResult: newDeviceBProbe,
        deviceName: "Apple Watch SE (第2世代) (44mm)",
        physicalDeviceID: watchSecondID,
        existingRecords: [legacyHighCycle, deviceAHighCycle],
        calendar: utcCalendar),
      "同名モデル2台環境で別個体由来の旧記録が新品端末へ誤統合されないこと")

    // M4回帰テスト: 実バッテリー交換初日（DOFUが過去正常記録より新しい無補助cyc=0）は条件Cで誤拒否しないこと
    let oldBatNormal = BatteryRecord(
      id: UUID(), logDate: utcDate(2026, 12, 1), deviceName: "iPhone 15",
      physicalDeviceID: watchPID, firstUseDate: utcDate(2024, 1, 1), cycleCount: 400,
      designCapacity: 3349, nominalCapacity: 2900, rawCapacity: 2880, avgTemp: 24.0)
    var replacedBatFirstDay = LogParser.ParseResult()
    replacedBatFirstDay.logDate = utcDate(2026, 12, 8)
    replacedBatFirstDay.cycleCount = 0
    replacedBatFirstDay.nominalCapacity = 3350
    replacedBatFirstDay.rawCapacity = 3350
    replacedBatFirstDay.firstUseDate = utcDate(2026, 12, 7)
    assert(
      !StaleCarryoverRecords.isAnomalousRegressionImport(
        parseResult: replacedBatFirstDay, deviceName: "iPhone 15",
        physicalDeviceID: watchPID, existingRecords: [oldBatNormal], calendar: utcCalendar),
      "DOFUが新しい実バッテリー交換初日は異常巻き戻りとして拒否しないこと")

    // M4回帰テスト: repairStaleLog で byID がすでに本来日付にあり別UUIDの誤日付コピーがある場合、誤日付コピーのみ削除すること
    let byIDAlreadyOnDec03 = BatteryRecord(
      id: sameTransportID, logDate: utcDate(2026, 12, 3), deviceName: "iPhone 17",
      physicalDeviceID: watchPID, cycleCount: 250, designCapacity: 3692,
      nominalCapacity: 3500, rawCapacity: 3490)
    let misplacedDupDec04 = BatteryRecord(
      id: UUID(), logDate: utcDate(2026, 12, 4), deviceName: "iPhone 17",
      physicalDeviceID: watchPID, cycleCount: 250, designCapacity: 3692,
      nominalCapacity: 3500, rawCapacity: 3490)
    let staleDupStore = DataStore([byIDAlreadyOnDec03, misplacedDupDec04])
    var staleParsed = LogParser.ParseResult()
    staleParsed.logDate = utcDate(2026, 12, 3)
    staleParsed.headerLogDate = utcDate(2026, 12, 4)
    staleParsed.isStaleCachedMeasurement = true
    staleParsed.cycleCount = 250
    staleParsed.nominalCapacity = 3500
    staleParsed.rawCapacity = 3490
    let staleRepairOut = try LogReimportRepair.attemptRepair(
      parseResult: staleParsed, transportRecordID: sameTransportID,
      deviceName: "iPhone 17", physicalDeviceID: watchPID,
      in: staleDupStore, calendar: utcCalendar)
    if case .removedStaleDuplicate(let deletedID, let kept) = staleRepairOut {
      assert(
        deletedID == misplacedDupDec04.id && kept.id == sameTransportID
          && staleDupStore.persisted.count == 1,
        "byIDが既に本来日付にある場合は誤日付コピーのみ削除し重複移動しないこと")
    } else {
      fatalError("誤日付コピーの削除で .removedStaleDuplicate を返すべき")
    }

    print("PASS: Watch anomalous cycle-regression detection, chart exclusion, import guard, battery-replacement safety, and reimport replacement")
  }
}
