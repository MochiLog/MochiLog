import Foundation

@MainActor
enum RawLogArchiveReanalyzer {
  static let currentRepairVersion = 1
  private static var running = false

  struct Report {
    var completed = 0
    var repaired = 0
    var failed = 0
  }

  #if canImport(UIKit)
    static func runIfNeeded(in dataStore: DataStore) async {
      guard AppSettings.shared.lastCompletedRawArchiveRepairVersion < currentRepairVersion,
        !running
      else { return }
      do {
        let report = try await run(in: dataStore)
        if report.failed == 0 {
          AppSettings.shared.lastCompletedRawArchiveRepairVersion = currentRepairVersion
        }
      } catch is CancellationError {
        return
      } catch {
        RawLogArchiveStore.shared.reportFailure()
      }
    }

    static func run(
      in dataStore: DataStore, ids: Set<String>? = nil,
      progress: (Int, Int) -> Void = { _, _ in }
    ) async throws -> Report {
      guard !running else { throw CocoaError(.fileWriteUnknown) }
      running = true
      defer { running = false }
      let store = RawLogArchiveStore.shared
      let all = try store.engine().entries.filter { ids?.contains($0.id) ?? true }
      let buckets = Dictionary(grouping: all, by: \.bucketKey)
      var report = Report()
      progress(0, all.count)
      for key in buckets.keys.sorted() {
        try Task.checkCancellation()
        let bucket = buckets[key]!
        let selected = Set(bucket.map(\.id))
        let capacities = Dictionary(
          uniqueKeysWithValues: bucket.compactMap { entry -> (String, Int)? in
            guard let capacity = DeviceLibrary.getCapacity(for: entry.deviceName) else {
              return nil
            }
            return (entry.id, capacity)
          })
        let parsed = try await store.perform { engine in
          var results: [(RawLogArchiveEntry, LogParser.ParseResult)] = []
          try engine.forEachEntryByBucket(ids: selected, shouldCancel: { Task.isCancelled }) {
            entry, bytes in
            let text = try LogTextReader.decode(bytes)
            let result = LogParser.parse(text: text, enableValidation: false, saveErrorLog: false) {
              _, _ in
              capacities[entry.id]
            }
            results.append((entry, result))
          }
          return results
        }
        let protection = RawArchiveBackgroundTask()
        defer { protection.end() }
        for (entry, result) in parsed {
          try Task.checkCancellation()
          if protection.expired { throw CancellationError() }
          if result.failureDescription != nil || result.logDate == nil || result.cycleCount == nil
            || result.nominalCapacity == nil || result.rawCapacity == nil
          {
            report.failed += 1
          } else if try repair(entry, result: result, in: dataStore) {
            report.repaired += 1
          }
          report.completed += 1
          progress(report.completed, all.count)
          await Task.yield()
        }
        if protection.expired { throw CancellationError() }
        try dataStore.saveChanges()
      }
      try Task.checkCancellation()
      return report
    }
  #endif

