import Foundation

// 実際の記録モデルとパーサーを単体で検証するための共通代替実装。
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
  func insertArchiveReplacement(_ record: BatteryRecord) { working.append(record) }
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
