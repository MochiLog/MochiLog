import Foundation

/// A confirmation refers to the exact IDs and values the user selected, never
/// row positions or another record with the same date/model.
enum SelectedRecordDeletion {
  struct Plan {
    let ids: Set<UUID>
    let payloads: [UUID: ExactRecordPayload]

    init(ids: Set<UUID>, records: [BatteryRecord]) {
      self.ids = ids
      var matched: [UUID: BatteryRecord] = [:]
      matched.reserveCapacity(ids.count)
      var duplicatedIDs = Set<UUID>()
      for record in records where ids.contains(record.id) {
        if matched[record.id] != nil {
          duplicatedIDs.insert(record.id)
        } else {
          matched[record.id] = record
        }
      }
      var result: [UUID: ExactRecordPayload] = [:]
      result.reserveCapacity(matched.count)
      for (id, record) in matched where !duplicatedIDs.contains(id) {
        result[id] = ExactRecordPayload(record)
      }
      payloads = result
    }
  }

  struct Result {
    let deleted: Int
    let skipped: Int
  }

  /// UUID の 16 バイト表現を直接辞書順比較（uuidString 昇順と数学的に完全同値）
  nonisolated static func isUUIDAscending(_ lhs: UUID, _ rhs: UUID) -> Bool {
    let a = lhs.uuid
    let b = rhs.uuid
    if a.0 != b.0 { return a.0 < b.0 }
    if a.1 != b.1 { return a.1 < b.1 }
    if a.2 != b.2 { return a.2 < b.2 }
    if a.3 != b.3 { return a.3 < b.3 }
    if a.4 != b.4 { return a.4 < b.4 }
    if a.5 != b.5 { return a.5 < b.5 }
    if a.6 != b.6 { return a.6 < b.6 }
    if a.7 != b.7 { return a.7 < b.7 }
    if a.8 != b.8 { return a.8 < b.8 }
    if a.9 != b.9 { return a.9 < b.9 }
    if a.10 != b.10 { return a.10 < b.10 }
    if a.11 != b.11 { return a.11 < b.11 }
    if a.12 != b.12 { return a.12 < b.12 }
    if a.13 != b.13 { return a.13 < b.13 }
    if a.14 != b.14 { return a.14 < b.14 }
    return a.15 < b.15
  }

  static func matchingRecords(_ plan: Plan, in records: [BatteryRecord]) -> [BatteryRecord] {
    var matched: [UUID: BatteryRecord] = [:]
    matched.reserveCapacity(plan.ids.count)
    var duplicatedIDs = Set<UUID>()
    for record in records where plan.ids.contains(record.id) {
      if matched[record.id] != nil {
        duplicatedIDs.insert(record.id)
      } else {
        matched[record.id] = record
      }
    }
    return plan.ids.sorted(by: isUUIDAscending).compactMap { id in
      guard let expected = plan.payloads[id], !duplicatedIDs.contains(id),
        let record = matched[id], ExactRecordPayload(record) == expected
      else { return nil }
      return record
    }
  }

  @discardableResult
  static func delete(_ plan: Plan, from store: DataStore) throws -> Result {
    store.refreshRecords()
    let matches = matchingRecords(plan, in: store.recordsDescending)
    if !matches.isEmpty {
      store.deleteBatch(matches)
      // 両ストアとも保存失敗時はロールバックして例外を送出する
      try store.saveChanges()
    }
    return Result(deleted: matches.count, skipped: plan.ids.count - matches.count)
  }
}
