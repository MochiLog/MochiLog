import CoreData
import Foundation

// MARK: - CoreData エンティティ（iOS 16 用）

/// CoreData の NSManagedObject サブクラス
/// プログラマティックにモデルを定義するため .xcdatamodeld は不要
final class CDBatteryRecord: NSManagedObject {
  @NSManaged var recordID: UUID
  @NSManaged var logDate: Date
  @NSManaged var deviceName: String
  @NSManaged var deviceModelCode: String?
  @NSManaged var osVersion: String?
  @NSManaged var productSku: String?
  @NSManaged var physicalDeviceID: UUID?
  @NSManaged var storage: String?
  @NSManaged var ram: String?
  @NSManaged var manufactureDate: String?
  @NSManaged var firstUseDate: Date?
  @NSManaged var cycleCount: Int64
  @NSManaged var designCapacity: Int64
  @NSManaged var nominalCapacity: Int64
  @NSManaged var rawCapacity: Int64
  @NSManaged var lowRateCapacity: NSNumber?
  @NSManaged var deflator: NSNumber?
  @NSManaged var settingsDisplayPercent: NSNumber?
  @NSManaged var diagnosticResult: String?
  @NSManaged var avgTemp: NSNumber?
  @NSManaged var maxTemp: NSNumber?
  @NSManaged var minTemp: NSNumber?
  @NSManaged var maxVoltage: NSNumber?
  @NSManaged var minVoltage: NSNumber?
  @NSManaged var minSoC: NSNumber?
  @NSManaged var maxSoC: NSNumber?
  @NSManaged var batteryCellsJSON: String?
  @NSManaged var createdAt: Date

  /// BatteryRecord から CDBatteryRecord を生成
  static func from(_ record: BatteryRecord, context: NSManagedObjectContext) -> CDBatteryRecord {
    let entity = NSEntityDescription.entity(forEntityName: "CDBatteryRecord", in: context)!
    let cd = CDBatteryRecord(entity: entity, insertInto: context)
    cd.recordID = record.id
    cd.logDate = record.logDate
    cd.deviceName = record.deviceName
    cd.deviceModelCode = record.deviceModelCode
    cd.osVersion = record.osVersion
    cd.productSku = record.productSku
    cd.physicalDeviceID = record.physicalDeviceID
    cd.storage = record.storage
    cd.ram = record.ram
    cd.manufactureDate = record.manufactureDate
    cd.firstUseDate = record.firstUseDate
    cd.cycleCount = Int64(record.cycleCount)
    cd.designCapacity = Int64(record.designCapacity)
    cd.nominalCapacity = Int64(record.nominalCapacity)
    cd.rawCapacity = Int64(record.rawCapacity)
    cd.lowRateCapacity = record.lowRateCapacity.map { NSNumber(value: $0) }
    cd.deflator = record.deflator.map { NSNumber(value: $0) }
    cd.settingsDisplayPercent = record.settingsDisplayPercent.map { NSNumber(value: $0) }
    cd.diagnosticResult = record.diagnosticResult
    cd.avgTemp = record.avgTemp.map { NSNumber(value: $0) }
    cd.maxTemp = record.maxTemp.map { NSNumber(value: $0) }
    cd.minTemp = record.minTemp.map { NSNumber(value: $0) }
    cd.maxVoltage = record.maxVoltage.map { NSNumber(value: $0) }
    cd.minVoltage = record.minVoltage.map { NSNumber(value: $0) }
    cd.minSoC = record.minSoC.map { NSNumber(value: $0) }
    cd.maxSoC = record.maxSoC.map { NSNumber(value: $0) }
    cd.batteryCellsJSON = record.batteryCellsJSON
    cd.createdAt = record.createdAt
    return cd
  }

