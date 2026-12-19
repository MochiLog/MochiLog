import Foundation
import Yams

/// YAMLファイルからバッテリーレコードをインポートするサービス
struct DataImportService {

  /// インポートエラー
  enum ImportError: LocalizedError {
    case fileReadError
    case decodeError
    case invalidData
    case noRecords
    case unsupportedFormatVersion(String)

    var errorDescription: String? {
      switch self {
      case .fileReadError:
        return L10n.string("import_file_read_error", table: "Settings")
      case .decodeError:
        return L10n.string("import_decode_error", table: "Settings")
      case .invalidData:
        return L10n.string("import_invalid_data", table: "Settings")
      case .noRecords:
        return L10n.string("import_no_records", table: "Settings")
      case .unsupportedFormatVersion(let version):
        return L10n.string("import_unsupported_version", table: "Settings")
          .replacingOccurrences(of: "{version}", with: version)
      }
    }
  }

  /// インポート結果
  struct ImportResult {
    let totalRecords: Int
    let importedRecords: Int
    let skippedDuplicates: Int
    let errors: [String]

    var hasErrors: Bool {
      !errors.isEmpty
    }

    var successCount: Int {
      importedRecords
    }
  }

  /// 重複判定用の端末識別キー（文字列補間を避ける値型）
  private nonisolated enum RecordIdentity: Hashable, Sendable {
    case physical(UUID)
    case legacy(String)
  }

  /// 重複判定用の複合キー（端末識別＋日付）
  private nonisolated struct RecordKey: Hashable, Sendable {
    let identity: RecordIdentity
    let year: Int
    let month: Int
    let day: Int
  }

  // MARK: - バックグラウンド処理用の中間値型（Sendable）

  /// バックグラウンドで変換されたレコードの中間データ（@MainActor に依存しない値型）
  private nonisolated struct ConvertedRecord: Sendable {
    let logDate: Date
    var deviceName: String
    var deviceModelCode: String?
    let osVersion: String?
    let productSku: String?
    let physicalDeviceID: UUID?
    let storage: String?
    let ram: String?
    let manufactureDate: String?
    let firstUseDate: Date?
    let cycleCount: Int
    let designCapacity: Int
    let nominalCapacity: Int
    let rawCapacity: Int
    let lowRateCapacity: Int?
    let batteryCells: [BatteryCellMeasurement]
    let deflator: Double?
    let settingsDisplayPercent: Int?
    let diagnosticResult: String?
    let avgTemp: Double?
    let maxTemp: Double?
    let minTemp: Double?
    let maxVoltage: Double?
    let minVoltage: Double?
    let minSoC: Int?
    let maxSoC: Int?
    let createdAt: Date?
  }

