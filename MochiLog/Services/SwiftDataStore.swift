import CoreData
import Foundation
import SwiftData

// MARK: - SwiftData スキーマ定義（VersionedSchema でエンティティ名 "BatteryRecord" を維持）

@available(iOS 17, *)
enum CurrentBatterySchema: VersionedSchema {
  static var versionIdentifier = Schema.Version(1, 0, 0)
  static var models: [any PersistentModel.Type] { [BatteryRecord.self] }

  @Model
  final class BatteryRecord {
    var recordID: UUID?  // Optional: 旧レコードには存在しない
    var logDate: Date = Date()
    var deviceName: String = "Unknown"
    var deviceModelCode: String?
    var osVersion: String?
    var productSku: String?
    var physicalDeviceID: UUID?
    var storage: String?
    var ram: String?
    var manufactureDate: String?
    var firstUseDate: Date?
    var cycleCount: Int = 0
    var designCapacity: Int = 0
    var nominalCapacity: Int = 0
    var rawCapacity: Int = 0
    var lowRateCapacity: Int?
    var deflator: Double?
    var settingsDisplayPercent: Int?
    var diagnosticResult: String?
    var avgTemp: Double?
    var maxTemp: Double?
    var minTemp: Double?
    var maxVoltage: Double?
    var minVoltage: Double?
    var minSoC: Int?
    var maxSoC: Int?
    var batteryCellsJSON: String?
    var createdAt: Date = Date()

    init() {}

    /// プレーン BatteryRecord から SwiftData モデルを生成
    convenience init(from record: MochiLog.BatteryRecord) {
      self.init()
      self.recordID = record.id
      self.logDate = record.logDate
      self.deviceName = record.deviceName
      self.deviceModelCode = record.deviceModelCode
      self.osVersion = record.osVersion
      self.productSku = record.productSku
      self.physicalDeviceID = record.physicalDeviceID
      self.storage = record.storage
      self.ram = record.ram
      self.manufactureDate = record.manufactureDate
      self.firstUseDate = record.firstUseDate
      self.cycleCount = record.cycleCount
      self.designCapacity = record.designCapacity
      self.nominalCapacity = record.nominalCapacity
      self.rawCapacity = record.rawCapacity
      self.lowRateCapacity = record.lowRateCapacity
      self.deflator = record.deflator
      self.settingsDisplayPercent = record.settingsDisplayPercent
      self.diagnosticResult = record.diagnosticResult
      self.avgTemp = record.avgTemp
      self.maxTemp = record.maxTemp
      self.minTemp = record.minTemp
      self.maxVoltage = record.maxVoltage
      self.minVoltage = record.minVoltage
      self.minSoC = record.minSoC
      self.maxSoC = record.maxSoC
      self.batteryCellsJSON = record.batteryCellsJSON
      self.createdAt = record.createdAt
    }

    /// SwiftData モデル → プレーン BatteryRecord 変換（副作用なしの純粋な読み取り）
    func toBatteryRecord() -> MochiLog.BatteryRecord {
      MochiLog.BatteryRecord(
        id: recordID ?? UUID(),
        logDate: logDate,
        deviceName: deviceName,
        deviceModelCode: deviceModelCode,
        osVersion: osVersion,
        productSku: productSku,
        physicalDeviceID: physicalDeviceID,
        storage: storage,
        ram: ram,
        manufactureDate: manufactureDate,
        firstUseDate: firstUseDate,
        cycleCount: cycleCount,
        designCapacity: designCapacity,
        nominalCapacity: nominalCapacity,
        rawCapacity: rawCapacity,
        lowRateCapacity: lowRateCapacity,
        deflator: deflator,
        settingsDisplayPercent: settingsDisplayPercent,
        diagnosticResult: diagnosticResult,
        avgTemp: avgTemp,
        maxTemp: maxTemp,
        minTemp: minTemp,
        maxVoltage: maxVoltage,
        minVoltage: minVoltage,
        minSoC: minSoC,
        maxSoC: maxSoC,
        batteryCells: BatteryCellMeasurement.decodeJSON(batteryCellsJSON),
        createdAt: createdAt
      )
    }

