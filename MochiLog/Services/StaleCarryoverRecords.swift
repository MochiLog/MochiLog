import Foundation

/// 同一端末の別日付レコード間で持ち越し・異常巻き戻りを判定するための端末識別キー
private enum StaleCarryoverDeviceKey: Hashable {
  case physical(UUID)
  case unifiedSingleDevice(deviceName: String)
  case legacy(deviceName: String, deviceModelCode: String?)
}

/// 補助測定値（温度・電圧・SoC）を除くコア測定値スナップショット
private struct CoreMeasurementSignature: Hashable {
  let cycleCount: Int
  let nominalCapacity: Int
  let rawCapacity: Int
  let lowRateCapacity: Int?
  let settingsDisplayPercent: Int?

  init(_ record: BatteryRecord) {
    cycleCount = record.cycleCount
    nominalCapacity = record.nominalCapacity
    rawCapacity = record.rawCapacity
    lowRateCapacity = record.lowRateCapacity
    settingsDisplayPercent = record.settingsDisplayPercent
  }
}

/// 過去分キャッシュの持ち越し判定に用いる測定値スナップショット
private struct StaleCarryoverMeasurementSignature: Hashable {
  let cycleCount: Int
  let nominalCapacity: Int
  let rawCapacity: Int
  let lowRateCapacity: Int?
  let settingsDisplayPercent: Int?
  let minSoC: Int?
  let maxSoC: Int?
  let avgTemp: Double?
  let maxTemp: Double?
  let minTemp: Double?
  let maxVoltage: Double?
  let minVoltage: Double?

  init(_ record: BatteryRecord) {
    cycleCount = record.cycleCount
    nominalCapacity = record.nominalCapacity
    rawCapacity = record.rawCapacity
    lowRateCapacity = record.lowRateCapacity
    settingsDisplayPercent = record.settingsDisplayPercent
    minSoC = record.minSoC
    maxSoC = record.maxSoC
    avgTemp = record.avgTemp
    maxTemp = record.maxTemp
    minTemp = record.minTemp
    maxVoltage = record.maxVoltage
    minVoltage = record.minVoltage
  }

  /// 偶然の一致による誤検出を避けるため、Analytics由来の補助測定値が1つ以上含まれることを確認する
  var hasAuxiliaryMetrics: Bool {
    minSoC != nil || maxSoC != nil || avgTemp != nil || maxTemp != nil || minTemp != nil
      || maxVoltage != nil || minVoltage != nil
  }
}

/// 検出された異常・持ち越しグループの種別
enum StaleCarryoverGroupKind: Equatable {
  /// 前日以前と同一値が連続して持ち越された記録（originRecord は保持対象）
  case consecutiveCarryover
  /// 補助測定値が欠落した異常なサイクル巻き戻り記録（carryoverRecords の全件が削除対象）
  case anomalousCycleRegression
}

/// 元の正常記録（または代表記録）と、削除候補の後続・異常記録グループ
struct StaleCarryoverGroup: Identifiable {
  /// グループ種別
  let kind: StaleCarryoverGroupKind
  /// 代表記録のID（決定論的なグループ識別子）
  var id: UUID { originRecord.id }
  /// 保持する元の正常記録（anomalousCycleRegression の場合は代表表示用レコード）
  let originRecord: BatteryRecord
  /// 削除候補の記録（日付昇順）
  let carryoverRecords: [BatteryRecord]

  init(
    kind: StaleCarryoverGroupKind = .consecutiveCarryover,
    originRecord: BatteryRecord,
    carryoverRecords: [BatteryRecord]
  ) {
    self.kind = kind
    self.originRecord = originRecord
    self.carryoverRecords = carryoverRecords
  }

  /// 削除候補の件数
  var removableCount: Int { carryoverRecords.count }

  /// 最新の対象日付（一覧の並び替え用）
  var latestCarryoverDate: Date { carryoverRecords.last?.logDate ?? originRecord.logDate }
}