  /// YAMLファイルからデータをインポート（マルチスレッド対応）
  /// - Parameters:
  ///   - url: YAMLファイルのURL
  ///   - dataStore: データストア
  ///   - allowDuplicates: 重複を許可するかどうか
  ///   - progressHandler: 進捗を通知するハンドラー（0.0〜1.0、MainActorから呼ばれる）
  /// - Returns: インポート結果
  /// - Throws: ImportError
  static func importFromYAML(
    url: URL,
    dataStore: DataStore,
    allowDuplicates: Bool,
    progressHandler: (@MainActor (Double) -> Void)? = nil
  ) async throws -> ImportResult {

    // フェーズ1: ファイル読み込み（バックグラウンド）
    let yamlString: String = try await Task.detached(priority: .userInitiated) {
      try readYAML(from: url)
    }.value

    // 進捗: 10%（ファイル読み込み完了）
    await MainActor.run { progressHandler?(0.10) }

    // フェーズ2: YAMLデコード（バックグラウンド）
    let (exportFormatVersion, appVersion, exportRecords):
      (String, String, [DataExportService.ExportRecord]) =
        try await Task.detached(priority: .userInitiated) {
          try decodeYAML(yamlString)
        }.value

    // レコードが空でないか確認
    guard !exportRecords.isEmpty else {
      throw ImportError.noRecords
    }

    // バージョンチェック
    try validateFormatVersion(exportFormatVersion)

    // 進捗: 20%（YAMLデコード完了）
    await MainActor.run { progressHandler?(0.20) }

    let totalCount = exportRecords.count
    let needsMagSafeMigration = compareVersion(appVersion, lessThan: "3.0.0")

    let baseCalendar = Calendar.current

    // Convert and validate before using the incoming records to resolve device identities.
    typealias BatchResult = (index: Int, records: [ConvertedRecord], errors: [String])

    let batchSize = max(32, (totalCount + 7) / 8)
    let ranges: [(Int, Range<Int>)] = stride(from: 0, to: totalCount, by: batchSize).enumerated()
      .map { ($0.offset, $0.element..<min($0.element + batchSize, totalCount)) }

    let convertedBatches: [BatchResult] = try await withThrowingTaskGroup(of: BatchResult.self) {
      group in
      for (batchIndex, range) in ranges {
        group.addTask {
          var converted: [ConvertedRecord] = []
          converted.reserveCapacity(range.count)
          var errors: [String] = []

          let formatter = ISO8601DateFormatter()
          formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
          let fallbackFormatter = ISO8601DateFormatter()
          fallbackFormatter.formatOptions = [.withInternetDateTime]
          let parseISO8601: (String) -> Date? = { value in
            formatter.date(from: value) ?? fallbackFormatter.date(from: value)
          }

          for idx in range {
            let exportRecord = exportRecords[idx]
            // ExportRecord → ConvertedRecord（値型のみ、@MainActor 不要）
            guard let logDate = parseISO8601(exportRecord.logDate) else {
              errors.append("Invalid date: \(exportRecord.logDate)")
              continue
            }

            guard validMeasurements(exportRecord) else {
              errors.append("Record \(idx + 1): \(ImportError.invalidData.localizedDescription)")
              continue
            }

            let firstUseDate = exportRecord.firstUseDate.flatMap { parseISO8601($0) }
            let createdAt = parseISO8601(exportRecord.createdAt)

            var record = ConvertedRecord(
              logDate: logDate,
              deviceName: exportRecord.deviceName,
              deviceModelCode: exportRecord.deviceModelCode,
              osVersion: exportRecord.osVersion,
              productSku: exportRecord.productSku,
              physicalDeviceID: exportRecord.physicalDeviceID,
              storage: exportRecord.storage,
              ram: exportRecord.ram,
              manufactureDate: exportRecord.manufactureDate,
              firstUseDate: firstUseDate,
              cycleCount: exportRecord.cycleCount,
              designCapacity: exportRecord.designCapacity,
              nominalCapacity: exportRecord.nominalCapacity,
              rawCapacity: exportRecord.rawCapacity,
              lowRateCapacity: exportRecord.lowRateCapacity,
              batteryCells: sanitizedCells(exportRecord.batteryCells),
              deflator: exportRecord.deflator.flatMap { $0.isFinite ? $0 : nil },
              settingsDisplayPercent: exportRecord.settingsDisplayPercent,
              diagnosticResult: exportRecord.diagnosticResult,
              avgTemp: exportRecord.avgTemp.flatMap { $0.isFinite ? $0 : nil },
              maxTemp: exportRecord.maxTemp.flatMap { $0.isFinite ? $0 : nil },
              minTemp: exportRecord.minTemp.flatMap { $0.isFinite ? $0 : nil },
              maxVoltage: exportRecord.maxVoltage.flatMap { $0.isFinite ? $0 : nil },
              minVoltage: exportRecord.minVoltage.flatMap { $0.isFinite ? $0 : nil },
              minSoC: exportRecord.minSoC,
              maxSoC: exportRecord.maxSoC,
              createdAt: createdAt
            )

            // 3.0.0より古いデータ: iPhone Air MagSafe マイグレーション
            if needsMagSafeMigration && record.deviceName == "iPhone Air" {
              let isMagSafe =
                record.firstUseDate == nil
                && record.deflator == nil
                && (record.lowRateCapacity == nil || record.lowRateCapacity == 0)
                && record.rawCapacity == 0
              if isMagSafe {
                record.deviceName = "iPhone Air MagSafeバッテリー"
                record.deviceModelCode = "A3385"
              }
            }

            converted.append(record)
          }

          return (batchIndex, converted, errors)
        }
      }

      var results: [BatchResult] = []
      for try await result in group {
        results.append(result)
      }
      return results.sorted { $0.index < $1.index }
    }

    // 進捗: 70%（変換完了）
    await MainActor.run { progressHandler?(0.70) }

    // フェーズ5: メインスレッドで DataStore に一括 insert + save
    // BatteryRecord 生成・insert・save はすべてメインスレッドで実行
    let insertResult: (Int, Int, [String]) = try await MainActor.run {
      var importedCount = 0
      var skippedCount = 0
      var errors: [String] = []
      var idsByName: [String: Set<UUID>] = [:]
      var seenKeys = Set<RecordKey>()
      var existingRecords: [BatteryRecord] = []
      if !allowDuplicates {
        dataStore.refreshRecords()
        existingRecords = dataStore.recordsDescending
        for record in existingRecords {
          if let id = record.physicalDeviceID {
            idsByName[record.deviceName, default: []].insert(id)
          }
        }
        for batch in convertedBatches {
          for record in batch.records {
            if let id = record.physicalDeviceID {
              idsByName[record.deviceName, default: []].insert(id)
            }
          }
        }
      }

      func key(name: String, id: UUID?, date: Date) -> RecordKey {
        let ids = idsByName[name]
        let inferredID = ids?.count == 1 ? ids?.first : nil
        let identity = (id ?? inferredID).map(RecordIdentity.physical) ?? .legacy(name)
        let day = baseCalendar.dateComponents([.year, .month, .day], from: date)
        return RecordKey(
          identity: identity, year: day.year ?? 0, month: day.month ?? 0, day: day.day ?? 0)
      }

      if !allowDuplicates {
        seenKeys.reserveCapacity(existingRecords.count)
        for record in existingRecords {
          seenKeys.insert(key(name: record.deviceName, id: record.physicalDeviceID, date: record.logDate))
        }
      }

      for batch in convertedBatches {
        errors.append(contentsOf: batch.errors)

        for converted in batch.records {
          // 同一YAMLファイル内の重複レコードも確実に除外する
          if !allowDuplicates {
            let recordKey = key(
              name: converted.deviceName, id: converted.physicalDeviceID, date: converted.logDate)
            if !seenKeys.insert(recordKey).inserted {
              skippedCount += 1
              continue
            }
          }

          // ConvertedRecord → BatteryRecord（メインスレッド上で生成）
          let record = BatteryRecord(
            logDate: converted.logDate,
            deviceName: converted.deviceName,
            deviceModelCode: converted.deviceModelCode,
            osVersion: converted.osVersion,
            productSku: converted.productSku,
            physicalDeviceID: converted.physicalDeviceID,
            storage: converted.storage,
            ram: converted.ram,
            manufactureDate: converted.manufactureDate,
            firstUseDate: converted.firstUseDate,
            cycleCount: converted.cycleCount,
            designCapacity: converted.designCapacity,
            nominalCapacity: converted.nominalCapacity,
            rawCapacity: converted.rawCapacity,
            lowRateCapacity: converted.lowRateCapacity,
            deflator: converted.deflator,
            settingsDisplayPercent: converted.settingsDisplayPercent,
            diagnosticResult: converted.diagnosticResult,
            avgTemp: converted.avgTemp,
            maxTemp: converted.maxTemp,
            minTemp: converted.minTemp,
            maxVoltage: converted.maxVoltage,
            minVoltage: converted.minVoltage,
            minSoC: converted.minSoC,
            maxSoC: converted.maxSoC,
            batteryCells: converted.batteryCells,
            createdAt: converted.createdAt ?? Date()
          )
          dataStore.insert(record)
          importedCount += 1
        }
      }

      // 全レコード insert 後に1回だけ saveChanges（ロールバック時に偽の成功件数を返さない）
      if importedCount > 0 {
        try dataStore.saveChanges()
      }

      return (importedCount, skippedCount, errors)
    }

    // 進捗: 100%（完了）
    await MainActor.run { progressHandler?(1.0) }

    return ImportResult(
      totalRecords: totalCount,
      importedRecords: insertResult.0,
      skippedDuplicates: insertResult.1,
      errors: insertResult.2
    )
  }

