import Combine
import Foundation
import WatchConnectivity

/// iPhoneからApple Watchへデータを送信するためのWatch Connectivity Manager
/// シングルトンパターンで実装し、アプリ全体から利用可能
final class WatchConnectivityManager: NSObject, ObservableObject {
  // MARK: - シングルトン

  static let shared = WatchConnectivityManager()

  /// 画面を開いていない状態でもアプリと同じストアを参照する。
  var fallbackStoreProvider: (@MainActor () -> DataStore)?

  // MARK: - Published プロパティ

  /// Watchアプリが到達可能かどうか
  @Published private(set) var isReachable = false

  /// Watchアプリがインストールされているかどうか
  @Published private(set) var isWatchAppInstalled = false

  /// nil until WatchConnectivity has reported the OS pairing state.
  @Published private(set) var isWatchPaired: Bool?

  // MARK: - プライベートプロパティ

  /// deliveryQueue 専用のスナップショット保持状態（MainActor 分離を侵害しないよう分離）
  private nonisolated final class DeliveryState: @unchecked Sendable {
    private let lastFileDateKey = "watchLastFileSyncTimestamp"
    private(set) var pendingSnapshot: WatchRecordSnapshot<WatchBatteryRecord>?
    private var cachedRecordsData: Data?
    private var reconciledWithActivatedContext = false
    let snapshotEncoder: JSONEncoder = {
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      return encoder
    }()

    func encodedPendingRecords() throws -> Data? {
      guard let pendingSnapshot else { return nil }
      if let cachedRecordsData {
        return cachedRecordsData
      }
      let encoded = try pendingSnapshot.encodedRecordsData(using: snapshotEncoder)
      cachedRecordsData = encoded
      return encoded
    }

    func snapshotContext() throws -> [String: Any]? {
      if let pendingSnapshot, let encoded = try encodedPendingRecords() {
        return pendingSnapshot.context(
          encodedRecords: encoded,
          appLanguage: UserDefaults.standard.string(forKey: L10n.preferenceKey) ?? "system")
      }
      return nil
    }

    func replyToSyncRequest(_ replyHandler: @escaping ([String: Any]) -> Void) {
      do {
        guard let context = try snapshotContext() else {
          replyHandler(["error": "No data available"])
          return
        }
        let byteCount = WatchRecordSnapshot<WatchBatteryRecord>.payloadByteCount(in: context)
        if byteCount > WatchRecordSnapshot<WatchBatteryRecord>.inlinePayloadLimitBytes {
          // 56KB 超時は replyHandler で失敗させず transferFile で本体を送る
          if transferPendingSnapshotFile(via: .default) {
            replyHandler(["transferringFile": true])
          } else {
            replyHandler(["error": "No data available"])
          }
          return
        }
        replyHandler(context)
      } catch {
        print("[WatchConnectivity] Could not encode the current snapshot: \(error)")
        replyHandler(["error": "No data available"])
      }
    }

    /// 56KB を超える大容量スナップショットを transferFile 経由で送信する
    @discardableResult
    func transferPendingSnapshotFile(via session: WCSession) -> Bool {
      guard let pendingSnapshot, let encoded = try? encodedPendingRecords() else { return false }
      let payload: Data
      let compressed: Bool
      if let lzfse = try? (encoded as NSData).compressed(using: .lzfse) as Data,
        lzfse.count < encoded.count
      {
        payload = lzfse
        compressed = true
      } else {
        payload = encoded
        compressed = false
      }
      let fileURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("watch-snapshot-\(UUID().uuidString).bin")
      do {
        try payload.write(to: fileURL, options: .atomic)
        // 古い未完了スナップショット転送が残っていればキャンセルして最新のみ届ける
        for transfer in session.outstandingFileTransfers
        where transfer.file.metadata?["type"] as? String == "watchSnapshot" {
          transfer.cancel()
        }
        var metadata: [String: Any] = [
          "type": "watchSnapshot",
          "isSampleMode": pendingSnapshot.isSampleMode,
          "appLanguage": UserDefaults.standard.string(forKey: L10n.preferenceKey) ?? "system",
          "compressed": compressed,
        ]
        if let source = pendingSnapshot.analysisDataSource {
          metadata["analysisDataSource"] = source
        }
        if let syncDate = pendingSnapshot.syncTimestamp {
          metadata["syncDate"] = syncDate
          UserDefaults.standard.set(syncDate, forKey: lastFileDateKey)
        }
        session.transferFile(fileURL, metadata: metadata)
        print(
          "[WatchConnectivity] Transferred \(pendingSnapshot.records.count) records via transferFile (\(payload.count) bytes, compressed=\(compressed))"
        )
        return true
      } catch {
        try? FileManager.default.removeItem(at: fileURL)
        print("[WatchConnectivity] Failed to transfer snapshot file: \(error)")
        return false
      }
    }

    /// ファイル転送前と同じ件数・内容に戻っても、古いインライン送信日時は再利用しない。
    private func activatedSnapshot() -> WatchRecordSnapshot<WatchBatteryRecord>? {
      guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return nil }
      reconciledWithActivatedContext = true
      let context = WCSession.default.applicationContext
      guard let date = context["syncDate"] as? TimeInterval,
        date >= UserDefaults.standard.double(forKey: lastFileDateKey)
      else { return nil }
      return try? WatchRecordSnapshot(context: context)
    }

