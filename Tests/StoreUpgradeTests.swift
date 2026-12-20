import CoreData
import Foundation
import SwiftData

// 外部同期、ウィジェット、既存の機種別補正を無効にし、永続化処理だけを検証する。
enum AppDistribution { static let supportsICloudSync = false }
final class AppSettings {
  enum Source { case nominal, actual }
  static let shared = AppSettings()
  let analysisDataSource = Source.nominal
  let iCloudSyncEnabled = false
  var lastICloudSyncDate: Double = 0
}
enum WidgetSnapshotWriter { static func sync(records: [BatteryRecord]) {} }
enum LogSourceIdentityStore { static func models() -> [UUID: String] { [:] } }
enum MacTransferManager { static func appendDebugEvent(_ event: String) {} }
enum DeviceLibraryMigrations {
  static func repairIfNeeded<T, U>(_ records: [T], in context: U) {}
}
enum SwiftDataMigrationRunner {
  static func runPendingMigrations(modelContext: ModelContext, completion: () -> Void) {}
}
enum CoreDataMigrationRunner {
  static func runPendingMigrations(viewContext: NSManagedObjectContext, completion: () -> Void) {}
}
enum DeviceLibrary {
  static func localizedName(for name: String) -> String { name }
  static func getSoC(for name: String) -> String? { nil }
  static func getDeviceName(for identifier: String) -> String? { nil }
  static func getCapacity(for name: String) -> Int? { nil }
}
struct DeviceProfileStore {
  static let shared = Self()
  func capacityVariant(for name: String, productSku: String?) -> DeviceCapacityVariant? { nil }
}
nonisolated enum L10n {
  static func string(_ key: String.LocalizationValue, defaultValue: String? = nil, table: String)
    -> String
  {
    String(localized: key)
  }
}
nonisolated struct ErrorLogStore {
  static let shared = Self()
  func saveLog(message: String, rawText: String?) {}
}

@main
struct StoreUpgradeTests {
  static let transportID = UUID(uuidString: "01234567-1234-5000-8000-012345678901")!
  static let origin = UUID()
  static let date = Date(timeIntervalSince1970: 1_797_552_000)

  static func record(id: UUID = UUID(), sku: String = "CH/A", model: String = "iPhone99,1")
    -> BatteryRecord
  {
    BatteryRecord(
      id: id, logDate: date, deviceName: "Test", deviceModelCode: model, productSku: sku,
      physicalDeviceID: origin, cycleCount: 42, designCapacity: 4000,
      nominalCapacity: 3800, rawCapacity: 3000, createdAt: date)
  }

  static func testReplacement(_ store: DataStore) throws {
    store.insert(record(id: transportID))
    if store is CoreDataStore { store.insert(record(id: transportID)) }
    try store.saveChanges()
    let conflict = SyncConflictItem(
      recordID: transportID,
      localSnapshot: [
        "logDate": date, "deviceName": "Test", "productSku": "ZP/A",
        "physicalDeviceID": origin, "deviceModelCode": "iPhone99,1", "cycleCount": 51,
        "nominalCapacity": 3800, "rawCapacity": 3100, "designCapacity": 4000,
      ], serverSnapshot: [:])
    ICloudSyncManager.shared.unresolvedConflicts = [conflict]
    ICloudSyncManager.shared.resolveConflict(conflict, resolution: .local, dataStore: store)
    precondition(ICloudSyncManager.shared.unresolvedConflicts.isEmpty)
    // 表示用キャッシュは重複を隠すため、必ずストアから再取得する。
    let saved = store.fetchRecords(for: "Test")
    precondition(saved.count == 1 && saved[0].id == transportID && saved[0].cycleCount == 51)
    store.insert(record(sku: "J/A", model: "iPhone99,2"))
    try store.saveChanges()
    let newID = UUID()
    let reassigned = try store.reassignPhysicalDeviceID(
      from: origin, to: newID, matchingModelCode: "iPhone99,1")
    precondition(reassigned == 1)
    let profile = DeviceProfile(
      id: "test", name: "Updated", identifiers: [], capacity: 4200, soc: "", boards: [:],
      capacityVariants: [.init(configuration: .physicalSIM, capacity: 3999, region: nil)])
    let updated = try store.applyDeviceProfile(profile, names: ["Test"], identifiers: [])
    precondition(updated == 2)
    let rows = store.fetchRecords(for: "Updated")
    precondition(rows.contains { $0.designCapacity == 3999 && $0.physicalDeviceID == newID })
    precondition(rows.contains { $0.designCapacity == 4200 && $0.physicalDeviceID == origin })
  }

