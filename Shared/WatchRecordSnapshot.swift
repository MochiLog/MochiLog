import Foundation

/// The record list and its capture time travel together over both WatchConnectivity paths.
nonisolated struct WatchRecordSnapshot<Record: Codable & Equatable>: Codable {
  /// applicationContext / sendMessage へ安全に収める圧縮閾値（WatchConnectivity 上限 65KB に余裕を持たせる）
  static var compressionThresholdBytes: Int { 40_000 }
  /// applicationContext / sendMessage 送信を許可する最大ペイロードサイズ（超過時は transferFile へフォールバック）
  static var inlinePayloadLimitBytes: Int { 56_000 }

  let records: [Record]
  let isSampleMode: Bool
  let syncTimestamp: TimeInterval?
  let analysisDataSource: String?
  let appLanguage: String?

  init(
    records: [Record],
    isSampleMode: Bool,
    syncTimestamp: TimeInterval?,
    analysisDataSource: String? = nil,
    appLanguage: String? = nil
  ) {
    self.records = records
    self.isSampleMode = isSampleMode
    self.syncTimestamp = syncTimestamp
    self.analysisDataSource = analysisDataSource
    self.appLanguage = appLanguage
  }

  init(context: [String: Any]) throws {
    let rawData: Data
    if let compressed = context["recordsLZFSE"] as? Data {
      rawData = try (compressed as NSData).decompressed(using: .lzfse) as Data
    } else if let data = context["records"] as? Data {
      rawData = data
    } else {
      throw CocoaError(.coderValueNotFound)
    }
    try self.init(
      rawRecordsData: rawData,
      isSampleMode: context["isSampleMode"] as? Bool ?? false,
      syncTimestamp: (context["syncDate"] as? TimeInterval).flatMap { $0.isFinite ? $0 : nil },
      analysisDataSource: context["analysisDataSource"] as? String,
      appLanguage: context["appLanguage"] as? String
    )
  }

  init(
    rawRecordsData: Data,
    isSampleMode: Bool,
    syncTimestamp: TimeInterval?,
    analysisDataSource: String? = nil,
    appLanguage: String? = nil
  ) throws {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    self.records = try decoder.decode([Record].self, from: rawRecordsData)
    self.isSampleMode = isSampleMode
    self.syncTimestamp = syncTimestamp
    self.analysisDataSource = analysisDataSource
    self.appLanguage = appLanguage
  }

  func encodedRecordsData(using encoder: JSONEncoder? = nil) throws -> Data {
    let resolvedEncoder: JSONEncoder
    if let encoder {
      resolvedEncoder = encoder
    } else {
      let created = JSONEncoder()
      created.dateEncodingStrategy = .iso8601
      resolvedEncoder = created
    }
    return try resolvedEncoder.encode(records)
  }

  func context(encodedRecords: Data, appLanguage: String) -> [String: Any] {
    var context: [String: Any] = [
      "isSampleMode": isSampleMode,
      "appLanguage": appLanguage,
    ]
    // 大容量ペイロードは LZFSE 圧縮して 65KB 上限超過を回避する
    if encodedRecords.count > Self.compressionThresholdBytes,
      let compressed = try? (encodedRecords as NSData).compressed(using: .lzfse) as Data,
      compressed.count < encodedRecords.count
    {
      context["recordsLZFSE"] = compressed
    } else {
      context["records"] = encodedRecords
    }
    if let analysisDataSource {
      context["analysisDataSource"] = analysisDataSource
    }
    context["syncDate"] = syncTimestamp
    return context
  }

  func context(appLanguage: String) throws -> [String: Any] {
    context(encodedRecords: try encodedRecordsData(), appLanguage: appLanguage)
  }

  /// コンテキスト内のレコード実データサイズ（圧縮後または生データ）を返す
  static func payloadByteCount(in context: [String: Any]) -> Int {
    if let compressed = context["recordsLZFSE"] as? Data {
      return compressed.count
    }
    if let raw = context["records"] as? Data {
      return raw.count
    }
    return 0
  }

  func hasSameContent(as other: Self) -> Bool {
    isSampleMode == other.isSampleMode
      && analysisDataSource == other.analysisDataSource
      && records == other.records
  }

  /// A resend (including one after restarting the iPhone app) keeps its capture time.
  static func capture(
    _ records: [Record],
    isSampleMode: Bool,
    analysisDataSource: String? = nil,
    after previous: Self?,
    now: TimeInterval
  ) -> Self {
    let candidate = Self(
      records: records,
      isSampleMode: isSampleMode,
      syncTimestamp: now,
      analysisDataSource: analysisDataSource
    )
    guard let previous else { return candidate }
    if previous.syncTimestamp != nil && candidate.hasSameContent(as: previous) { return previous }
    let nextTimestamp = previous.syncTimestamp.map { max(now, $0 + 0.001) } ?? now
    return Self(
      records: records,
      isSampleMode: isSampleMode,
      syncTimestamp: nextTimestamp,
      analysisDataSource: analysisDataSource
    )
  }

  /// Late replies or cached contexts cannot replace a newer Watch snapshot.
  func canFollow(_ previous: Self?) -> Bool {
    guard let previous, let last = previous.syncTimestamp else { return true }
    guard let syncTimestamp else { return false }
    return syncTimestamp > last || (syncTimestamp == last && hasSameContent(as: previous))
  }
}
