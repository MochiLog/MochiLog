import Foundation
import WatchConnectivity

typealias Snapshot = WatchRecordSnapshot<WatchBatteryRecord>

nonisolated enum L10n {
  static let preferenceKey = "WatchConnectivityTests.language"
  static func text(_ key: String) -> String { key }
  static func string(_ key: String) -> String { key }
  static func string(_ key: String.LocalizationValue, table: String) -> String {
    String(localized: key)
  }
}

#if WATCH_RECEIVER
  enum AppLanguage: String { case system, ja, en }
  final class LanguageSettings {
    static let shared = LanguageSettings()
    var selection = AppLanguage.ja
  }
  struct DeviceGroup {
    let name: String
    let latestHealth: Int?
    let latestCycleCount: Int
    let records: [WatchBatteryRecord]
  }
#else
  struct BatteryRecord {
    let id = UUID()
    let deviceName = "Test"
    let logDate = Date(timeIntervalSince1970: 1_797_552_000)
    let cycleCount = 42
    let nominalHealthPercent = 95.0
    let healthPercent = 70.0
  }
  struct AppSettings {
    enum Source: String { case actual, nominal }
    static let shared = Self()
    let showingSampleData = false
    let analysisDataSource = Source.actual
    let iCloudSyncEnabled = false
  }
  enum AppDistribution { static let supportsICloudSync = false }
  enum SampleDataProvider { static func generateSampleRecords() -> [BatteryRecord] { [] } }
  struct DataStore {
    let recordsDescending: [BatteryRecord]
    static func create(iCloudEnabled: Bool) -> Self { Self(recordsDescending: [BatteryRecord()]) }
  }
#endif

@main
struct WatchConnectivityTests {
  static let folder = URL(fileURLWithPath: CommandLine.arguments[1])
  static let payload = folder.appendingPathComponent("snapshot.bin")
  static let metadata = folder.appendingPathComponent("metadata.plist")
  static let session = WCSession.default

  #if WATCH_RECEIVER
    // デリゲートがメインアクターに渡した処理の完了を待つ。
    static func drain() async {
      await Task { @MainActor in }.value
    }

    static func main() async throws {
      let cache = folder.appendingPathComponent("Application Support/watch_snapshot_cache.json")
      let manager = WatchConnectivityManager(cacheURL: cache)
      manager.startSession()
      manager.requestDataFromiPhone()
      await drain()
      precondition(manager.isSyncing && manager.syncError == nil)
      let info =
        try PropertyListSerialization.propertyList(
          from: Data(contentsOf: metadata), format: nil) as! [String: Any]
      let file = WCSessionFile(fileURL: payload, metadata: info)
      manager.session(session, didReceive: file)
      await drain()
      precondition(manager.records.count == 3000 && !manager.isSyncing && manager.syncError == nil)
      let timestamp = manager.lastSyncDate!.timeIntervalSince1970
      let old = Snapshot(records: [], isSampleMode: true, syncTimestamp: timestamp - 1)
      session.receivedApplicationContext = try old.context(appLanguage: "ja")
      LanguageSettings.shared.selection = .ja
      let restored = WatchConnectivityManager(cacheURL: cache)
      precondition(
        restored.records == manager.records && restored.lastSyncDate == manager.lastSyncDate)
      restored.session(session, activationDidCompleteWith: .activated, error: nil)
      await drain()
      precondition(!restored.isSampleMode && restored.analysisDataSource == "actual")
      precondition(
        LanguageSettings.shared.selection == .system
          && restored.groupedDevices.first?.latestHealth == 70)

      // 記録数が減った後に古いファイルが再着しても、削除前の記録を復活させない。
      let small = Snapshot(
        records: [manager.records[0]], isSampleMode: true,
        syncTimestamp: timestamp + 1, analysisDataSource: "nominal")
      restored.session(session, didReceiveApplicationContext: try small.context(appLanguage: "en"))
      await drain()
      restored.session(session, didReceive: file)
      await drain()
      let reduced = WatchConnectivityManager(cacheURL: cache)
      precondition(
        reduced.records == small.records && reduced.isSampleMode
          && reduced.analysisDataSource == "nominal")
      precondition(LanguageSettings.shared.selection == .en)
      let cleared = Snapshot(records: [], isSampleMode: false, syncTimestamp: timestamp + 2)
      reduced.session(session, didReceiveMessage: try cleared.context(appLanguage: "ja"))
      await drain()
      precondition(WatchConnectivityManager(cacheURL: cache).records.isEmpty)

      let newest = Snapshot(
        records: small.records, isSampleMode: false, syncTimestamp: timestamp + 3)
      session.receivedApplicationContext = try newest.context(appLanguage: "en")
      precondition(WatchConnectivityManager(cacheURL: cache).records == newest.records)
      session.receivedApplicationContext = [:]
      precondition(WatchConnectivityManager(cacheURL: cache).records == newest.records)

      let timeout = WatchConnectivityManager(
        cacheURL: cache, fileTimeoutDuration: .milliseconds(10))
      timeout.startSession()
      timeout.requestDataFromiPhone()
      try await Task.sleep(for: .milliseconds(100))
      precondition(!timeout.isSyncing && timeout.syncError != nil)
      try FileManager.default.removeItem(at: payload)
      manager.requestDataFromiPhone()
      await drain()
      manager.session(session, didReceive: file)
      await drain()
      precondition(!manager.isSyncing && manager.syncError == "watch_load_failed")
      print("PASS: Watch のファイル待機、失敗、期限切れ、再起動、縮小、遅延到着")
    }
  #else
    static func request() async -> [String: Any] {
      await withCheckedContinuation { continuation in
        WatchConnectivityManager.shared.session(
          session, didReceiveMessage: ["request": "syncRecords"]
        ) {
          continuation.resume(returning: $0)
        }
      }
    }

