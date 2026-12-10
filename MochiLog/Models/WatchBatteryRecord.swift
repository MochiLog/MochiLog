import Foundation

/// iPhoneとApple Watch間で共有するバッテリーレコードの軽量データモデル
/// Codableに準拠してWatch Connectivity経由でシリアライズ可能
nonisolated struct WatchBatteryRecord: Codable, Identifiable, Hashable, Sendable {
  // MARK: - 識別子

  /// 一意の識別子（UUID優先、旧スナップショット互換のためデバイス名と日付へフォールバック）
  var id: String {
    recordID?.uuidString ?? "\(deviceName)_\(logDateString)"
  }

  // MARK: - プロパティ

  /// 元レコードの一意ID（旧バージョンのスナップショット互換のためオプショナル）
  let recordID: UUID?

  /// デバイス名（例: iPhone 15 Pro）
  let deviceName: String

  /// ログ日付
  let logDate: Date

  /// ログ日付フォーマット用のスレッドセーフな共有フォーマッタ
  private static let isoFormatterLock = NSLock()
  private static let isoFormatter = ISO8601DateFormatter()

  /// ログ日付の文字列表現（ID生成用）
  private var logDateString: String {
    Self.isoFormatterLock.lock()
    defer { Self.isoFormatterLock.unlock() }
    return Self.isoFormatter.string(from: logDate)
  }

  /// 充放電サイクル回数
  let cycleCount: Int

  /// 公称容量ベースのヘルス（%）
  let nominalHealthPercent: Double

  /// 実測容量ベースのヘルス（%）
  let healthPercent: Double

  /// 診断結果テキスト
  let diagnosticResult: String
  let diagnosticCode: String?

  // MARK: - BatteryRecordからの変換

  /// BatteryRecordから軽量なWatchBatteryRecordを生成
  /// - Parameter record: 変換元のBatteryRecord
  /// - Returns: Watch用の軽量レコード
  @MainActor init(from record: BatteryRecord) {
    self.recordID = record.id
    self.deviceName = record.deviceName
    self.logDate = record.logDate
    self.cycleCount = record.cycleCount
    self.nominalHealthPercent = record.nominalHealthPercent
    self.healthPercent = record.healthPercent
    let health =
      AppSettings.shared.analysisDataSource == .nominal
      ? record.nominalHealthPercent : record.healthPercent
    let code =
      health < 80
      ? "diag_replace_recommended" : (health < 90 ? "diag_slightly_degraded" : "diag_normal")
    self.diagnosticCode = code
    self.diagnosticResult = L10n.string(String.LocalizationValue(code), table: "Records")
  }

  // MARK: - Codable用イニシャライザ

  init(
    deviceName: String,
    logDate: Date,
    cycleCount: Int,
    nominalHealthPercent: Double,
    healthPercent: Double,
    diagnosticResult: String,
    diagnosticCode: String? = nil,
    recordID: UUID? = nil
  ) {
    self.recordID = recordID
    self.deviceName = deviceName
    self.logDate = logDate
    self.cycleCount = cycleCount
    self.nominalHealthPercent = nominalHealthPercent
    self.healthPercent = healthPercent
    self.diagnosticResult = diagnosticResult
    self.diagnosticCode = diagnosticCode
  }
}
