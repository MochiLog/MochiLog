import Foundation

/// 同一端末の連続する別日付レコード間で、過去分キャッシュの持ち越しを判定するための端末識別キー
private enum StaleCarryoverDeviceKey: Hashable {
  case physical(UUID)
  case legacy(deviceName: String, deviceModelCode: String?)

  init(_ record: BatteryRecord) {
    if let physicalID = record.physicalDeviceID {
      self = .physical(physicalID)
    } else {
      self = .legacy(deviceName: record.deviceName, deviceModelCode: record.deviceModelCode)
    }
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
  let firstUseDate: Date?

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
    firstUseDate = record.firstUseDate
  }

  /// 偶然の一致による誤検出を避けるため、Analytics由来の補助測定値が1つ以上含まれることを確認する
  var hasAuxiliaryMetrics: Bool {
    minSoC != nil || maxSoC != nil || avgTemp != nil || maxTemp != nil || minTemp != nil
      || maxVoltage != nil || minVoltage != nil
  }
}

/// 元の正常記録（最古日付）と、それに続いて過去分キャッシュが持ち越された後続日付の記録グループ
struct StaleCarryoverGroup: Identifiable {
  /// 保持対象である元記録のID（決定論的なグループ識別子）
  var id: UUID { originRecord.id }
  /// 保持する元の正常記録（最も古い日付）
  let originRecord: BatteryRecord
  /// 後続日付に持ち越された削除候補の記録（日付昇順）
  let carryoverRecords: [BatteryRecord]

  /// 削除候補の件数
  var removableCount: Int { carryoverRecords.count }

  /// 最新の持ち越し日付（一覧の並び替え用）
  var latestCarryoverDate: Date { carryoverRecords.last?.logDate ?? originRecord.logDate }
}

/// 既に保存済みのレコードから「日付は新しいのに前日以前のデータが持ち越された記録」を検出・安全に整理するサービス
enum StaleCarryoverRecords {
  /// 連続した日次持ち越しとみなす最大間隔（秒: 7日間）
  static let maxConsecutiveGap: TimeInterval = 7 * 86_400

  /// 持ち越し候補のグループ一覧を検出する（最新日付の降順）
  static func groups(in records: [BatteryRecord], calendar: Calendar = .current)
    -> [StaleCarryoverGroup]
  {
    var idCounts: [UUID: Int] = [:]
    idCounts.reserveCapacity(records.count)
    for record in records {
      idCounts[record.id, default: 0] += 1
    }

    // 同一IDが複数存在する異常ストア状態のレコードは安全のため除外する
    var recordsByDevice: [StaleCarryoverDeviceKey: [BatteryRecord]] = [:]
    for record in records where idCounts[record.id] == 1 {
      recordsByDevice[StaleCarryoverDeviceKey(record), default: []].append(record)
    }

    var detectedGroups: [StaleCarryoverGroup] = []

    for (_, deviceRecords) in recordsByDevice {
      let chronological = deviceRecords.sorted { lhs, rhs in
        if lhs.logDate != rhs.logDate { return lhs.logDate < rhs.logDate }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return SelectedRecordDeletion.isUUIDAscending(lhs.id, rhs.id)
      }

      var currentOrigin: BatteryRecord?
      var currentSignature: StaleCarryoverMeasurementSignature?
      var currentLastDate: Date?
      var currentCarryovers: [BatteryRecord] = []

      func flushCurrentGroup() {
        if let origin = currentOrigin, !currentCarryovers.isEmpty {
          detectedGroups.append(
            StaleCarryoverGroup(originRecord: origin, carryoverRecords: currentCarryovers)
          )
        }
      }

      for record in chronological {
        let signature = StaleCarryoverMeasurementSignature(record)

        if let origin = currentOrigin,
          let originSignature = currentSignature,
          let lastDate = currentLastDate,
          originSignature.hasAuxiliaryMetrics,
          signature == originSignature
        {
          // 同日の完全一致は ExactDuplicateRecords の担当領域のため、ここでは持ち越し対象に含めない
          if calendar.isDate(lastDate, inSameDayAs: record.logDate) {
            continue
          }

          let gap = record.logDate.timeIntervalSince(lastDate)
          if gap > 0, gap <= maxConsecutiveGap {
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

  /// 削除直前に最新データを再読込したうえで、選択されたグループの持ち越し記録のみを削除する
  /// 元記録（最古日付）は常に保持し、複数端末の iCloud 同期でも同じ記録が残るようにする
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
}
