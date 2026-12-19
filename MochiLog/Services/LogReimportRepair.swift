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
    /// 同日の補助測定値欠落・破損記録を削除した（呼び出し元で正常な実測記録を新規保存する）
    case removedBrokenRecordForReimport(deletedIDs: [UUID])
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
    calendar: Calendar = .current, archiveTargetID: UUID? = nil
  ) throws -> Outcome {
    guard parseResult.failureDescription == nil,
      let resolvedLogDate = parseResult.logDate,
      let cycleCount = parseResult.cycleCount,
      let nominalCapacity = parseResult.nominalCapacity,
      let rawCapacity = parseResult.rawCapacity
    else {
      return .noMatch
    }

    // 保管ログの場合は特定済みの記録だけを対象にし、同日・同機種の別記録を巻き込まない。
    var existingRecords = store.recordsDescending
    if let archiveTargetID {
      existingRecords = existingRecords.filter { record in
        if record.id == archiveTargetID { return true }
        return parseResult.isStaleCachedMeasurement
          && record.physicalDeviceID == physicalDeviceID && record.deviceName == deviceName
          && calendar.isDate(record.logDate, inSameDayAs: resolvedLogDate)
          && matchesCoreMeasurements(record, cycleCount: cycleCount, nominalCapacity: nominalCapacity,
            rawCapacity: rawCapacity)
      }
    }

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

    // 旧版の片セル記録と補助値欠落の異常記録は、通常の保存経路で差し替える。
    let isMultiCell = parseResult.batteryCells.count >= 2
    if isMultiCell || parseResult.hasAuxiliaryMetrics {
      // 同名端末が複数ある場合は、機種名だけで別個体の片セル記録を削除しない。
      let ambiguousModel = isMultiCell && deviceName != nil
        && Set(existingRecords.compactMap { $0.deviceName == deviceName ? $0.physicalDeviceID : nil })
          .count > 1
      let brokenSameDay = existingRecords.filter { existing in
        guard existing.batteryCells.isEmpty else { return false }
        let sameTransport = existing.id == transportRecordID
        let sameDeviceDay =
          matchesDevice(existing, deviceName: deviceName, physicalDeviceID: physicalDeviceID)
          && calendar.isDate(existing.logDate, inSameDayAs: resolvedLogDate)
        guard sameTransport || sameDeviceDay else { return false }
        if isMultiCell {
          if ambiguousModel && !sameTransport && (physicalDeviceID == nil || existing.physicalDeviceID == nil) {
            return false
          }
          // 旧版でも温度や電圧は保存されているため、補助値の有無では判定しない。
          return existing.nominalCapacity < Int(Double(nominalCapacity) * 0.75)
            || parseResult.batteryCells.contains { cell in
              matchesCoreMeasurements(
                existing, cycleCount: cell.cycleCount,
                nominalCapacity: cell.nominalCapacity, rawCapacity: cell.rawCapacity)
            }
        }
        guard !hasAuxiliaryMetrics(existing) else { return false }
        if sameTransport {
          return !matchesCoreMeasurements(
            existing, cycleCount: cycleCount,
            nominalCapacity: nominalCapacity, rawCapacity: rawCapacity)
        }
        return cycleCount - existing.cycleCount >= 5
      }
      if !brokenSameDay.isEmpty {
        store.deleteBatch(brokenSameDay)
        // 保管原本からの差し替えは削除と再挿入を同じトランザクションで確定する。
        if archiveTargetID == nil { try store.saveChanges() }
        return .removedBrokenRecordForReimport(deletedIDs: brokenSameDay.map(\.id))
      }
    }

    // 既存レコードの欠落した初使用日（DOFU）を補完する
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
    // 1. 誤った最新日付（headerLogDate）側に保存された既存レコードをすべて特定する
    var staleMatches: [BatteryRecord] = []
    var seenIDs = Set<UUID>()
    if let transportRecordID,
      let byID = existingRecords.first(where: { $0.id == transportRecordID })
    {
      staleMatches.append(byID)
      seenIDs.insert(byID.id)
    }
    if let headerDate = parseResult.headerLogDate,
      !calendar.isDate(headerDate, inSameDayAs: resolvedLogDate)
    {
      for record in existingRecords where !seenIDs.contains(record.id) {
        let effectiveDeviceName = deviceName ?? staleMatches.first?.deviceName
        let effectivePhysicalID = physicalDeviceID ?? staleMatches.first?.physicalDeviceID
        if matchesDevice(
          record, deviceName: effectiveDeviceName, physicalDeviceID: effectivePhysicalID)
          && calendar.isDate(record.logDate, inSameDayAs: headerDate)
          && matchesCoreMeasurements(
            record, cycleCount: cycleCount,
            nominalCapacity: nominalCapacity, rawCapacity: rawCapacity)
        {
          staleMatches.append(record)
          seenIDs.insert(record.id)
        }
      }
    }

    guard let primaryStale = staleMatches.first else {
      return .noMatch
    }

    // すでに本来の日付（resolvedLogDate）に配置済みなら修復不要
    if staleMatches.count == 1, calendar.isDate(primaryStale.logDate, inSameDayAs: resolvedLogDate) {
      if primaryStale.firstUseDate == nil, let firstUseDate = parseResult.firstUseDate {
        if try store.repairRecord(
          id: primaryStale.id, firstUseDateIfMissing: firstUseDate, correctedLogDate: nil)
        {
          let updated =
            store.recordsDescending.first(where: { $0.id == primaryStale.id }) ?? primaryStale
          return .repairedFirstUseDate(updated)
        }
      }
      return .alreadyUpToDate(primaryStale)
    }

    // 誤日付レコードの端末情報を使って、本来の日付（resolvedLogDate）に既存の正常レコードがあるか確認する
    let effectivePhysicalID = primaryStale.physicalDeviceID ?? physicalDeviceID
    let effectiveDeviceName = deviceName ?? primaryStale.deviceName
    let misplacedRecords = staleMatches.filter {
      !calendar.isDate($0.logDate, inSameDayAs: resolvedLogDate)
    }
    let misplacedIDs = Set(misplacedRecords.map(\.id))
    let originalDayRecord =
      staleMatches.first { calendar.isDate($0.logDate, inSameDayAs: resolvedLogDate) }
      ?? existingRecords.first { record in
        !misplacedIDs.contains(record.id)
          && matchesDevice(
            record, deviceName: effectiveDeviceName, physicalDeviceID: effectivePhysicalID)
          && calendar.isDate(record.logDate, inSameDayAs: resolvedLogDate)
      }

    if let original = originalDayRecord {
      // 本来の日付の記録がすでに存在するため、誤って最新日付に登録されたキャッシュ記録をすべて削除する
      if !misplacedRecords.isEmpty {
        store.deleteBatch(misplacedRecords)
        try store.saveChanges()
      }
      if original.firstUseDate == nil, let firstUseDate = parseResult.firstUseDate {
        _ = try? store.repairRecord(
          id: original.id, firstUseDateIfMissing: firstUseDate, correctedLogDate: nil)
      }
      let kept = store.recordsDescending.first(where: { $0.id == original.id }) ?? original
      return .removedStaleDuplicate(
        deletedRecordID: misplacedRecords.first?.id ?? primaryStale.id, keptOriginal: kept)
    }

    // 本来の日付が欠測していたため、代表1件を本来の測定日へ修正し、誤日付の余剰コピーがあれば削除する
    let targetToMove = misplacedRecords.first ?? primaryStale
    let extraMisplaced = misplacedRecords.filter { $0.id != targetToMove.id }
    let didRepair = try store.repairRecord(
      id: targetToMove.id,
      firstUseDateIfMissing: parseResult.firstUseDate,
      correctedLogDate: resolvedLogDate
    )
    if didRepair {
      if !extraMisplaced.isEmpty {
        store.deleteBatch(extraMisplaced)
        try store.saveChanges()
      }
      let updated =
        store.recordsDescending.first(where: { $0.id == targetToMove.id }) ?? targetToMove
      return .relocatedStaleRecord(updated)
    }
    return .alreadyUpToDate(targetToMove)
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

  /// 温度・電圧・SoC などの補助測定値が1つ以上含まれているか判定する
  private static func hasAuxiliaryMetrics(_ record: BatteryRecord) -> Bool {
    record.minSoC != nil || record.maxSoC != nil || record.avgTemp != nil || record.maxTemp != nil
      || record.minTemp != nil || record.maxVoltage != nil || record.minVoltage != nil
  }
}
