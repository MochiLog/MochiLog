// HomeView+Utilities.swift
// ユーティリティメソッドをHomeViewから分離
import CryptoKit
import SwiftUI
import UIKit  // for UIImage in Bundle extension

// MARK: - Bundle Extension
extension Bundle {
  var icon: UIImage? {
    if let icons = infoDictionary?["CFBundleIcons"] as? [String: Any],
      let primaryIcon = icons["CFBundlePrimaryIcon"] as? [String: Any],
      let iconFiles = primaryIcon["CFBundleIconFiles"] as? [String],
      let lastIcon = iconFiles.last
    {
      return UIImage(named: lastIcon)
    }
    return nil
  }
}

// MARK: - ユーティリティ関数
extension HomeView {
  /// BatteryRecordを作成する
  func createRecord(
    from result: LogParser.ParseResult,
    deviceName: String,
    deviceModelCodeOverride: String? = nil,
    designCapacityOverride: Int? = nil,
    idOverride: UUID? = nil
  ) -> BatteryRecord {
    let logDate = result.logDate ?? Date()
    let modelCodeUsed = deviceModelCodeOverride ?? result.deviceModelCode
    let designCapacityUsed =
      DeviceProfileStore.shared.capacityVariant(for: deviceName, productSku: result.productSku)?
      .capacity
      ?? designCapacityOverride ?? result.designCapacity ?? 0
    let reviewID: UUID? = pendingBatchReview.flatMap { pending in
      guard let origin = pendingSourcePhysicalDeviceID,
        pending.signature.physicalDeviceID == origin
      else { return nil }
      if let cached = pending.expectedRecordID { return cached }
      guard let bytes = try? Data(contentsOf: pending.sourceURL, options: .mappedIfSafe) else {
        return nil
      }
      let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
      return CloudSharedLogToken.recordID(origin: origin, digest: digest)
    }
    let record = BatteryRecord(
      id: idOverride ?? reviewID ?? UUID(),
      logDate: logDate,
      deviceName: deviceName,
      deviceModelCode: modelCodeUsed,
      osVersion: result.osVersion,
      productSku: result.productSku,
      physicalDeviceID: PhysicalDeviceIdentityStore.identityForLocallyRecognizedLog(
        modelCode: modelCodeUsed),
      storage: result.storage,
      ram: result.ram,
      manufactureDate: nil,
      firstUseDate: result.firstUseDate,
      cycleCount: result.cycleCount ?? 0,
      designCapacity: designCapacityUsed,
      nominalCapacity: result.nominalCapacity ?? 0,
      rawCapacity: result.rawCapacity ?? 0,
      lowRateCapacity: result.lowRateCapacity,
      deflator: result.deflator,
      settingsDisplayPercent: result.settingsDisplayPercent,
      diagnosticResult: result.diagnosticResult,
      avgTemp: result.avgTemp,
      maxTemp: result.maxTemp,
      minTemp: result.minTemp,
      maxVoltage: result.maxVoltage,
      minVoltage: result.minVoltage,
      minSoC: result.dailyMinSoC,
      maxSoC: result.dailyMaxSoC
    )

    // If diagnostic result is missing but we have a design capacity, compute it from raw
    if record.diagnosticResult == nil && designCapacityUsed > 0 && record.rawCapacity > 0 {
      let rawRatio = (Double(record.rawCapacity) / Double(designCapacityUsed)) * 100.0
      if rawRatio < 80.0 {
        record.diagnosticResult = L10n.string("diag_replace_recommended", table: "Records")
      } else if rawRatio < 90.0 {
        record.diagnosticResult = L10n.string("diag_slightly_degraded", table: "Records")
      } else {
        record.diagnosticResult = L10n.string("diag_normal", table: "Records")
      }
    }

    return record
  }

  /// レコードを削除する
  func deleteRecords(_ items: [BatteryRecord]) {
    guard !items.isEmpty else { return }
    withAnimation(.snappy) {
      if let selected = selectedRecord, items.contains(where: { $0.id == selected.id }) {
        selectedRecord = nil
      }
      dataStore.deleteBatch(items)
    }
    // 保存はアニメーション外で行う
    Task { @MainActor in
      self.dataStore.save()
    }
  }