/// 既に保存済みのレコードから「過去分キャッシュの持ち越し記録」および
/// 「補助測定値欠落の異常なサイクル巻き戻り記録」を検出・安全に整理するサービス
enum StaleCarryoverRecords {
  /// 連続した日次持ち越しとみなす最大間隔（秒: 7日間）
  static let maxConsecutiveGap: TimeInterval = 7 * 86_400

  /// 持ち越し・異常巻き戻り候補のグループ一覧を検出する（最新日付の降順）
  static func groups(in records: [BatteryRecord], calendar: Calendar = .current)
    -> [StaleCarryoverGroup]
  {
    let recordsByDevice = groupedByDeviceTimeline(records)
    var detectedGroups: [StaleCarryoverGroup] = []

    for (_, deviceRecords) in recordsByDevice {
      let chronological = sortChronologically(deviceRecords)

      // 1. 連続した過去分キャッシュ持ち越し（補助測定値あり・7日以内）の検出
      var currentOrigin: BatteryRecord?
      var currentSignature: StaleCarryoverMeasurementSignature?
      var currentLastDate: Date?
      var currentCarryovers: [BatteryRecord] = []

      func flushCurrentGroup() {
        if let origin = currentOrigin, !currentCarryovers.isEmpty {
          detectedGroups.append(
            StaleCarryoverGroup(
              kind: .consecutiveCarryover,
              originRecord: origin,
              carryoverRecords: currentCarryovers
            )
          )
        }
      }

      for record in chronological {
        let signature = StaleCarryoverMeasurementSignature(record)

        if let origin = currentOrigin,
          let originSignature = currentSignature,
          let lastDate = currentLastDate,
          originSignature.hasAuxiliaryMetrics,
          signature == originSignature,
          firstUseDatesCompatible(origin.firstUseDate, record.firstUseDate)
        {
          // 元記録と同日の完全一致は ExactDuplicateRecords の担当領域のためスキップする
          // 一方で2日目以降に同日の重複持ち越しが複数ある場合はすべて削除候補に含める
          if calendar.isDate(origin.logDate, inSameDayAs: record.logDate) {
            continue
          }

          let gap = record.logDate.timeIntervalSince(lastDate)
          if gap >= 0, gap <= maxConsecutiveGap {
            currentCarryovers.append(record)
            currentLastDate = record.logDate
            continue
          }

          // 間隔が7日を超えた場合は別グループとして扱う
          _ = origin
        }

        flushCurrentGroup()
        currentOrigin = record
        currentSignature = signature
        currentLastDate = record.logDate
        currentCarryovers = []
      }

      flushCurrentGroup()

      // 2. 補助測定値が欠落した異常なサイクル巻き戻り記録（Watch 等で初期値 cycle=1 が間欠再送される現象）の検出
      let anomalous = anomalousRegressionRecords(in: chronological, calendar: calendar)
      if !anomalous.isEmpty {
        var byCoreSignature: [CoreMeasurementSignature: [BatteryRecord]] = [:]
        for record in anomalous {
          byCoreSignature[CoreMeasurementSignature(record), default: []].append(record)
        }
        for (_, groupRecords) in byCoreSignature {
          let sortedGroup = sortChronologically(groupRecords)
          if let representative = sortedGroup.first {
            detectedGroups.append(
              StaleCarryoverGroup(
                kind: .anomalousCycleRegression,
                originRecord: representative,
                carryoverRecords: sortedGroup
              )
            )
          }
        }
      }
    }

    return detectedGroups.sorted { lhs, rhs in
      if lhs.latestCarryoverDate != rhs.latestCarryoverDate {
        return lhs.latestCarryoverDate > rhs.latestCarryoverDate
      }
      if lhs.originRecord.deviceName != rhs.originRecord.deviceName {
        return lhs.originRecord.deviceName < rhs.originRecord.deviceName
      }
      return SelectedRecordDeletion.isUUIDAscending(lhs.id, rhs.id)
    }
  }