  /// CDBatteryRecord → BatteryRecord 変換
  func toBatteryRecord() -> BatteryRecord {
    BatteryRecord(
      id: recordID,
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
      cycleCount: Int(cycleCount),
      designCapacity: Int(designCapacity),
      nominalCapacity: Int(nominalCapacity),
      rawCapacity: Int(rawCapacity),
      lowRateCapacity: lowRateCapacity?.intValue,
      deflator: deflator?.doubleValue,
      settingsDisplayPercent: settingsDisplayPercent?.intValue,
      diagnosticResult: diagnosticResult,
      avgTemp: avgTemp?.doubleValue,
      maxTemp: maxTemp?.doubleValue,
      minTemp: minTemp?.doubleValue,
      maxVoltage: maxVoltage?.doubleValue,
      minVoltage: minVoltage?.doubleValue,
      minSoC: minSoC?.intValue,
      maxSoC: maxSoC?.intValue,
      batteryCells: BatteryCellMeasurement.decodeJSON(batteryCellsJSON),
      createdAt: createdAt
    )
  }
}

// MARK: - CoreDataStore（iOS 16 用）

final class CoreDataStore: DataStore {
  private let persistentContainer: NSPersistentContainer
  private var viewContext: NSManagedObjectContext {
    persistentContainer.viewContext
  }

  init(storeURL: URL? = nil) {
    // プログラマティックに CoreData モデルを構築
    let model = CoreDataStore.createManagedObjectModel()
    persistentContainer = NSPersistentContainer(name: "MochiLogCoreData", managedObjectModel: model)

    // SQLite ファイルを明示的に指定（SwiftData とは別ファイル）
    let description = NSPersistentStoreDescription(url: storeURL ?? CoreDataStore.coreDataStoreURL())
    description.shouldInferMappingModelAutomatically = true
    description.shouldMigrateStoreAutomatically = true
    persistentContainer.persistentStoreDescriptions = [description]

    // CoreDataStore（iOS 16）はローカル専用のため CloudKit 同期は常に無効
    super.init(isICloudEnabled: false)

    persistentContainer.loadPersistentStores { _, error in
      if let error = error {
        print("[CoreDataStore] Failed to load persistent store: \(error)")
      }
    }
    persistentContainer.viewContext.automaticallyMergesChangesFromParent = true
    persistentContainer.viewContext.mergePolicy = NSMergePolicy.error

    refreshRecords()
  }

  // MARK: - モデル定義

  /// CoreData エンティティを動的に構築
  static func createManagedObjectModel() -> NSManagedObjectModel {
    let model = NSManagedObjectModel()

    let entity = NSEntityDescription()
    entity.name = "CDBatteryRecord"
    entity.managedObjectClassName = NSStringFromClass(CDBatteryRecord.self)

    var attributes: [NSAttributeDescription] = []

    func attr(
      _ name: String, _ type: NSAttributeType, optional: Bool = false, defaultValue: Any? = nil
    ) -> NSAttributeDescription {
      let a = NSAttributeDescription()
      a.name = name
      a.attributeType = type
      a.isOptional = optional
      if let dv = defaultValue { a.defaultValue = dv }
      return a
    }

    attributes.append(attr("recordID", .UUIDAttributeType))
    attributes.append(attr("logDate", .dateAttributeType))
    attributes.append(attr("deviceName", .stringAttributeType, defaultValue: "Unknown"))
    attributes.append(attr("deviceModelCode", .stringAttributeType, optional: true))
    attributes.append(attr("osVersion", .stringAttributeType, optional: true))
    attributes.append(attr("productSku", .stringAttributeType, optional: true))
    attributes.append(attr("physicalDeviceID", .UUIDAttributeType, optional: true))
    attributes.append(attr("storage", .stringAttributeType, optional: true))
    attributes.append(attr("ram", .stringAttributeType, optional: true))
    attributes.append(attr("manufactureDate", .stringAttributeType, optional: true))
    attributes.append(attr("firstUseDate", .dateAttributeType, optional: true))
    attributes.append(attr("cycleCount", .integer64AttributeType, defaultValue: Int64(0)))
    attributes.append(attr("designCapacity", .integer64AttributeType, defaultValue: Int64(0)))
    attributes.append(attr("nominalCapacity", .integer64AttributeType, defaultValue: Int64(0)))
    attributes.append(attr("rawCapacity", .integer64AttributeType, defaultValue: Int64(0)))
    attributes.append(attr("lowRateCapacity", .integer64AttributeType, optional: true))
    attributes.append(attr("deflator", .doubleAttributeType, optional: true))
    attributes.append(attr("settingsDisplayPercent", .integer64AttributeType, optional: true))
    attributes.append(attr("diagnosticResult", .stringAttributeType, optional: true))
    attributes.append(attr("avgTemp", .doubleAttributeType, optional: true))
    attributes.append(attr("maxTemp", .doubleAttributeType, optional: true))
    attributes.append(attr("minTemp", .doubleAttributeType, optional: true))
    attributes.append(attr("maxVoltage", .doubleAttributeType, optional: true))
    attributes.append(attr("minVoltage", .doubleAttributeType, optional: true))
    attributes.append(attr("minSoC", .integer64AttributeType, optional: true))
    attributes.append(attr("maxSoC", .integer64AttributeType, optional: true))
    attributes.append(attr("batteryCellsJSON", .stringAttributeType, optional: true))
    attributes.append(attr("createdAt", .dateAttributeType))

    entity.properties = attributes
    model.entities = [entity]
    return model
  }