    static func main() async throws {
      let manager = WatchConnectivityManager.shared
      let fileDateKey = "watchLastFileSyncTimestamp"
      let prior = UserDefaults.standard.object(forKey: fileDateKey)
      defer { UserDefaults.standard.set(prior, forKey: fileDateKey) }
      if CommandLine.arguments.contains("--shrink") {
        // ファイル転送後に再起動し、転送前と同じ空のリストに戻った場合も日時を進める。
        UserDefaults.standard.set(200.0, forKey: fileDateKey)
        let old = Snapshot(
          records: [], isSampleMode: false, syncTimestamp: 100, analysisDataSource: "actual")
        session.applicationContext = try old.context(appLanguage: "system")
        manager.sendRecordsToWatch([], isSampleMode: false, analysisDataSource: "actual")
        let cleared = try Snapshot(context: await request())
        precondition(cleared.records.isEmpty && (cleared.syncTimestamp ?? 0) > 200)
        return
      }
      if CommandLine.arguments.contains("--unregistered") {
        let snapshot = try Snapshot(context: await request())
        precondition(snapshot.records.count == 1 && snapshot.analysisDataSource == "actual")
        return
      }
      let records = (0..<3000).map { _ in BatteryRecord() }
      manager.fallbackStoreProvider = { DataStore(recordsDescending: records) }
      let reply = await request()
      precondition(reply["transferringFile"] as? Bool == true)
      let transfer = session.outstandingFileTransfers[0]
      precondition(
        UserDefaults.standard.double(forKey: fileDateKey) == transfer.file.metadata?["syncDate"]
          as? Double)
      let url = transfer.file.fileURL
      defer { manager.session(session, didFinish: transfer, error: nil) }
      let data = try Data(contentsOf: url)
      precondition(data.count > Snapshot.inlinePayloadLimitBytes)
      try data.write(to: payload)
      try PropertyListSerialization.data(
        fromPropertyList: transfer.file.metadata!, format: .binary, options: 0
      ).write(to: metadata)

      // 通知直後で設定値がまだ actual のときも、送信データと診断は新しい nominal に揃える。
      manager.sendRecordsToWatch([records[0]], isSampleMode: true, analysisDataSource: "nominal")
      let inline = try Snapshot(context: await request())
      precondition(inline.isSampleMode && inline.analysisDataSource == "nominal")
      precondition(inline.records.count == 1 && inline.records[0].diagnosticCode == "diag_normal")
      print("PASS: iPhone のコールド起動でのファイル送信と分析基準の変更")
    }
  #endif
}