  /// グラフ描画や統計計算から除外すべき「補助測定値欠落の異常サイクル巻き戻り記録」のID集合を返す
  static func anomalousRegressionRecordIDs(
    in records: [BatteryRecord],
    calendar: Calendar = .current
  ) -> Set<UUID> {
    let recordsByDevice = groupedByDeviceTimeline(records)
    var anomalousIDs = Set<UUID>()
    for (_, deviceRecords) in recordsByDevice {
      let chronological = sortChronologically(deviceRecords)
      for record in anomalousRegressionRecords(in: chronological, calendar: calendar) {
        anomalousIDs.insert(record.id)
      }
    }
    return anomalousIDs
  }

  /// 新規取り込み結果が、同一端末の既存履歴に対して補助測定値欠落の異常サイクル巻き戻りかを判定する
  static func isAnomalousRegressionImport(
    parseResult: LogParser.ParseResult,
    deviceName: String,
    physicalDeviceID: UUID?,
    existingRecords: [BatteryRecord],
    calendar: Calendar = .current
  ) -> Bool {
    guard !parseResult.hasAuxiliaryMetrics,
      let logDate = parseResult.logDate,
      let cycleCount = parseResult.cycleCount,
      let nominalCapacity = parseResult.nominalCapacity,
      let rawCapacity = parseResult.rawCapacity
    else {
      return false
    }

    // 複数台の同名モデル環境で distinctPhysicalCount を崩さないよう、同一 deviceName の全記録をそのまま渡す
    let relevantExisting = existingRecords.filter { existing in
      existing.deviceName == deviceName
        || (physicalDeviceID != nil && existing.physicalDeviceID == physicalDeviceID)
    }
    guard !relevantExisting.isEmpty else { return false }

    let probeID = UUID()
    let probe = BatteryRecord(
      id: probeID,
      logDate: logDate,
      deviceName: deviceName,
      deviceModelCode: parseResult.deviceModelCode,
      osVersion: parseResult.osVersion,
      productSku: parseResult.productSku,
      physicalDeviceID: physicalDeviceID,
      firstUseDate: parseResult.firstUseDate,
      cycleCount: cycleCount,
      designCapacity: parseResult.designCapacity ?? 0,
      nominalCapacity: nominalCapacity,
      rawCapacity: rawCapacity,
      lowRateCapacity: parseResult.lowRateCapacity,
      deflator: parseResult.deflator,
      settingsDisplayPercent: parseResult.settingsDisplayPercent
    )

    return anomalousRegressionRecordIDs(in: relevantExisting + [probe], calendar: calendar)
      .contains(probeID)
  }

  /// 削除直前に最新データを再読込したうえで、選択されたグループの削除候補のみを削除する
  /// 連続持ち越しでは元記録（最古日付）を常に保持し、複数端末の iCloud 同期でも同じ記録が残るようにする
  @discardableResult
  static func removeSelected(
    _ selectedOriginIDs: Set<UUID>,
    from store: DataStore,
    calendar: Calendar = .current
  ) throws -> Int {
    guard !selectedOriginIDs.isEmpty else { return 0 }
    store.refreshRecords()
    let candidates = groups(in: store.recordsDescending, calendar: calendar).filter {
      selectedOriginIDs.contains($0.id)
    }
    let recordsToDelete = candidates.flatMap(\.carryoverRecords)
    guard !recordsToDelete.isEmpty else { return 0 }
    store.deleteBatch(recordsToDelete)
    try store.saveChanges()
    return recordsToDelete.count
  }

  // MARK: - 内部ヘルパー

