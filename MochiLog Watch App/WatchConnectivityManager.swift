import Combine
import Foundation
import WatchConnectivity

/// Apple Watch側でiPhoneからのデータを受信するためのWatch Connectivity Manager
final class WatchConnectivityManager: NSObject, ObservableObject {
  // MARK: - シングルトン

  static let shared = WatchConnectivityManager(
    cacheURL: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("watch_snapshot_cache.json"))

  // MARK: - Published プロパティ

  /// iPhoneアプリが到達可能かどうか
  @Published private(set) var isReachable = false

  /// 受信したバッテリーレコード（降順ソート済み）
  @Published private(set) var records: [WatchBatteryRecord] = []

  /// デバイスごとに事前グルーピングされたレコード
  @Published private(set) var groupedDevices: [DeviceGroup] = []

  /// 最後の同期日時
  @Published private(set) var lastSyncDate: Date?

  /// 同期エラーメッセージ
  @Published private(set) var syncError: String?

  /// 同期中かどうか
  @Published private(set) var isSyncing = false

  /// サンプルモードかどうか（iPhone側の設定を同期）
  @Published private(set) var isSampleMode = false

  /// iPhone側の分析基準（"nominal" または "actual"）
  @Published private(set) var analysisDataSource: String = "nominal"

  /// 現在の分析基準に応じた表示用ヘルスパーセントを返す
  func displayedHealth(for record: WatchBatteryRecord) -> Int? {
    analysisDataSource == "actual"
      ? record.displayedHealthPercent : record.displayedNominalHealthPercent
  }

  /// 現在の分析基準に応じた表示用ヘルステキストを返す
  func displayedHealthText(for record: WatchBatteryRecord) -> String {
    WatchBatteryRecord.percentageText(displayedHealth(for: record))
  }

  // MARK: - プライベートプロパティ

  private var session: WCSession?
  private typealias Snapshot = WatchRecordSnapshot<WatchBatteryRecord>
  private var receivedSnapshot: Snapshot?
  private let cacheURL: URL
  private let fileTimeoutDuration: Duration
  private var fileTimeout: Task<Void, Never>?

  // MARK: - 初期化

  init(cacheURL: URL, fileTimeoutDuration: Duration = .seconds(20)) {
    self.cacheURL = cacheURL
    self.fileTimeoutDuration = fileTimeoutDuration
    super.init()
    restoreSnapshot()
  }

  private func restoreSnapshot() {
    let cached = (try? Data(contentsOf: cacheURL)).flatMap {
      try? JSONDecoder().decode(Snapshot.self, from: $0)
    }
    if WCSession.isSupported(), WCSession.default.activationState == .activated,
      let inline = try? Snapshot(context: WCSession.default.receivedApplicationContext),
      inline.canFollow(cached)
    {
      applySnapshot(inline)
    } else if let cached {
      applySnapshot(cached, persist: false)
    }
  }

  // MARK: - セッション管理

  private var hasStartedSession = false

  /// Watch Connectivityセッションを開始
  func startSession() {
    guard !hasStartedSession else { return }
    hasStartedSession = true
    #if DEBUG && targetEnvironment(simulator)
      if ProcessInfo.processInfo.environment["MOCHI_STORE_SCREENSHOTS"] == "1" {
        // Same Codable payload as WatchConnectivity, supplied by the screenshot script.
        // Keep asynchronous sync from replacing the fixture midway through a capture.
        do {
          let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("store-screenshot-records.json")
          let decoder = JSONDecoder()
          decoder.dateDecodingStrategy = .iso8601
          let decoded = try decoder.decode([WatchBatteryRecord].self, from: Data(contentsOf: file))
            .sorted { $0.logDate > $1.logDate }
          records = decoded
          groupedDevices = Self.buildGroupedDevices(
            fromSortedRecords: decoded, analysisDataSource: analysisDataSource)
          isSampleMode = true
        } catch { print("Screenshot fixture load failed: \(error)") }
        return
      }
    #endif
    guard WCSession.isSupported() else {
      print("[WatchConnectivity] WCSessionはこのデバイスでサポートされていません")
      return
    }

    session = WCSession.default
    session?.delegate = self
    session?.activate()
    print("[WatchConnectivity] セッションをアクティベート中...")
  }

  // MARK: - データ取得

  /// iPhoneにデータ更新をリクエスト
  func requestDataFromiPhone() {
    guard let session = session,
      session.activationState == .activated,
      session.isReachable
    else {
      syncError = L10n.string("watch_connection_failed")
      return
    }

    // 既に同期中の場合は何もしない
    guard !isSyncing else { return }

    isSyncing = true
    syncError = nil

    session.sendMessage(
      ["request": "syncRecords"],
      replyHandler: { [weak self] reply in
        Task { @MainActor in
          guard let self, self.isSyncing else { return }
          if reply["transferringFile"] as? Bool == true {
            // 返信は転送開始の通知だけなので、ファイルの適用まで同期中を維持する。
            let duration = self.fileTimeoutDuration
            self.fileTimeout = Task { @MainActor [weak self] in
              do { try await Task.sleep(for: duration) } catch { return }
              self?.finishSync()
              self?.syncError = L10n.string("watch_connection_failed")
            }
            return
          }
          self.handleReceivedData(reply)
          self.finishSync()
        }
      },
      errorHandler: { [weak self] error in
        Task { @MainActor in
          self?.finishSync()
          self?.syncError = String(
            format: L10n.string("watch_sync_error"), error.localizedDescription)
          print("[WatchConnectivity] データリクエストエラー: \(error)")
        }
      }
    )
  }

  // MARK: - データ処理