  /// 詳細画面を表示する（iPadではナビゲーション、iPhoneではシート）
  func showRecordDetail(_ record: BatteryRecord) {
    print(
      "[HomeView] showRecordDetail called, horizontalSizeClass: \(String(describing: horizontalSizeClass))"
    )
    if horizontalSizeClass == .regular {
      print("[HomeView] Setting navigatingRecord (iPad)")
      navigatingRecord = record
    } else {
      print("[HomeView] Setting selectedRecord (iPhone)")
      selectedRecord = record
    }
  }
}

// MARK: - 重複チェック
extension HomeView {
  /// 日付とデバイス名で重複レコードを検索する（日単位）
  func hasDuplicateRecord(on date: Date, deviceName: String, physicalDeviceID: UUID? = nil) -> Bool
  {
    let calendar = Calendar.current
    let dayStart = calendar.startOfDay(for: date)
    let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)
    let localID =
      physicalDeviceID == nil
      ? PhysicalDeviceIdentityStore.identityForLocallyRecognizedLog(
        modelCode: DeviceLibrary.getIdentifierForDeviceName(deviceName)) : nil
    return records.contains { existing in
      // 日付を「日単位」で比較（時刻は無視、ループ外で1回算出した範囲で比較）
      let sameDate: Bool
      if let dayEnd {
        sameDate = existing.logDate >= dayStart && existing.logDate < dayEnd
      } else {
        sameDate = calendar.isDate(existing.logDate, inSameDayAs: date)
      }
      guard sameDate else { return false }

      if let physicalDeviceID {
        return existing.physicalDeviceID == physicalDeviceID
      }
      if let localID {
        if existing.physicalDeviceID == localID { return true }
      }
      // IDのない手動ログは機種名で保守的に照合する。
      guard existing.deviceName == deviceName else { return false }
      if localID != nil { return existing.physicalDeviceID == nil }
      // Manual legacy imports have no reliable device identity. Preserve the
      // conservative date/model check until the user explicitly links them.
      return true
    }
  }

  func hasAmbiguousLegacyRecord(on date: Date, deviceName: String) -> Bool {
    let calendar = Calendar.current
    let dayStart = calendar.startOfDay(for: date)
    let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)
    return records.contains { existing in
      guard existing.physicalDeviceID == nil && existing.deviceName == deviceName else {
        return false
      }
      if let dayEnd {
        return existing.logDate >= dayStart && existing.logDate < dayEnd
      }
      return calendar.isDate(existing.logDate, inSameDayAs: date)
    }
  }

  /// Exact parsed values identify an already imported log even if the older
  /// record predates physical device IDs. A same-model/day match alone does not.
  func hasMatchingLegacyRecord(_ result: LogParser.ParseResult, deviceName: String) -> Bool {
    guard let date = result.logDate,
      let cycles = result.cycleCount,
      let nominal = result.nominalCapacity,
      let raw = result.rawCapacity
    else { return false }
    return records.contains {
      $0.physicalDeviceID == nil && $0.deviceName == deviceName
        && abs($0.logDate.timeIntervalSince(date)) < 1
        && $0.cycleCount == cycles
        && $0.nominalCapacity == nominal
        && $0.rawCapacity == raw
        && ($0.productSku == nil || $0.productSku == result.productSku)
    }
  }

  /// 既存のレコードを検索する
  func findExistingRecord(on date: Date, deviceName: String) -> BatteryRecord? {
    records.first { existing in
      let sameDevice = existing.deviceName == deviceName
      guard sameDevice else { return false }
      return abs(existing.logDate.timeIntervalSince(date)) < 1.0
    }
  }
}

// MARK: - データ整合性
extension HomeView {
  /// 起動時やデータ更新時に「Unknown」デバイス名と未登録設計容量を1パスで補完する
  func reconcileRecordsIfNeeded() {
    var needsSave = false
    for record in records {
      if record.deviceName == "Unknown",
        let code = record.deviceModelCode,
        let resolved = DeviceLibrary.getDeviceName(for: code)
      {
        record.deviceName = resolved
        needsSave = true
      }

      // 0 は「未登録・情報なし」を表す（既存コードとの互換性維持）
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
          // 設計容量が埋まったら診断結果を再計算する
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
          needsSave = true
        }
      }
    }
    if needsSave {
      dataStore.save()
    }
  }

  /// 起動時に「Unknown」デバイス名を解決する
  func reconcileUnknownDeviceNames() {
    reconcileRecordsIfNeeded()
  }

  /// 起動時にライブラリに設計容量が登録されていない既存レコードを補完する
  func reconcileMissingDesignCapacities() {
    reconcileRecordsIfNeeded()
  }
}