  /// 同一端末の時系列ごとにレコードを分類する
  /// 同一デバイス名に physicalDeviceID が1種類以下しか存在しない場合は、旧記録（nil）と統合して連続時系列として扱う
  private static func groupedByDeviceTimeline(_ records: [BatteryRecord])
    -> [StaleCarryoverDeviceKey: [BatteryRecord]]
  {
    var idCounts: [UUID: Int] = [:]
    idCounts.reserveCapacity(records.count)
    var physicalIDsByDeviceName: [String: Set<UUID>] = [:]

    for record in records {
      idCounts[record.id, default: 0] += 1
      if let physicalID = record.physicalDeviceID {
        physicalIDsByDeviceName[record.deviceName, default: []].insert(physicalID)
      }
    }

    // 同一IDが複数存在する異常ストア状態のレコードは安全のため除外する
    var recordsByDevice: [StaleCarryoverDeviceKey: [BatteryRecord]] = [:]
    for record in records where idCounts[record.id] == 1 {
      let distinctPhysicalCount = physicalIDsByDeviceName[record.deviceName]?.count ?? 0
      let key: StaleCarryoverDeviceKey
      if let physicalID = record.physicalDeviceID {
        key =
          distinctPhysicalCount <= 1
          ? .unifiedSingleDevice(deviceName: record.deviceName)
          : .physical(physicalID)
      } else {
        key =
          distinctPhysicalCount <= 1
          ? .unifiedSingleDevice(deviceName: record.deviceName)
          : .legacy(deviceName: record.deviceName, deviceModelCode: record.deviceModelCode)
      }
      recordsByDevice[key, default: []].append(record)
    }

    return recordsByDevice
  }

  /// レコードを日付昇順・作成日時昇順・UUID昇順で決定論的に並べる
  private static func sortChronologically(_ records: [BatteryRecord]) -> [BatteryRecord] {
    records.sorted { lhs, rhs in
      if lhs.logDate != rhs.logDate { return lhs.logDate < rhs.logDate }
      if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
      return SelectedRecordDeletion.isUUIDAscending(lhs.id, rhs.id)
    }
  }

  /// 温度・電圧・SoC などの補助測定値が1つ以上含まれているか判定する
  private static func hasAuxiliaryMetrics(_ record: BatteryRecord) -> Bool {
    record.minSoC != nil || record.maxSoC != nil || record.avgTemp != nil || record.maxTemp != nil
      || record.minTemp != nil || record.maxVoltage != nil || record.minVoltage != nil
  }

  /// 初使用日（DOFU）が持ち越し判定で矛盾しないかを判定する
  /// 片方または双方が nil（iOS 27 過去キャッシュによる DOFU 欠落等）の場合は許容し、双方非 nil のみ一致を要求する
  private static func firstUseDatesCompatible(_ lhs: Date?, _ rhs: Date?) -> Bool {
    guard let lhs, let rhs else { return true }
    return abs(lhs.timeIntervalSince(rhs)) < 86_400
  }