  /// 記録 ID が残っていればそれを優先し、削除された ID を別の記録に付け替えない。
  static func repair(
    _ entry: RawLogArchiveEntry, result: LogParser.ParseResult,
    in dataStore: DataStore
  ) throws -> Bool {
    guard result.failureDescription == nil, let date = result.logDate,
      let cycle = result.cycleCount, let nominal = result.nominalCapacity,
      let raw = result.rawCapacity
    else { return false }
    let candidates = dataStore.recordsDescending.filter { record in
      guard record.deviceName == entry.deviceName,
        entry.physicalDeviceID == nil || record.physicalDeviceID == entry.physicalDeviceID
          || (record.physicalDeviceID == nil && record.id == entry.recordID),
        entry.deviceModelCode == nil || record.deviceModelCode == nil
          || record.deviceModelCode == entry.deviceModelCode
      else { return false }
      if let id = entry.recordID { return record.id == id }
      return Calendar.current.isDate(record.logDate, inSameDayAs: entry.logDate)
        && record.cycleCount == cycle && record.nominalCapacity == nominal
        && record.rawCapacity == raw
    }
    guard candidates.count == 1, let old = candidates.first else { return false }
    let matching =
      old.cycleCount == cycle && old.nominalCapacity == nominal && old.rawCapacity == raw
    let newCells = old.batteryCells.isEmpty && result.batteryCells.count >= 2
    // 単に同日だったため重複扱いされた異なる測定値は混ぜない。
    guard
      matching || newCells
        || (result.hasAuxiliaryMetrics && old.avgTemp == nil
          && old.maxTemp == nil && old.minTemp == nil && old.maxVoltage == nil
          && old.minVoltage == nil
          && old.minSoC == nil && old.maxSoC == nil && cycle - old.cycleCount >= 5)
    else { return false }
    let outcome = try LogReimportRepair.attemptRepair(
      parseResult: result,
      transportRecordID: old.id, deviceName: entry.deviceName,
      physicalDeviceID: old.physicalDeviceID,
      in: dataStore, archiveTargetID: old.id)
    let record: BatteryRecord
    var removed = false
    var changed = false
    switch outcome {
    case .removedBrokenRecordForReimport:
      record = old
      removed = true
    case .repairedFirstUseDate(let updated), .relocatedStaleRecord(let updated),
      .removedStaleDuplicate(_, let updated):
      record = updated
      changed = true
    case .alreadyUpToDate(let existing):
      record = existing
    case .noMatch:
      return false
    }

    let replaceCore = removed || (record.batteryCells.isEmpty && result.batteryCells.count >= 2)
    let lowRate =
      (record.lowRateCapacity ?? 0) > 0
      ? record.lowRateCapacity
      : (result.lowRateCapacity ?? 0) > 0 ? result.lowRateCapacity : record.lowRateCapacity
    let updated = BatteryRecord(
      id: record.id, logDate: removed ? date : record.logDate,
      deviceName: record.deviceName,
      deviceModelCode: record.deviceModelCode ?? entry.deviceModelCode,
      osVersion: record.osVersion ?? result.osVersion,
      productSku: record.productSku ?? result.productSku,
      physicalDeviceID: record.physicalDeviceID, storage: record.storage ?? result.storage,
      ram: record.ram ?? result.ram, manufactureDate: record.manufactureDate,
      firstUseDate: record.firstUseDate ?? result.firstUseDate,
      cycleCount: replaceCore ? cycle : record.cycleCount,
      designCapacity: record.designCapacity > 0
        ? record.designCapacity : result.designCapacity ?? 0,
      nominalCapacity: replaceCore ? nominal : record.nominalCapacity,
      rawCapacity: replaceCore ? raw : record.rawCapacity,
      lowRateCapacity: replaceCore ? result.lowRateCapacity ?? lowRate : lowRate,
      deflator: replaceCore
        ? result.deflator ?? record.deflator : record.deflator ?? result.deflator,
      settingsDisplayPercent: replaceCore
        ? result.settingsDisplayPercent ?? record.settingsDisplayPercent
        : record.settingsDisplayPercent ?? result.settingsDisplayPercent,
      diagnosticResult: replaceCore
        ? result.diagnosticResult ?? record.diagnosticResult : record.diagnosticResult,
      avgTemp: record.avgTemp ?? result.avgTemp, maxTemp: record.maxTemp ?? result.maxTemp,
      minTemp: record.minTemp ?? result.minTemp, maxVoltage: record.maxVoltage ?? result.maxVoltage,
      minVoltage: record.minVoltage ?? result.minVoltage,
      minSoC: record.minSoC ?? result.dailyMinSoC,
      maxSoC: record.maxSoC ?? result.dailyMaxSoC,
      batteryCells: replaceCore ? result.batteryCells : record.batteryCells,
      createdAt: record.createdAt)
    guard replaceCore || ExactRecordPayload(updated) != ExactRecordPayload(record) else {
      return changed
    }
    if !removed { dataStore.deleteBatch([record]) }
    dataStore.insertArchiveReplacement(updated)
    try dataStore.saveChanges()
    return true
  }
}