    /// BatteryRecord の変更を反映
    func update(from record: MochiLog.BatteryRecord) {
      self.logDate = record.logDate
      self.deviceName = record.deviceName
      self.deviceModelCode = record.deviceModelCode
      self.osVersion = record.osVersion
      self.productSku = record.productSku
      self.physicalDeviceID = record.physicalDeviceID
      self.storage = record.storage
      self.ram = record.ram
      self.manufactureDate = record.manufactureDate
      self.firstUseDate = record.firstUseDate
      self.cycleCount = record.cycleCount
      self.designCapacity = record.designCapacity
      self.nominalCapacity = record.nominalCapacity
      self.rawCapacity = record.rawCapacity
      self.lowRateCapacity = record.lowRateCapacity
      self.deflator = record.deflator
      self.settingsDisplayPercent = record.settingsDisplayPercent
      self.diagnosticResult = record.diagnosticResult
      self.avgTemp = record.avgTemp
      self.maxTemp = record.maxTemp
      self.minTemp = record.minTemp
      self.maxVoltage = record.maxVoltage
      self.minVoltage = record.minVoltage
      self.minSoC = record.minSoC
      self.maxSoC = record.maxSoC
      self.batteryCellsJSON = record.batteryCellsJSON
    }
  }
}

// MARK: - SwiftDataStore

@available(iOS 17, *)
final class SwiftDataStore: DataStore {
  /// VersionedSchema内のBatteryRecord型への便利エイリアス
  private typealias SDBatteryRecord = CurrentBatterySchema.BatteryRecord

  private var modelContainer: ModelContainer
  private var modelContext: ModelContext

  init(iCloudEnabled: Bool) {
    let schema = Schema(versionedSchema: CurrentBatterySchema.self)
    let config: ModelConfiguration

    if iCloudEnabled {
      config = ModelConfiguration(
        schema: schema,
        isStoredInMemoryOnly: false,
        cloudKitDatabase: .private("iCloud.net.ryuya-dev.MochiLog")
      )
    } else {
      config = ModelConfiguration(
        schema: schema,
        isStoredInMemoryOnly: false,
        cloudKitDatabase: .none
      )
    }

    do {
      modelContainer = try ModelContainer(for: schema, configurations: [config])
    } catch {
      fatalError("SwiftData ModelContainer の作成に失敗: \(error)")
    }
    modelContext = modelContainer.mainContext
    modelContext.autosaveEnabled = false

    super.init(isICloudEnabled: iCloudEnabled)
    migrateLegacyCoreDataStoreIfNeeded()
    refreshRecords()
  }

  /// iOS 16 のストアを読み取り専用で開き、保存に成功するまで次回の起動で再試行する。
  func migrateLegacyCoreDataStoreIfNeeded(storeURL: URL? = nil, defaults: UserDefaults = .standard) {
    let key = "hasMigratedCoreDataToSwiftData_v1"
    guard !defaults.bool(forKey: key) else { return }
    let url = storeURL ?? CoreDataStore.coreDataStoreURL()
    do {
      // 保護データにアクセスできない起動時は、ファイルがないと誤認しない。
      do {
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return }
      } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
        defaults.set(true, forKey: key)
        return
      }

      let container = NSPersistentContainer(
        name: "MochiLogCoreData", managedObjectModel: CoreDataStore.createManagedObjectModel())
      let description = NSPersistentStoreDescription(url: url)
      description.shouldInferMappingModelAutomatically = true
      description.shouldMigrateStoreAutomatically = true
      description.isReadOnly = true
      description.shouldAddStoreAsynchronously = false
      container.persistentStoreDescriptions = [description]
      container.loadPersistentStores { _, error in
        if let error { print("[SwiftDataStore] 旧ストアの読み込みに失敗: \(error)") }
      }
      guard !container.persistentStoreCoordinator.persistentStores.isEmpty else { return }