    @discardableResult
    func capture(_ records: [WatchBatteryRecord], isSampleMode: Bool, analysisDataSource: String) -> Bool {
      let snapshot = WatchRecordSnapshot.capture(
        records, isSampleMode: isSampleMode, analysisDataSource: analysisDataSource,
        after: pendingSnapshot ?? activatedSnapshot(), now: Date().timeIntervalSince1970)
      if let pendingSnapshot, snapshot.hasSameContent(as: pendingSnapshot) { return false }
      pendingSnapshot = snapshot
      cachedRecordsData = nil
      return true
    }

    func deliverPendingSnapshot() {
      guard WCSession.isSupported() else { return }
      let session = WCSession.default
      guard session.activationState == .activated, session.isWatchAppInstalled else { return }
      // アクティベート前に作成した分も、同じ内容の再送なら元の日時を保つ。
      if !reconciledWithActivatedContext, let pending = pendingSnapshot,
        let existing = activatedSnapshot(), pending.hasSameContent(as: existing)
      {
        pendingSnapshot = existing
      }
      do {
        guard let context = try snapshotContext() else { return }
        let byteCount = WatchRecordSnapshot<WatchBatteryRecord>.payloadByteCount(in: context)
        if byteCount > WatchRecordSnapshot<WatchBatteryRecord>.inlinePayloadLimitBytes {
          _ = transferPendingSnapshotFile(via: session)
          return
        }
        try session.updateApplicationContext(context)
        print(
          "[WatchConnectivity] Queued \(pendingSnapshot?.records.count ?? 0) records (\(byteCount) bytes)"
        )
      } catch {
        // payloadTooLarge 等の失敗時も transferFile へフォールバックして同期停止を防ぐ
        print("[WatchConnectivity] updateApplicationContext failed (\(error)); falling back to transferFile")
        _ = transferPendingSnapshotFile(via: session)
      }
    }
  }

  private var session: WCSession?
  nonisolated private let deliveryQueue = DispatchQueue(
    label: "net.ryuya-dev.MochiLog.watch-delivery", qos: .utility)
  nonisolated private let deliveryState = DeliveryState()

  // MARK: - 初期化

  private override init() {
    super.init()
  }

  // MARK: - セッション管理

  /// Watch Connectivityセッションを開始
  func startSession() {
    guard WCSession.isSupported() else {
      isWatchPaired = false
      print("[WatchConnectivity] WCSessionはこのデバイスでサポートされていません")
      return
    }

    session = WCSession.default
    session?.delegate = self
    session?.activate()
    print("[WatchConnectivity] セッションをアクティベート中...")
  }

  /// サンプル表示中は手動同期でも実データを送らない。
  private func fallbackSnapshot() -> (
    records: [WatchBatteryRecord], isSampleMode: Bool, analysisDataSource: String
  ) {
    let settings = AppSettings.shared
    let sample = settings.showingSampleData
    let source = settings.analysisDataSource.rawValue
    let records: [BatteryRecord]
    if sample {
      records = SampleDataProvider.generateSampleRecords()
    } else {
      let store = fallbackStoreProvider?() ?? DataStore.create(
        iCloudEnabled: AppDistribution.supportsICloudSync && settings.iCloudSyncEnabled)
      records = store.recordsDescending
    }
    return (records.map { WatchBatteryRecord(from: $0, analysisDataSource: source) }, sample, source)
  }

  /// 通常送信と手動同期のエンコードと転送を同じ直列キューで行う。
  func sendRecordsToWatch(
    _ records: [BatteryRecord],
    isSampleMode: Bool,
    analysisDataSource: String
  ) {
    let watchRecords = records.map { WatchBatteryRecord(from: $0, analysisDataSource: analysisDataSource) }
    let state = deliveryState
    deliveryQueue.async {
      if state.capture(watchRecords, isSampleMode: isSampleMode, analysisDataSource: analysisDataSource) {
        state.deliverPendingSnapshot()
      }
    }
  }

  /// Retry the latest snapshot after session activation, installation or language changes.
  func resendLatestSnapshot() {
    let state = deliveryState
    deliveryQueue.async { state.deliverPendingSnapshot() }
  }
}

