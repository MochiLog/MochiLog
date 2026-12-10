import Foundation

/// iPhoneとApple Watch間で共有するバッテリーレコードの軽量データモデル
/// Watch側用（BatteryRecordへの依存なし）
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

  // MARK: - 計算プロパティ

  var displayedHealthPercent: Int? { Self.displayedPercentage(healthPercent) }
  var displayedNominalHealthPercent: Int? { Self.displayedPercentage(nominalHealthPercent) }
  var healthPercentText: String { Self.percentageText(displayedHealthPercent) }
  var nominalHealthPercentText: String { Self.percentageText(displayedNominalHealthPercent) }

  /// Preserve ordinary truncation and values above 100%; never invent a value
  /// when a received number cannot be represented by the integer display.
  static func displayedPercentage(_ value: Double) -> Int? {
    guard value.isFinite, value >= 0 else { return nil }
    return Int(exactly: value.rounded(.towardZero))
  }

  static func percentageText(_ value: Int?) -> String {
    value.map { "\($0)%" } ?? "—"
  }

  /// ローカライズされた診断結果
  /// iPhone側から送信された日本語テキストを、Watch側の言語設定に応じて翻訳する
  var localizedDiagnosticResult: String {
    if let diagnosticCode,
      ["diag_normal", "diag_slightly_degraded", "diag_replace_recommended"].contains(diagnosticCode)
    {
      return L10n.text(diagnosticCode)
    }
    // 日本語テキストを対応する翻訳キーにマッピング
    let key: String
    if diagnosticResult.contains("正常") || diagnosticResult.contains("Normal") {
      key = "diag_normal"
    } else if diagnosticResult.contains("やや劣化") || diagnosticResult.contains("Slightly Degraded") {
      key = "diag_slightly_degraded"
    } else if diagnosticResult.contains("交換推奨") || diagnosticResult.contains("Replace Recommended")
    {
      key = "diag_replace_recommended"
    } else {
      // マッピングできない場合は元のテキストをそのまま返す
      return diagnosticResult
    }
    return L10n.text(key)
  }

  // MARK: - イニシャライザ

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
