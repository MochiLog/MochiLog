import Foundation

/// PC保管庫からの再送や手動再取り込みで渡された原本ログの解析結果を使って、
/// 既存レコードの欠損値（iOS 27以降の初使用日 / DOFU）を補完し、
/// 過去分キャッシュが誤った最新日付で保存されていた既存レコードを自動修復・クリーンアップするサービス
enum LogReimportRepair {
  /// 修復処理の結果
  enum Outcome {
    /// 欠落していた初使用日（DOFU）を既存レコードへ補完した
    case repairedFirstUseDate(BatteryRecord)
    /// 誤った最新日付に保存されていた過去キャッシュ記録を削除し、本来の日付の既存記録を維持した
    case removedStaleDuplicate(deletedRecordID: UUID, keptOriginal: BatteryRecord)
    /// 誤った最新日付に保存されていた過去キャッシュ記録を、欠測していた本来の測定日へ修正した
    case relocatedStaleRecord(BatteryRecord)
    /// 対象となる既存記録はすでに最新・正常な状態のため変更不要
    case alreadyUpToDate(BatteryRecord)
    /// 修復対象の既存記録は見つからなかった（通常の新規取り込みへ進む）
    case noMatch
  }

  /// 原本ログの解析結果と既存ストアを照合し、可能な修復を実行する
  static func attemptRepair(
    parseResult: LogParser.ParseResult,
    transportRecordID: UUID?,
    deviceName: String?,
    physicalDeviceID: UUID?,
    in store: DataStore,
    calendar: Calendar = .current
  ) throws -> Outcome {
    guard parseResult.failureDescription == nil,
      let resolvedLogDate = parseResult.logDate,
      let cycleCount = parseResult.cycleCount,
      let nominalCapacity = parseResult.nominalCapacity,
      let rawCapacity = parseResult.rawCapacity
    else {
      return .noMatch
    }

    let existingRecords = store.recordsDescending

    // 過去分キャッシュ再送ログ（Stale）の原本が再取り込みされた場合
    if parseResult.isStaleCachedMeasurement {
      return try repairStaleLog(
        parseResult: parseResult,
        resolvedLogDate: resolvedLogDate,
        cycleCount: cycleCount,
        nominalCapacity: nominalCapacity,
        rawCapacity: rawCapacity,
        transportRecordID: transportRecordID,
        deviceName: deviceName,
        physicalDeviceID: physicalDeviceID,
        existingRecords: existingRecords,
        in: store,
        calendar: calendar
      )
    }

    // 正常ログの原本が再取り込みされた場合: 既存レコードの欠落した初使用日（DOFU）を補完する
    let target = findFreshTargetRecord(
      resolvedLogDate: resolvedLogDate,
      cycleCount: cycleCount,
      nominalCapacity: nominalCapacity,
      rawCapacity: rawCapacity,
      transportRecordID: transportRecordID,
      deviceName: deviceName,
      physicalDeviceID: physicalDeviceID,
      in: existingRecords,
      calendar: calendar
    )
    guard let existing = target else { return .noMatch }

    if existing.firstUseDate == nil, let firstUseDate = parseResult.firstUseDate {
      let repaired = try store.repairRecord(
        id: existing.id,
        firstUseDateIfMissing: firstUseDate,
        correctedLogDate: nil
      )
      if repaired {
        let updated =
          store.recordsDescending.first(where: { $0.id == existing.id }) ?? existing
        return .repairedFirstUseDate(updated)
      }
    }

    return .alreadyUpToDate(existing)
  }

  // MARK: - 内部ヘルパー