  static func main() throws {
    let source = record()
    precondition(
      WatchBatteryRecord(from: source, analysisDataSource: "actual").diagnosticCode
        == "diag_replace_recommended")
    precondition(
      WatchBatteryRecord(from: source, analysisDataSource: "nominal").diagnosticCode
        == "diag_normal")
    let accessory = record(model: "A3385")
    accessory.rawCapacity = 0
    precondition(accessory.healthPercent == 95 && accessory.rawCapacity == 0)
    precondition(
      WatchBatteryRecord(from: accessory, analysisDataSource: "actual").diagnosticCode
        == "diag_normal")
    let directory = URL(fileURLWithPath: CommandLine.arguments[1])
    let url = directory.appendingPathComponent("MochiLogCoreData.sqlite")
    let legacy = CoreDataStore(storeURL: url)
    let current = SwiftDataStore(inMemory: true)
    legacy.insertArchiveReplacement(record(id: transportID))
    let latest = record(id: transportID)
    latest.cycleCount = 50
    legacy.insertArchiveReplacement(latest)
    try legacy.saveChanges()
    precondition(legacy.fetchRecords(for: "Test").map(\.cycleCount) == [50])
    legacy.delete(latest)
    try legacy.saveChanges()
    try testReplacement(legacy)
    try testReplacement(current)
    print("PASS: 両ストアの UUIDv5 競合解決、端末 ID の付け替え、SKU ごとの設計容量")

    let suite = "MochiLog.StoreUpgradeTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let key = "hasMigratedCoreDataToSwiftData_v1"
    current.migrateLegacyCoreDataStoreIfNeeded(
      storeURL: directory.appendingPathComponent("missing.sqlite"), defaults: defaults)
    precondition(defaults.bool(forKey: key))
    defaults.removeObject(forKey: key)
    current.migrateLegacyCoreDataStoreIfNeeded(storeURL: directory, defaults: defaults)
    precondition(!defaults.bool(forKey: key))
    let duplicated = record()
    legacy.insert(duplicated)
    legacy.insert(duplicated)
    legacy.insert(record(id: transportID))
    try legacy.saveChanges()
    // 旧ストアを開いたまま WAL のデータも読み取り、既存 ID と旧ストア内の重複を除外する。
    for _ in 0..<2 {
      defaults.removeObject(forKey: key)
      current.migrateLegacyCoreDataStoreIfNeeded(storeURL: url, defaults: defaults)
      precondition(defaults.bool(forKey: key))
      current.refreshRecords()
      precondition(current.count == 4)
      precondition(current.recordsDescending.filter { $0.id == duplicated.id }.count == 1)
      precondition(current.recordsDescending.first { $0.id == transportID }?.cycleCount == 51)
    }
    legacy.insert(record())
    try legacy.saveChanges()
    current.migrateLegacyCoreDataStoreIfNeeded(storeURL: url, defaults: defaults)
    current.refreshRecords()
    precondition(current.count == 4 && legacy.count == 6)
    precondition(FileManager.default.fileExists(atPath: url.path))
    print("PASS: 旧 SQLite の保持、対象なし、差分移行、移行の再試行と完了後のスキップ")
  }
}