      let request = NSFetchRequest<CDBatteryRecord>(entityName: "CDBatteryRecord")
      request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: true)]
      let records = try container.viewContext.fetch(request)
      var ids = Set(try modelContext.fetch(FetchDescriptor<SDBatteryRecord>()).compactMap(\.recordID))
      // 既存の SwiftData 側を優先し、旧ストア内で重複する ID も一度だけ挿入する。
      for record in records where ids.insert(record.recordID).inserted {
        modelContext.insert(SDBatteryRecord(from: record.toBatteryRecord()))
      }
      try modelContext.save()
      defaults.set(true, forKey: key)
    } catch {
      modelContext.rollback()
      print("[SwiftDataStore] 旧ストアからの移行に失敗: \(error)")
    }
  }

  /// インメモリ用（Preview / テスト）
  init(inMemory: Bool) {
    let schema = Schema(versionedSchema: CurrentBatterySchema.self)
    let config = ModelConfiguration(
      schema: schema,
      isStoredInMemoryOnly: true,
      cloudKitDatabase: .none
    )
    do {
      modelContainer = try ModelContainer(for: schema, configurations: [config])
    } catch {
      fatalError("SwiftData ModelContainer (inMemory) の作成に失敗: \(error)")
    }
    modelContext = modelContainer.mainContext
    modelContext.autosaveEnabled = false
    super.init(isICloudEnabled: false, persistsWidgetSnapshot: false)
  }

  /// アプリ再起動なしで CloudKit 同期設定（.private / .none）を切り替えて ModelContainer を再構成する
  @discardableResult
  override func reconfigure(iCloudEnabled: Bool) -> Bool {
    guard isICloudEnabled != iCloudEnabled else { return true }
    if modelContext.hasChanges {
      do {
        try modelContext.save()
      } catch {
        ICloudSyncManager.shared.handleSaveError(error)
        modelContext.rollback()
      }
    }
    let schema = Schema(versionedSchema: CurrentBatterySchema.self)
    let config = ModelConfiguration(
      schema: schema,
      isStoredInMemoryOnly: false,
      cloudKitDatabase: iCloudEnabled ? .private("iCloud.net.ryuya-dev.MochiLog") : .none
    )
    do {
      ICloudSyncManager.shared.resetForReconfigure(iCloudEnabled: iCloudEnabled)
      let newContainer = try ModelContainer(for: schema, configurations: [config])
      let newContext = newContainer.mainContext
      newContext.autosaveEnabled = false
      modelContainer = newContainer
      modelContext = newContext
      setICloudEnabledState(iCloudEnabled)
      resetCachedSnapshot()
      refreshRecords()
      return true
    } catch {
      print("[SwiftDataStore] ModelContainer の再構成に失敗: \(error)")
      return false
    }
  }

  // MARK: - CRUD

  override func insert(_ record: BatteryRecord) {
    if record.id.uuid.6 >> 4 == 5 {
      let target: UUID? = record.id
      let query = FetchDescriptor<SDBatteryRecord>(predicate: #Predicate { $0.recordID == target })
      if ((try? modelContext.fetchCount(query)) ?? 0) > 0 { return }
    }
    let sdRecord = SDBatteryRecord(from: record)
    modelContext.insert(sdRecord)
  }

  override func insertArchiveReplacement(_ record: BatteryRecord) {
    // 削除前の転送 ID が永続層に残っていても、同じ保存処理内の差し替えを許可する。
    modelContext.insert(SDBatteryRecord(from: record))
  }

  override func delete(_ record: BatteryRecord) {
    let targetID = record.id
    // recordID is Optional<UUID>, compare with Optional value
    let optionalTargetID: UUID? = targetID
    let descriptor = FetchDescriptor<SDBatteryRecord>(
      predicate: #Predicate { $0.recordID == optionalTargetID }
    )
    if let copies = try? modelContext.fetch(descriptor) {
      // One explicit user deletion applies to the complete logical transport
      // record, including cloud copies that were displayed as one row.
      for copy in record.id.uuid.6 >> 4 == 5 ? copies : Array(copies.prefix(1)) {
        modelContext.delete(copy)
      }
    }
  }

  override func deleteBatch(_ records: [BatteryRecord]) {
    guard records.count > 1 else {
      if let first = records.first { delete(first) }
      return
    }
    // 2件以上の削除は1回のフェッチで対象を特定し、N+1 クエリを回避する
    var v5IDs = Set<UUID>()
    var nonV5Counts: [UUID: Int] = [:]
    for record in records {
      if record.id.uuid.6 >> 4 == 5 {
        v5IDs.insert(record.id)
      } else {
        nonV5Counts[record.id, default: 0] += 1
      }
    }
    guard let all = try? modelContext.fetch(FetchDescriptor<SDBatteryRecord>()) else { return }
    for copy in all {
      guard let id = copy.recordID else { continue }
      if v5IDs.contains(id) {
        modelContext.delete(copy)
      } else if let remaining = nonV5Counts[id], remaining > 0 {
        modelContext.delete(copy)
        if remaining == 1 {
          nonV5Counts.removeValue(forKey: id)
        } else {
          nonV5Counts[id] = remaining - 1
        }
      }
    }
  }

  override func deleteAll() {
    let descriptor = FetchDescriptor<SDBatteryRecord>()
    guard let all = try? modelContext.fetch(descriptor) else { return }
    for record in all {
      modelContext.delete(record)
    }
    do {
      try modelContext.save()
    } catch {
      print("[SwiftDataStore] Save failed in deleteAll (conflict?): \(error)")
      ICloudSyncManager.shared.handleSaveError(error)
      modelContext.rollback()
    }
    refreshRecords()
  }

  override func deleteRecords(for deviceName: String) {
    let descriptor = FetchDescriptor<SDBatteryRecord>(
      predicate: #Predicate { $0.deviceName == deviceName }
    )
    guard let records = try? modelContext.fetch(descriptor) else { return }
    for record in records {
      modelContext.delete(record)
    }
    do {
      try modelContext.save()
    } catch {
      print("[SwiftDataStore] Save failed in deleteRecords (conflict?): \(error)")
      ICloudSyncManager.shared.handleSaveError(error)
      modelContext.rollback()
    }
    refreshRecords()
  }

  override func save() {
    do {
      try modelContext.save()
    } catch {
      print("[SwiftDataStore] Save failed (conflict?): \(error)")
      ICloudSyncManager.shared.handleSaveError(error)
      // コンフリクト等のエラーでcontextがdirtyな状態のままになり、以降の保存・同期が停止するのを防ぐためrollbackする
      modelContext.rollback()
    }
    refreshRecords()
  }

  override func saveChanges() throws {
    do {
      try modelContext.save()
      refreshRecords()
    } catch {
      ICloudSyncManager.shared.handleSaveError(error)
      modelContext.rollback()
      refreshRecords()
      throw error
    }
  }

  override func reassignPhysicalDeviceID(
    from oldID: UUID, to newID: UUID,
    matchingModelCode: String
  ) throws -> Int {
    let targetOldID: UUID? = oldID
    let targetModelCode: String? = matchingModelCode
    let descriptor = FetchDescriptor<SDBatteryRecord>(
      predicate: #Predicate {
        $0.physicalDeviceID == targetOldID && $0.deviceModelCode == targetModelCode
      }
    )
    let matches = try modelContext.fetch(descriptor)
    guard !matches.isEmpty else { return 0 }
    for record in matches { record.physicalDeviceID = newID }
    do { try modelContext.save() } catch {
      ICloudSyncManager.shared.handleSaveError(error)
      modelContext.rollback()
      refreshRecords()
      throw error
    }
    refreshRecords()
    return matches.count
  }

  override func fetchRecords(for deviceName: String, ascending: Bool = true) -> [BatteryRecord] {
    let descriptor = FetchDescriptor<SDBatteryRecord>(
      predicate: #Predicate { $0.deviceName == deviceName },
      sortBy: [SortDescriptor(\.logDate, order: ascending ? .forward : .reverse)]
    )
    let sdRecords = (try? modelContext.fetch(descriptor)) ?? []
    return sdRecords.map { $0.toBatteryRecord() }
  }

  override func applyDeviceProfile(
    _ profile: DeviceProfile, names: Set<String>, identifiers: Set<String>
  ) throws -> Int {
    let all = try modelContext.fetch(FetchDescriptor<SDBatteryRecord>())
    let matches = all.filter {
      names.contains($0.deviceName) || identifiers.contains($0.deviceModelCode ?? "")
    }
    guard !matches.isEmpty else { return 0 }
    for record in matches {
      record.deviceName = profile.name
      record.designCapacity = profile.capacity(for: record.productSku)
    }
    do {
      try modelContext.save()
    } catch {
      ICloudSyncManager.shared.handleSaveError(error)
      modelContext.rollback()
      refreshRecords()
      throw error
    }
    refreshRecords()
    return matches.count
  }

  override func repairRecord(
    id: UUID,
    firstUseDateIfMissing: Date?,
    correctedLogDate: Date?
  ) throws -> Bool {
    let targetID: UUID? = id
    let descriptor = FetchDescriptor<SDBatteryRecord>(
      predicate: #Predicate { $0.recordID == targetID }
    )
    let matches = try modelContext.fetch(descriptor)
    guard !matches.isEmpty else { return false }

    var didChange = false
    for copy in matches {
      if let firstUseDate = firstUseDateIfMissing, copy.firstUseDate == nil {
        copy.firstUseDate = firstUseDate
        didChange = true
      }
      if let correctedLogDate, abs(copy.logDate.timeIntervalSince(correctedLogDate)) >= 1.0 {
        copy.logDate = correctedLogDate
        didChange = true
      }
    }
    guard didChange else { return false }

    do {
      try modelContext.save()
    } catch {
      ICloudSyncManager.shared.handleSaveError(error)
      modelContext.rollback()
      refreshRecords()
      throw error
    }
    refreshRecords()
    return true
  }

  @discardableResult
  override func reconcileUnknownDevicesAndCapacities() -> Int {
    guard let sdRecords = try? modelContext.fetch(FetchDescriptor<SDBatteryRecord>()) else {
      return 0
    }
    var updatedCount = 0
    for record in sdRecords {
      var changed = false
      if record.deviceName == "Unknown",
        let code = record.deviceModelCode,
        let resolved = DeviceLibrary.getDeviceName(for: code)
      {
        record.deviceName = resolved
        changed = true
      }
      if record.designCapacity == 0 {
        var resolvedCapacity: Int?
        if let code = record.deviceModelCode,
          let resolvedName = DeviceLibrary.getDeviceName(for: code),
          let cap = DeviceLibrary.getCapacity(for: resolvedName),
          cap > 0
        {
          resolvedCapacity = cap
        } else if let cap = DeviceLibrary.getCapacity(for: record.deviceName), cap > 0 {
          resolvedCapacity = cap
        }
        if let cap = resolvedCapacity {
          record.designCapacity = cap
          if record.rawCapacity > 0 {
            let rawRatio = (Double(record.rawCapacity) / Double(cap)) * 100.0
            if rawRatio < 80.0 {
              record.diagnosticResult = L10n.string("diag_replace_recommended", table: "Records")
            } else if rawRatio < 90.0 {
              record.diagnosticResult = L10n.string("diag_slightly_degraded", table: "Records")
            } else {
              record.diagnosticResult = L10n.string("diag_normal", table: "Records")
            }
          }
          changed = true
        }
      }
      if changed { updatedCount += 1 }
    }
    guard updatedCount > 0 else { return 0 }
    do {
      try modelContext.save()
    } catch {
      ICloudSyncManager.shared.handleSaveError(error)
      modelContext.rollback()
      refreshRecords()
      return 0
    }
    refreshRecords()
    return updatedCount
  }

  override func refreshRecords() {
    let descriptor = FetchDescriptor<SDBatteryRecord>(
      sortBy: [SortDescriptor(\.logDate, order: .reverse)]
    )
    let sdRecords = (try? modelContext.fetch(descriptor)) ?? []
    // 呼び出し元の未保存変更がある場合は、マイグレーションや自動リフレッシュによる横取り保存・ロールバックを避ける
    let hadExternalUncommittedChanges = modelContext.hasChanges
    if !hadExternalUncommittedChanges {
      DeviceLibraryMigrations.repairIfNeeded(sdRecords, in: modelContext)
    }
    var didMutateInRefresh = false

    // 旧レコードで recordID が nil のものに明示的に UUID を補完する
    if !hadExternalUncommittedChanges {
      for record in sdRecords where record.recordID == nil {
        record.recordID = UUID()
        didMutateInRefresh = true
      }
    }

    // Repair only content-derived imported records with an authenticated origin.
    // Preserve IDs, dates, measurements and cloud objects across all replicas.
    var identityRepairEvents: [String] = []
    if !hadExternalUncommittedChanges, !ProcessInfo.processInfo.isiOSAppOnMac {
      let known = LogSourceIdentityStore.models()
      if !known.isEmpty {
        for record in sdRecords {
          guard let id = record.recordID,
            let model = LogSourceIdentity.shouldRepair(
              recordID: id, origin: record.physicalDeviceID,
              model: record.deviceModelCode, known: known),
            let name = DeviceLibrary.getDeviceName(for: model),
            let capacity = DeviceProfileStore.shared.capacityVariant(
              for: name,
              productSku: record.productSku)?.capacity ?? DeviceLibrary.getCapacity(for: name),
            capacity > 0
          else { continue }
          let previous = record.deviceModelCode ?? "unknown"
          record.deviceModelCode = model
          record.deviceName = name
          record.designCapacity = capacity
          let ratio = Double(record.rawCapacity) / Double(capacity) * 100
          record.diagnosticResult = L10n.string(
            ratio < 80
              ? "diag_replace_recommended" : ratio < 90 ? "diag_slightly_degraded" : "diag_normal",
            table: "Records")
          didMutateInRefresh = true
          identityRepairEvents.append(
            "Import identity repair: record=\(id.uuidString), source=\(record.physicalDeviceID!.uuidString), previousModel=\(previous), correctedModel=\(model); measured values and record ID unchanged"
          )
        }
      }
    }
    let redundant =
      (hadExternalUncommittedChanges || ProcessInfo.processInfo.isiOSAppOnMac)
      ? []
      : CloudSharedLogToken.redundantCopies(
        sdRecords, optionalID: { $0.recordID },
        origin: { $0.physicalDeviceID }, date: { $0.logDate }, createdAt: { $0.createdAt })
    let records: [BatteryRecord]
    if redundant.isEmpty {
      records = sdRecords.map { $0.toBatteryRecord() }
    } else {
      let redundantIDs = Set(redundant.map { ObjectIdentifier($0) })
      for copy in redundant { modelContext.delete(copy) }
      didMutateInRefresh = true
      records = sdRecords.filter { !redundantIDs.contains(ObjectIdentifier($0)) }.map {
        $0.toBatteryRecord()
      }
    }
    // The canonical keeper uses persisted createdAt, not local object IDs.
    // Two devices seeing copies in opposite orders can never delete different keepers.
    // refreshRecords() 自身が加えた変更がある場合のみ保存する
    if didMutateInRefresh {
      do {
        try modelContext.save()
      } catch {
        print("[SwiftDataStore] Save failed in refreshRecords (conflict?): \(error)")
        ICloudSyncManager.shared.handleSaveError(error)
        modelContext.rollback()
        updateCachedRecords(sdRecords.map { $0.toBatteryRecord() })
        return
      }
    }
    for event in identityRepairEvents { MacTransferManager.appendDebugEvent(event) }
    updateCachedRecords(records)
  }

  // MARK: - マイグレーション

  override func runMigrations() {
    // SwiftData用のマイグレーションをModelContext経由で実行
    SwiftDataMigrationRunner.runPendingMigrations(modelContext: modelContext) { [weak self] in
      self?.refreshRecords()
    }
  }
}