  // MARK: - ヘルパー

  private nonisolated static func readYAML(from url: URL) throws -> String {
    let limit = 50 * 1024 * 1024
    do {
      let reader = try FileHandle(forReadingFrom: url)
      defer { try? reader.close() }
      guard try reader.seekToEnd() <= limit else { throw CocoaError(.fileReadTooLarge) }
      try reader.seek(toOffset: 0)
      let data = try reader.read(upToCount: limit + 1) ?? Data()
      guard data.count <= limit else { throw CocoaError(.fileReadTooLarge) }
      guard let text = String(data: data, encoding: .utf8) else { throw ImportError.fileReadError }
      return text
    } catch let error as CocoaError where error.code == .fileReadTooLarge {
      throw error
    } catch {
      throw ImportError.fileReadError
    }
  }

  /// 必須値の破損で内訳が不完全になる場合も、正常な端末合計は残す。
  private nonisolated static func sanitizedCells(
    _ cells: [BatteryCellMeasurement]?
  ) -> [BatteryCellMeasurement] {
    guard let cells, cells.count >= 2 else { return [] }
    var seen = Set<Int>()
    var measurements: [BatteryCellMeasurement] = []
    for var cell in cells {
      guard cell.packID != 255, seen.insert(cell.packID).inserted,
        cell.cycleCount >= 0, cell.nominalCapacity > 0, cell.rawCapacity > 0
      else { return [] }
      cell.designCapacity = cell.designCapacity.flatMap { $0 >= 0 ? $0 : nil }
      cell.lowRateCapacity = cell.lowRateCapacity.flatMap { $0 >= 0 ? $0 : nil }
      cell.minSoC = cell.minSoC.flatMap { (0...100).contains($0) ? $0 : nil }
      cell.maxSoC = cell.maxSoC.flatMap { (0...100).contains($0) ? $0 : nil }
      cell.deflator = cell.deflator.flatMap { $0.isFinite ? $0 : nil }
      cell.avgTemp = cell.avgTemp.flatMap { $0.isFinite ? $0 : nil }
      cell.maxTemp = cell.maxTemp.flatMap { $0.isFinite ? $0 : nil }
      cell.minTemp = cell.minTemp.flatMap { $0.isFinite ? $0 : nil }
      cell.maxVoltage = cell.maxVoltage.flatMap { $0.isFinite ? $0 : nil }
      cell.minVoltage = cell.minVoltage.flatMap { $0.isFinite ? $0 : nil }
      measurements.append(cell)
    }
    return measurements.sorted { $0.packID < $1.packID }
  }