  /// 過去分キャッシュ再送ログから誤って最新日付で保存されていた既存レコードを特定して修復・削除する
  private static func repairStaleLog(
    parseResult: LogParser.ParseResult,
    resolvedLogDate: Date,
    cycleCount: Int,
    nominalCapacity: Int,
    rawCapacity: Int,
    transportRecordID: UUID?,
    deviceName: String?,
    physicalDeviceID: UUID?,
    existingRecords: [BatteryRecord],
    in store: DataStore,
    calendar: Calendar
  ) throws -> Outcome {
    // 1. 誤った最新日付（headerLogDate）側に保存された既存レコードを特定する
    var staleExisting: BatteryRecord?
    if let transportRecordID,
      let byID = existingRecords.first(where: { $0.id == transportRecordID })
    {
      staleExisting = byID
    } else if let headerDate = parseResult.headerLogDate,
      !calendar.isDate(headerDate, inSameDayAs: resolvedLogDate)
    {
      staleExisting = existingRecords.first { record in
        matchesDevice(record, deviceName: deviceName, physicalDeviceID: physicalDeviceID)
          && calendar.isDate(record.logDate, inSameDayAs: headerDate)
          && matchesCoreMeasurements(
            record, cycleCount: cycleCount,
            nominalCapacity: nominalCapacity, rawCapacity: rawCapacity)
      }
    }

    guard let staleRecord = staleExisting else {
      return .noMatch
    }

    // すでに本来の日付（resolvedLogDate）に配置済みなら修復不要
    if calendar.isDate(staleRecord.logDate, inSameDayAs: resolvedLogDate) {
      if staleRecord.firstUseDate == nil, let firstUseDate = parseResult.firstUseDate {
        if try store.repairRecord(
          id: staleRecord.id, firstUseDateIfMissing: firstUseDate, correctedLogDate: nil)
        {
          let updated =
            store.recordsDescending.first(where: { $0.id == staleRecord.id }) ?? staleRecord
          return .repairedFirstUseDate(updated)
        }
      }
      return .alreadyUpToDate(staleRecord)
    }

    // 誤日付レコードの端末情報を使って、本来の日付（resolvedLogDate）に既存の正常レコードがあるか確認する
    let effectivePhysicalID = staleRecord.physicalDeviceID ?? physicalDeviceID
    let effectiveDeviceName = deviceName ?? staleRecord.deviceName
    let originalDayRecord = existingRecords.first { record in
      record.id != staleRecord.id
        && matchesDevice(
          record, deviceName: effectiveDeviceName, physicalDeviceID: effectivePhysicalID)
        && calendar.isDate(record.logDate, inSameDayAs: resolvedLogDate)
    }

    if let original = originalDayRecord {
      // 本来の日付の記録がすでに存在するため、誤って最新日付に登録されたキャッシュ記録を削除する
      store.delete(staleRecord)
      try store.saveChanges()
      if original.firstUseDate == nil, let firstUseDate = parseResult.firstUseDate {
        _ = try? store.repairRecord(
          id: original.id, firstUseDateIfMissing: firstUseDate, correctedLogDate: nil)
      }
      let kept = store.recordsDescending.first(where: { $0.id == original.id }) ?? original
      return .removedStaleDuplicate(deletedRecordID: staleRecord.id, keptOriginal: kept)
    }

    // 本来の日付が欠測していたため、誤った最新日付を本来の測定日へ修正する
    let didRepair = try store.repairRecord(
      id: staleRecord.id,
      firstUseDateIfMissing: parseResult.firstUseDate,
      correctedLogDate: resolvedLogDate
    )
    if didRepair {
      let updated =
        store.recordsDescending.first(where: { $0.id == staleRecord.id }) ?? staleRecord
      return .relocatedStaleRecord(updated)
    }
    return .alreadyUpToDate(staleRecord)
  }

  /// 正常ログの再取り込み対象となる既存レコードを特定する
  private static func findFreshTargetRecord(
    resolvedLogDate: Date,
    cycleCount: Int,
    nominalCapacity: Int,
    rawCapacity: Int,
    transportRecordID: UUID?,
    deviceName: String?,
    physicalDeviceID: UUID?,
    in existingRecords: [BatteryRecord],
    calendar: Calendar
  ) -> BatteryRecord? {
    if let transportRecordID,
      let byID = existingRecords.first(where: { $0.id == transportRecordID })
    {
      return byID
    }
    guard deviceName != nil || physicalDeviceID != nil else { return nil }
    return existingRecords.first { record in
      matchesDevice(record, deviceName: deviceName, physicalDeviceID: physicalDeviceID)
        && calendar.isDate(record.logDate, inSameDayAs: resolvedLogDate)
        && matchesCoreMeasurements(
          record, cycleCount: cycleCount,
          nominalCapacity: nominalCapacity, rawCapacity: rawCapacity)
    }
  }

  /// 既存レコードが対象端末に一致するか判定する
  private static func matchesDevice(
    _ record: BatteryRecord,
    deviceName: String?,
    physicalDeviceID: UUID?
  ) -> Bool {
    if let physicalDeviceID {
      if let existingID = record.physicalDeviceID {
        return existingID == physicalDeviceID
      }
      // 個体IDがない旧記録は機種名で照合する
      if let deviceName {
        return record.deviceName == deviceName
      }
      return false
    }
    if let deviceName {
      return record.deviceName == deviceName
    }
    return false
  }

  /// コア測定値が一致するか判定する
  private static func matchesCoreMeasurements(
    _ record: BatteryRecord,
    cycleCount: Int,
    nominalCapacity: Int,
    rawCapacity: Int
  ) -> Bool {
    record.cycleCount == cycleCount
      && record.nominalCapacity == nominalCapacity
      && record.rawCapacity == rawCapacity
  }
}