  /// CoreData SQLite ファイルの URL（SwiftData とは別ファイル）
  static func coreDataStoreURL() -> URL {
    let appSupport = FileManager.default.urls(
      for: .applicationSupportDirectory, in: .userDomainMask
    ).first!
    try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
    return appSupport.appendingPathComponent("MochiLogCoreData.sqlite")
  }

  // MARK: - CRUD

  override func insert(_ record: BatteryRecord) {
    _ = CDBatteryRecord.from(record, context: viewContext)
  }

  override func insertArchiveReplacement(_ record: BatteryRecord) {
    // 同じ保存内で同一の転送 ID を再度差し替える場合は、最後の内容だけを残す。
    if record.id.uuid.6 >> 4 == 5 {
      for case let pending as CDBatteryRecord in viewContext.insertedObjects
      where pending.recordID == record.id {
        viewContext.delete(pending)
      }
    }
    insert(record)
  }

  override func delete(_ record: BatteryRecord) {
    let request = NSFetchRequest<CDBatteryRecord>(entityName: "CDBatteryRecord")
    request.predicate = NSPredicate(format: "recordID == %@", record.id as CVarArg)
    // UUIDv5 は複数のコピーを含めて一件のため、差し替え時にも旧行を残さない。
    if record.id.uuid.6 >> 4 != 5 { request.fetchLimit = 1 }
    guard let results = try? viewContext.fetch(request) else { return }
    for record in results { viewContext.delete(record) }
  }

  override func deleteBatch(_ records: [BatteryRecord]) {
    guard records.count > 1 else {
      if let first = records.first { delete(first) }
      return
    }
    var remainingByID: [UUID: Int] = [:]
    for record in records {
      remainingByID[record.id, default: 0] += 1
    }
    let request = NSFetchRequest<CDBatteryRecord>(entityName: "CDBatteryRecord")
    request.predicate = NSPredicate(format: "recordID IN %@", Array(remainingByID.keys))
    guard let results = try? viewContext.fetch(request) else { return }
    for cdRecord in results {
      let id = cdRecord.recordID
      guard let remaining = remainingByID[id], remaining > 0 else {
        continue
      }
      viewContext.delete(cdRecord)
      if remaining == 1 {
        remainingByID.removeValue(forKey: id)
      } else {
        remainingByID[id] = remaining - 1
      }
    }
  }

  override func deleteAll() {
    let request = NSFetchRequest<CDBatteryRecord>(entityName: "CDBatteryRecord")
    guard let all = try? viewContext.fetch(request) else { return }
    for record in all {
      viewContext.delete(record)
    }
    do {
      try viewContext.save()
    } catch {
      print("[CoreDataStore] Save failed in deleteAll: \(error)")
      ICloudSyncManager.shared.handleSaveError(error)
      viewContext.rollback()
    }
    refreshRecords()
  }

  override func deleteRecords(for deviceName: String) {
    let request = NSFetchRequest<CDBatteryRecord>(entityName: "CDBatteryRecord")
    request.predicate = NSPredicate(format: "deviceName == %@", deviceName)
    guard let records = try? viewContext.fetch(request) else { return }
    for record in records {
      viewContext.delete(record)
    }
    do {
      try viewContext.save()
    } catch {
      print("[CoreDataStore] Save failed in deleteRecords: \(error)")
      ICloudSyncManager.shared.handleSaveError(error)
      viewContext.rollback()
    }
    refreshRecords()
  }