  private func finishSync() {
    fileTimeout?.cancel()
    fileTimeout = nil
    isSyncing = false
  }

  /// 受信したデータを処理
  private func handleReceivedData(_ data: [String: Any]) {
    if data["error"] != nil {
      syncError = L10n.string("watch_no_data")
      return
    }
    guard !data.isEmpty else { return } // No cached context on the first activation.

    do {
      try applySnapshot(Snapshot(context: data))
    } catch {
      syncError = L10n.string("watch_load_failed")
      print("[WatchConnectivity] データのデコードに失敗: \(error)")
    }
  }

  private func applySnapshot(_ snapshot: Snapshot, persist: Bool = true) {
    guard snapshot.canFollow(receivedSnapshot) else {
      print("[WatchConnectivity] Ignored a superseded record snapshot")
      return
    }
    let unchanged = receivedSnapshot.map { snapshot.hasSameContent(as: $0) } ?? false
    syncError = nil
    if persist {
      do {
        try FileManager.default.createDirectory(
          at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: cacheURL, options: .atomic)
      } catch {
        syncError = String(format: L10n.string("watch_sync_error"), error.localizedDescription)
        print("[WatchConnectivity] キャッシュの保存に失敗: \(error)")
      }
    }
    receivedSnapshot = snapshot
    lastSyncDate = snapshot.syncTimestamp.map { Date(timeIntervalSince1970: $0) }
    let resolvedSource = snapshot.analysisDataSource ?? "nominal"
    if !unchanged || analysisDataSource != resolvedSource {
      analysisDataSource = resolvedSource
      let sorted = snapshot.records.sorted { $0.logDate > $1.logDate }
      records = sorted
      groupedDevices = Self.buildGroupedDevices(
        fromSortedRecords: sorted, analysisDataSource: resolvedSource)
      isSampleMode = snapshot.isSampleMode
      print("[WatchConnectivity] Applied \(snapshot.records.count) records (source=\(resolvedSource))")
    }
    if let language = snapshot.appLanguage,
      let selection = AppLanguage(rawValue: language),
      LanguageSettings.shared.selection != selection
    {
      LanguageSettings.shared.selection = selection
    }
  }

  /// 降順ソート済みレコードからデバイス別グループを1回で構築する
  private static func buildGroupedDevices(
    fromSortedRecords sortedRecords: [WatchBatteryRecord],
    analysisDataSource: String
  ) -> [DeviceGroup] {
    let grouped = Dictionary(grouping: sortedRecords) { $0.deviceName }
    return grouped.compactMap { name, deviceRecords in
      guard let latestRecord = deviceRecords.first else { return nil }
      let latestHealth =
        analysisDataSource == "actual"
        ? latestRecord.displayedHealthPercent : latestRecord.displayedNominalHealthPercent
      return DeviceGroup(
        name: name,
        latestHealth: latestHealth,
        latestCycleCount: latestRecord.cycleCount,
        records: deviceRecords
      )
    }.sorted { $0.name < $1.name }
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
        syncError = String(
          format: L10n.string("watch_sync_error"), error.localizedDescription)
        print("[WatchConnectivity] アクティベーション失敗: \(error)")
        return
      }

      switch activationState {
      case .activated:
        print("[WatchConnectivity] セッションがアクティベートされました")
        if isReachable != session.isReachable { isReachable = session.isReachable }
        // ファイルとインラインのどちらが後着しても、古いスナップショットには戻さない。
        restoreSnapshot()
      case .inactive:
        print("[WatchConnectivity] セッションが非アクティブです")
      case .notActivated:
        print("[WatchConnectivity] セッションがアクティベートされていません")
      @unknown default:
        break
      }
    }
  }

  nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
    Task { @MainActor in
      if isReachable != session.isReachable { isReachable = session.isReachable }
      print("[WatchConnectivity] 到達可能性が変更されました: \(session.isReachable)")
    }
  }

  /// Application Contextを受信したとき
  nonisolated func session(
    _ session: WCSession,
    didReceiveApplicationContext applicationContext: [String: Any]
  ) {
    Task { @MainActor in
      print("[WatchConnectivity] Application Contextを受信しました")
      handleReceivedData(applicationContext)
    }
  }

  /// メッセージを受信したとき
  nonisolated func session(
    _ session: WCSession,
    didReceiveMessage message: [String: Any]
  ) {
    Task { @MainActor in
      print("[WatchConnectivity] メッセージを受信しました")
      handleReceivedData(message)
    }
  }

  /// 大容量スナップショットファイルを受信したとき（リターン後にOSが一時ファイルを削除するため同期読み込みする）
  nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
    let metadata = file.metadata ?? [:]
    guard metadata["type"] as? String == "watchSnapshot" else { return }
    let payload = try? Data(contentsOf: file.fileURL)
    Task { @MainActor in
      defer { finishSync() }
      guard let payload else {
        syncError = L10n.string("watch_load_failed")
        return
      }
      // ファイルもインラインと同じ復号・鮮度判定・保存経路に通す。
      var context = metadata
      context[metadata["compressed"] as? Bool == true ? "recordsLZFSE" : "records"] = payload
      handleReceivedData(context)
    }
  }

  /// メッセージを受信したとき（返信ハンドラー付き）
  nonisolated func session(
    _ session: WCSession,
    didReceiveMessage message: [String: Any],
    replyHandler: @escaping ([String: Any]) -> Void
  ) {
    Task { @MainActor in
      print("[WatchConnectivity] メッセージを受信しました（返信ハンドラー付き）")
      handleReceivedData(message)
      replyHandler(["status": "received"])
    }
  }
}