  private nonisolated static func validMeasurements(_ record: DataExportService.ExportRecord) -> Bool {
    let capacities = [
      record.designCapacity, record.nominalCapacity, record.rawCapacity, record.lowRateCapacity ?? 0,
    ]
    return (0...100_000).contains(record.cycleCount)
      && capacities.allSatisfy { (0...200_000).contains($0) }
      && [record.minSoC, record.maxSoC].compactMap { $0 }.allSatisfy { (0...100).contains($0) }
  }

  /// YAMLをデコードして ExportData の各フィールドを返す
  private nonisolated static func decodeYAML(
    _ yamlString: String
  ) throws -> (String, String, [DataExportService.ExportRecord]) {
    let decoder = YAMLDecoder()
    do {
      let data = try decoder.decode(DataExportService.ExportData.self, from: yamlString)
      return (data.exportFormatVersion, data.appVersion, data.records)
    } catch {
      print("[DataImportService] YAML decode error: \(error)")
      throw ImportError.decodeError
    }
  }

  /// ファイル形式のバージョンを検証
  /// - Parameter version: ファイルのバージョン文字列
  /// - Throws: ImportError.unsupportedFormatVersion
  private static func validateFormatVersion(_ version: String) throws {
    // サポートされているバージョンのリスト
    let supportedVersions = ["1.0", "1.1"]

    guard supportedVersions.contains(version) else {
      throw ImportError.unsupportedFormatVersion(version)
    }

    // 将来的に、バージョンごとのマイグレーション処理をここに追加できます
    // 例:
    // if version == "1.0" {
    //   // バージョン1.0からのマイグレーション処理
    // else if version == "2.0" {
    //   // バージョン2.0からのマイグレーション処理
    // }
  }

  /// バージョン文字列を比較する（v1 < v2 なら true）
  private static func compareVersion(_ version: String, lessThan target: String) -> Bool {
    // "unknown" 等の場合は古いとみなす
    if version == "unknown" { return true }

    let v1 = version.split(separator: ".").compactMap { Int($0) }
    let v2 = target.split(separator: ".").compactMap { Int($0) }
    let maxCount = max(v1.count, v2.count)
    for i in 0..<maxCount {
      let a = i < v1.count ? v1[i] : 0
      let b = i < v2.count ? v2[i] : 0
      if a < b { return true }
      if a > b { return false }
    }
    return false  // 同じバージョンの場合は false
  }
}