  override func save() {
    do {
      try viewContext.save()
    } catch {
      print("[CoreDataStore] Save failed (conflict?): \(error)")
      ICloudSyncManager.shared.handleSaveError(error)
      viewContext.rollback()
    }
    refreshRecords()
  }

  override func saveChanges() throws {
    do {
      try viewContext.save()
      refreshRecords()
    } catch {
      ICloudSyncManager.shared.handleSaveError(error)
      viewContext.rollback()
      refreshRecords()
      throw error
    }
  }

  override func reassignPhysicalDeviceID(
    from oldID: UUID, to newID: UUID, matchingModelCode: String
  ) throws -> Int {
    let request = NSFetchRequest<CDBatteryRecord>(entityName: "CDBatteryRecord")
    request.predicate = NSPredicate(
      format: "physicalDeviceID == %@ AND deviceModelCode == %@", oldID as CVarArg, matchingModelCode)
    let matches = try viewContext.fetch(request)
    guard !matches.isEmpty else { return 0 }
    for record in matches { record.physicalDeviceID = newID }
    try saveChanges()
    return matches.count
  }

  override func fetchRecords(for deviceName: String, ascending: Bool = true) -> [BatteryRecord] {
    let request = NSFetchRequest<CDBatteryRecord>(entityName: "CDBatteryRecord")
    request.predicate = NSPredicate(format: "deviceName == %@", deviceName)
    request.sortDescriptors = [NSSortDescriptor(key: "logDate", ascending: ascending)]
    let cdRecords = (try? viewContext.fetch(request)) ?? []
    return cdRecords.map { $0.toBatteryRecord() }
  }

  override func applyDeviceProfile(
    _ profile: DeviceProfile, names: Set<String>, identifiers: Set<String>
  ) throws -> Int {
    let request = NSFetchRequest<CDBatteryRecord>(entityName: "CDBatteryRecord")
    request.predicate = NSPredicate(
      format: "deviceName IN %@ OR deviceModelCode IN %@", names, identifiers)
    let matches = try viewContext.fetch(request)
    guard !matches.isEmpty else { return 0 }
    for record in matches {
      record.deviceName = profile.name
      record.designCapacity = Int64(profile.capacity(for: record.productSku))
    }
    do {
      try viewContext.save()
    } catch {
      ICloudSyncManager.shared.handleSaveError(error)
      viewContext.rollback()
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
    let request = NSFetchRequest<CDBatteryRecord>(entityName: "CDBatteryRecord")
    request.predicate = NSPredicate(format: "recordID == %@", id as CVarArg)
    let matches = try viewContext.fetch(request)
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
      try viewContext.save()
    } catch {
      ICloudSyncManager.shared.handleSaveError(error)
      viewContext.rollback()
      refreshRecords()
      throw error
    }
    refreshRecords()
    return true
  }

  @discardableResult
  override func reconcileUnknownDevicesAndCapacities() -> Int {
    let request = NSFetchRequest<CDBatteryRecord>(entityName: "CDBatteryRecord")
    guard let cdRecords = try? viewContext.fetch(request) else { return 0 }
    var updatedCount = 0
    for record in cdRecords {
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
          record.designCapacity = Int64(cap)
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
      try viewContext.save()
    } catch {
      ICloudSyncManager.shared.handleSaveError(error)
      viewContext.rollback()
      refreshRecords()
      return 0
    }
    refreshRecords()
    return updatedCount
  }

  override func refreshRecords() {
    let request = NSFetchRequest<CDBatteryRecord>(entityName: "CDBatteryRecord")
    request.sortDescriptors = [NSSortDescriptor(key: "logDate", ascending: false)]
    let cdRecords = (try? viewContext.fetch(request)) ?? []
    if !viewContext.hasChanges {
      DeviceLibraryMigrations.repairIfNeeded(cdRecords, in: viewContext)
    }
    let records = cdRecords.map { $0.toBatteryRecord() }
    updateCachedRecords(records)
  }

  // MARK: - マイグレーション

  override func runMigrations() {
    CoreDataMigrationRunner.runPendingMigrations(viewContext: viewContext) { [weak self] in
      DispatchQueue.main.async {
        self?.refreshRecords()
      }
    }
  }
}
