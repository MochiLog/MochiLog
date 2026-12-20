import Combine
import Foundation
import WatchConnectivity

/// iPhoneからApple Watchへデータを送信するためのWatch Connectivity Manager
/// シングルトンパターンで実装し、アプリ全体から利用可能
final class WatchConnectivityManager: NSObject, ObservableObject {
  // MARK: - シングルトン

  static let shared = WatchConnectivityManager()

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
    var pendingSnapshot: WatchRecordSnapshot<WatchBatteryRecord>?
    var cachedRecordsData: Data?
    var reconciledWithActivatedContext = false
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

    func snapshotContext(fallbackSession: WCSession? = nil) throws -> [String: Any]? {
      if let pendingSnapshot, let encoded = try encodedPendingRecords() {
        return pendingSnapshot.context(
          encodedRecords: encoded,
          appLanguage: UserDefaults.standard.string(forKey: L10n.preferenceKey) ?? "system")
      }
      // バックグラウンド起動直後など DataStore 未構築時は、前回送信済みの applicationContext をフォールバック返却する
      if let context = fallbackSession?.applicationContext,
        context["records"] is Data || context["recordsLZFSE"] is Data
      {
        return context
      }
      return nil
    }

    /// 65KB を超える大容量スナップショットを transferFile 経由で送信する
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

    /// WCSession アクティベート完了後に既存 applicationContext と同一内容なら元の syncTimestamp を引き継ぐ
    func reconcileWithActivatedSession(_ session: WCSession) {
      guard !reconciledWithActivatedContext else { return }
      reconciledWithActivatedContext = true
      guard let pending = pendingSnapshot,
        let existing = try? WatchRecordSnapshot<WatchBatteryRecord>(
          context: session.applicationContext),
        existing.syncTimestamp != nil,
        pending.hasSameContent(as: existing)
      else { return }
      pendingSnapshot = existing
    }

    func deliverPendingSnapshot() {
      guard WCSession.isSupported() else { return }
      let session = WCSession.default
      guard session.activationState == .activated, session.isWatchAppInstalled else { return }
      reconcileWithActivatedSession(session)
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

  /// Capture the published record contents in source order. Encoding and transfer
  /// share one serial queue with manual replies.
  func sendRecordsToWatch(
    _ records: [BatteryRecord],
    isSampleMode: Bool,
    analysisDataSource: String = AppSettings.shared.analysisDataSource.rawValue
  ) {
    let watchRecords = records.map { WatchBatteryRecord(from: $0) }
    let state = deliveryState
    deliveryQueue.async {
      // 未アクティベート時に空の applicationContext を参照して毎回 syncTimestamp が更新されるのを防ぐ
      let existingContext: [String: Any]
      if WCSession.isSupported(), WCSession.default.activationState == .activated {
        existingContext = WCSession.default.applicationContext
        state.reconciledWithActivatedContext = true
      } else {
        existingContext = [:]
      }
      let previous =
        state.pendingSnapshot
        ?? (try? WatchRecordSnapshot<WatchBatteryRecord>(context: existingContext))
      let snapshot = WatchRecordSnapshot.capture(
        watchRecords,
        isSampleMode: isSampleMode,
        analysisDataSource: analysisDataSource,
        after: previous,
        now: Date().timeIntervalSince1970
      )
      if let pending = state.pendingSnapshot, snapshot.hasSameContent(as: pending) { return }
      state.pendingSnapshot = snapshot
      state.cachedRecordsData = nil
      state.deliverPendingSnapshot()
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
    deliveryQueue.async {
      let session = WCSession.default
      do {
        guard let context = try state.snapshotContext(fallbackSession: session) else {
          replyHandler(["error": "No data available"])
          return
        }
        let byteCount = WatchRecordSnapshot<WatchBatteryRecord>.payloadByteCount(in: context)
        if byteCount > WatchRecordSnapshot<WatchBatteryRecord>.inlinePayloadLimitBytes {
          // 65KB 超時は replyHandler で失敗させず transferFile で本体を送る
          if state.transferPendingSnapshotFile(via: session) {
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
  }
}
