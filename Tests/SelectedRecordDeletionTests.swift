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

  static func main() throws {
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
  }
}