  /// 同一端末の時系列から、補助測定値が全欠落し物理的にあり得ないサイクル巻き戻りを起こす異常記録を抽出する
  private static func anomalousRegressionRecords(
    in chronological: [BatteryRecord],
    calendar: Calendar
  ) -> [BatteryRecord] {
    let count = chronological.count
    guard count >= 2 else { return [] }

    let hasAux = chronological.map { hasAuxiliaryMetrics($0) }
    // 補助測定値を持つ正常記録が1件もない端末（旧手動入力のみ等）では判定しない
    guard hasAux.contains(true) else { return [] }

    let dayStarts = chronological.map { calendar.startOfDay(for: $0.logDate) }

    // 各日付の正常記録における最大サイクル数を記録
    var maxNormalCycleByDay: [Date: Int] = [:]
    for i in 0..<count where hasAux[i] {
      let day = dayStarts[i]
      let cycle = chronological[i].cycleCount
      if let existing = maxNormalCycleByDay[day] {
        if cycle > existing { maxNormalCycleByDay[day] = cycle }
      } else {
        maxNormalCycleByDay[day] = cycle
      }
    }

    // 前方パス: 各レコードより前の日付の直近正常記録・過去最大正常サイクル・過去の同一無補助スナップショット有無
    var prevNormalBefore = Array<BatteryRecord?>(repeating: nil, count: count)
    var maxNormalCycleBefore = Array<Int?>(repeating: nil, count: count)
    var hasEarlierNoAuxMatch = Array<Bool>(repeating: false, count: count)

    var lastNormal: BatteryRecord?
    var runningMaxNormalCycle: Int?
    var earliestNoAuxDayBySignature: [CoreMeasurementSignature: Date] = [:]

    var groupStart = 0
    while groupStart < count {
      let currentDay = dayStarts[groupStart]
      var groupEnd = groupStart + 1
      while groupEnd < count && dayStarts[groupEnd] == currentDay {
        groupEnd += 1
      }

      for i in groupStart..<groupEnd {
        prevNormalBefore[i] = lastNormal
        maxNormalCycleBefore[i] = runningMaxNormalCycle
        if !hasAux[i] {
          let sig = CoreMeasurementSignature(chronological[i])
          if let earliestDay = earliestNoAuxDayBySignature[sig], earliestDay < currentDay {
            hasEarlierNoAuxMatch[i] = true
          }
        }
      }

      for i in groupStart..<groupEnd {
        if hasAux[i] {
          lastNormal = chronological[i]
          let cycle = chronological[i].cycleCount
          runningMaxNormalCycle = max(runningMaxNormalCycle ?? cycle, cycle)
        } else {
          let sig = CoreMeasurementSignature(chronological[i])
          if earliestNoAuxDayBySignature[sig] == nil {
            earliestNoAuxDayBySignature[sig] = currentDay
          }
        }
      }

      groupStart = groupEnd
    }

    // 後方パス: 各レコードより後の日付の直近正常記録
    var nextNormalAfter = Array<BatteryRecord?>(repeating: nil, count: count)
    var firstNormalAfter: BatteryRecord?
    var groupEnd = count
    while groupEnd > 0 {
      let currentDay = dayStarts[groupEnd - 1]
      var groupStart = groupEnd - 1
      while groupStart > 0 && dayStarts[groupStart - 1] == currentDay {
        groupStart -= 1
      }

      for i in groupStart..<groupEnd {
        nextNormalAfter[i] = firstNormalAfter
      }
      for i in stride(from: groupEnd - 1, through: groupStart, by: -1) where hasAux[i] {
        firstNormalAfter = chronological[i]
      }

      groupEnd = groupStart
    }

    var anomalous: [BatteryRecord] = []
    for i in 0..<count where !hasAux[i] {
      let record = chronological[i]
      let cycle = record.cycleCount

      // 条件S: 同日に補助測定値ありの正常記録があり、サイクル数が大きく乖離している
      if let sameDayNormalMax = maxNormalCycleByDay[dayStarts[i]], sameDayNormalMax - cycle >= 5 {
        anomalous.append(record)
        continue
      }

      // 条件A: 前後の正常記録に挟まれた一時的なサイクル巻き戻り（後続が元の値以上に戻るためバッテリー交換ではない）
      if let prev = prevNormalBefore[i],
        let next = nextNormalAfter[i],
        prev.cycleCount > cycle,
        next.cycleCount > cycle,
        next.cycleCount >= prev.cycleCount,
        (next.cycleCount - cycle >= 5 || prev.cycleCount - cycle >= 2)
      {
        anomalous.append(record)
        continue
      }

      // 条件B: 先頭側にある無補助記録の直後に物理的に不可能な速度でサイクルが急増している
      if prevNormalBefore[i] == nil,
        let next = nextNormalAfter[i],
        next.cycleCount > cycle
      {
        let gapDays = max(1.0, next.logDate.timeIntervalSince(record.logDate) / 86_400.0)
        if Double(next.cycleCount - cycle) > max(8.0, gapDays * 3.0 + 2.0) {
          anomalous.append(record)
          continue
        }
      }

      // 条件C: 最新日付側で過去正常値から大きく巻き戻り、過去の無補助初期スナップショット再送または cycle<=1 へ急落している
      // ただし初使用日（DOFU）が過去正常記録より新しくなっている場合は実バッテリー交換とみなして除外する
      let isNewerBatteryDOFU: Bool = {
        guard let currentDOFU = record.firstUseDate,
          let prevDOFU = prevNormalBefore[i]?.firstUseDate
        else { return false }
        return currentDOFU > prevDOFU.addingTimeInterval(86_400)
      }()
      if nextNormalAfter[i] == nil,
        !isNewerBatteryDOFU,
        let maxBefore = maxNormalCycleBefore[i],
        maxBefore - cycle >= 5,
        (hasEarlierNoAuxMatch[i] || (cycle <= 1 && maxBefore >= 10))
      {
        anomalous.append(record)
        continue
      }
    }

    return anomalous
  }
}
