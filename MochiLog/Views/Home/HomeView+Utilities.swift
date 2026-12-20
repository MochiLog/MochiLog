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
    idOverride: UUID? = nil,
    physicalDeviceIDOverride: UUID? = nil,
    allowLocalIdentityTagging: Bool = true
  ) -> BatteryRecord {
    let logDate = result.logDate ?? Date()
    let modelCodeUsed = deviceModelCodeOverride ?? result.deviceModelCode
    let selectedCapacity = DeviceProfileStore.shared.selectedCapacity(
      for: deviceName, productSku: result.productSku, override: designCapacityOverride)
    let designCapacityUsed = selectedCapacity ?? result.designCapacity ?? 0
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
    let resolvedPhysicalDeviceID =
      physicalDeviceIDOverride
      ?? (allowLocalIdentityTagging
        ? PhysicalDeviceIdentityStore.identityForLocallyRecognizedLog(modelCode: modelCodeUsed)
        : nil)
    let record = BatteryRecord(
      id: idOverride ?? reviewID ?? UUID(),
      logDate: logDate,
      deviceName: deviceName,
      deviceModelCode: modelCodeUsed,
      osVersion: result.osVersion,
      productSku: result.productSku,
      physicalDeviceID: resolvedPhysicalDeviceID,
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
      maxSoC: result.dailyMaxSoC,
      batteryCells: result.batteryCells
    )

    // 診断結果が未設定、または手動機種選択等で設計容量が上書きされた場合は選択機種の設計容量で再計算する
    if (record.diagnosticResult == nil || selectedCapacity != nil)
      && designCapacityUsed > 0 && record.rawCapacity > 0
    {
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

  /// 保留中の対話インポート状態を一括クリアする（キャンセル・重複・異常スキップ時用）
  func clearPendingImportState(clearBatchReview: Bool = true) {
    pendingRawLogData = nil
    pendingRawLogFilename = ""
    pendingRawLogSource = ""
    pendingParseResult = nil
    pendingSourcePhysicalDeviceID = nil
    if clearBatchReview {
      pendingBatchReview = nil
    }
  }

  /// レコードを削除する
  func deleteRecords(_ items: [BatteryRecord]) {
    guard !items.isEmpty else { return }
    withAnimation(.snappy) {
      if let selected = selectedRecord, items.contains(where: { $0.id == selected.id }) {
        selectedRecord = nil
      }
      if let navigating = navigatingRecord, items.contains(where: { $0.id == navigating.id }) {
        navigatingRecord = nil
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
  func duplicateRecord(on date: Date, deviceName: String, physicalDeviceID: UUID? = nil) -> BatteryRecord?
  {
    let calendar = Calendar.current
    let dayStart = calendar.startOfDay(for: date)
    let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)
    let localID =
      physicalDeviceID == nil
      ? PhysicalDeviceIdentityStore.identityForLocallyRecognizedLog(
        modelCode: DeviceLibrary.getIdentifierForDeviceName(deviceName)) : nil
    return records.first { existing in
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
  func matchingLegacyRecord(_ result: LogParser.ParseResult, deviceName: String) -> BatteryRecord? {
    guard let date = result.logDate,
      let cycles = result.cycleCount,
      let nominal = result.nominalCapacity,
      let raw = result.rawCapacity
    else { return nil }
    let calendar = Calendar.current
    return records.first {
      let sameTimestampOrDay =
        result.isStaleCachedMeasurement
        ? calendar.isDate($0.logDate, inSameDayAs: date)
        : abs($0.logDate.timeIntervalSince(date)) < 1
      return $0.physicalDeviceID == nil && $0.deviceName == deviceName
        && sameTimestampOrDay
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
  /// 起動時やデータ更新時に「Unknown」デバイス名と未登録設計容量を永続化ストア上で直接補完する
  func reconcileRecordsIfNeeded() {
    dataStore.reconcileUnknownDevicesAndCapacities()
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
