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
    let snapshotEncoder: JSONEncoder = {
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      return encoder
    }()

    func snapshotContext(fallbackSession: WCSession? = nil) throws -> [String: Any]? {
      if let pendingSnapshot {
        let encoded: Data
        if let cachedRecordsData {
          encoded = cachedRecordsData
        } else {
          encoded = try pendingSnapshot.encodedRecordsData(using: snapshotEncoder)
          cachedRecordsData = encoded
        }
        return pendingSnapshot.context(
          encodedRecords: encoded,
          appLanguage: UserDefaults.standard.string(forKey: L10n.preferenceKey) ?? "system")
      }
      // バックグラウンド起動直後など DataStore 未構築時は、前回送信済みの applicationContext をフォールバック返却する
      if let context = fallbackSession?.applicationContext, context["records"] is Data {
        return context
      }
      return nil
    }

    func deliverPendingSnapshot() {
      guard WCSession.isSupported() else { return }
      let session = WCSession.default
      guard session.activationState == .activated, session.isWatchAppInstalled else { return }
      do {
        guard let context = try snapshotContext() else { return }
        try session.updateApplicationContext(context)
        print("[WatchConnectivity] Queued \(pendingSnapshot?.records.count ?? 0) records")
      } catch {
        print("[WatchConnectivity] Failed to send records: \(error)")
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
  func sendRecordsToWatch(_ records: [BatteryRecord], isSampleMode: Bool) {
    let watchRecords = records.map { WatchBatteryRecord(from: $0) }
    let state = deliveryState
    deliveryQueue.async {
      let existingContext = WCSession.isSupported() ? WCSession.default.applicationContext : [:]
      let previous =
        state.pendingSnapshot
        ?? (try? WatchRecordSnapshot<WatchBatteryRecord>(context: existingContext))
      let snapshot = WatchRecordSnapshot.capture(
        watchRecords, isSampleMode: isSampleMode, after: previous,
        now: Date().timeIntervalSince1970)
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
      do {
        // applicationContext is only the last submitted payload. Reply with the
        // current snapshot when available, or fall back to the last submitted context
        // if the iPhone app was launched in the background before UI setup.
        replyHandler(
          try state.snapshotContext(fallbackSession: session) ?? ["error": "No data available"])
      } catch {
        print("[WatchConnectivity] Could not encode the current snapshot: \(error)")
        replyHandler(["error": "No data available"])
      }
    }
  }
}