// MARK: - WCSessionDelegate

extension WatchConnectivityManager: WCSessionDelegate {
  nonisolated func session(
    _ session: WCSession,
    activationDidCompleteWith activationState: WCSessionActivationState,
    error: Error?
  ) {
    Task { @MainActor in
      if let error = error {
        print("[WatchConnectivity] アクティベーション失敗: \(error)")
        return
      }

      switch activationState {
      case .activated:
        print("[WatchConnectivity] セッションがアクティベートされました")
        if isWatchPaired != session.isPaired { isWatchPaired = session.isPaired }
        if isWatchAppInstalled != session.isWatchAppInstalled {
          isWatchAppInstalled = session.isWatchAppInstalled
        }
        if isReachable != session.isReachable { isReachable = session.isReachable }
        resendLatestSnapshot()
      case .inactive:
        print("[WatchConnectivity] セッションが非アクティブです")
      case .notActivated:
        print("[WatchConnectivity] セッションがアクティベートされていません")
      @unknown default:
        break
      }
    }
  }

  nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
    Task { @MainActor in isWatchPaired = nil }
    print("[WatchConnectivity] セッションが非アクティブになりました")
  }

  nonisolated func sessionDidDeactivate(_ session: WCSession) {
    print("[WatchConnectivity] セッションが非アクティブ化されました")
    // 再アクティベート
    Task { @MainActor in
      self.isWatchPaired = nil
      self.session?.activate()
    }
  }

  nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
    Task { @MainActor in
      if isReachable != session.isReachable { isReachable = session.isReachable }
      if session.isReachable { resendLatestSnapshot() }
      print("[WatchConnectivity] 到達可能性が変更されました: \(session.isReachable)")
    }
  }

  nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
    Task { @MainActor in
      if isWatchPaired != session.isPaired { isWatchPaired = session.isPaired }
      if isWatchAppInstalled != session.isWatchAppInstalled {
        isWatchAppInstalled = session.isWatchAppInstalled
      }
      resendLatestSnapshot()
      print("[WatchConnectivity] Watchアプリのインストール状態が変更されました: \(session.isWatchAppInstalled)")
    }
  }

  /// 一時転送ファイルの送信完了・失敗時に一時ファイルを削除する
  nonisolated func session(
    _ session: WCSession,
    didFinish fileTransfer: WCSessionFileTransfer,
    error: Error?
  ) {
    try? FileManager.default.removeItem(at: fileTransfer.file.fileURL)
    if let error {
      print("[WatchConnectivity] File transfer failed: \(error)")
    }
  }

  /// Watchからメッセージを受信（返信ハンドラー付き）
  nonisolated func session(
    _ session: WCSession,
    didReceiveMessage message: [String: Any],
    replyHandler: @escaping ([String: Any]) -> Void
  ) {
    print("[WatchConnectivity] Watch側からメッセージを受信しました")

    guard message["request"] as? String == "syncRecords" else {
      replyHandler(["status": "ok"])
      return
    }

    let state = deliveryState
    let queue = deliveryQueue
    queue.async {
      if state.pendingSnapshot != nil {
        state.replyToSyncRequest(replyHandler)
        return
      }
      // 画面が未生成のコールド起動では、古い送信済みコンテキストに頼らずストアから取得する。
      Task { @MainActor in
        let snapshot = self.fallbackSnapshot()
        queue.async {
          // 取得中に通常の送信が始まった場合は、そちらを優先する。
          if state.pendingSnapshot == nil {
            state.capture(
              snapshot.records, isSampleMode: snapshot.isSampleMode,
              analysisDataSource: snapshot.analysisDataSource)
          }
          state.replyToSyncRequest(replyHandler)
        }
      }
    }
  }
}
