import AppIntents
import Foundation

#if canImport(UIKit)
  import UIKit
#endif

#if canImport(WidgetKit)
  import WidgetKit
#endif

@MainActor
enum WidgetSnapshotWriter {
  private static let queue = WidgetSnapshotWriteQueue()
  // 初回は既存ファイルにも保護属性を適用し、保存に成功するまで再試行できるようにする。
  private static var lastSnapshot: WidgetBatterySnapshot?

  static var needsInitialSync: Bool { lastSnapshot == nil && !isTestRun }

  private static let isTestRun: Bool = {
    let environment = ProcessInfo.processInfo.environment
    return environment["MOCHI_DUPLICATE_REVIEW_TEST"] == "1"
      || environment["MOCHI_STORE_SCREENSHOTS"] == "1"
      || environment["MOCHI_LAYOUT_TEST"] == "1"
  }()

  static func sync(
    records: [BatteryRecord], settings: AppSettings? = nil, language: String? = nil
  ) {
    guard !isTestRun else { return }

    queue.schedule {
      await write(records: records, settings: settings, language: language)
    }
  }

  static func flush() async {
    await queue.flush()
  }

  #if canImport(UIKit)
    static func flushForBackground() {
      guard !isTestRun else { return }
      let protection = BackgroundFlush()
      Task {
        defer { protection.end() }
        await flush()
      }
    }

    /// 期限切れと保存完了が競合しても、実行時間は一度だけ返す。
    @MainActor
    private final class BackgroundFlush {
      private var identifier = UIBackgroundTaskIdentifier.invalid

      init() {
        identifier = UIApplication.shared.beginBackgroundTask(withName: "WidgetSnapshotFlush") {
          [weak self] in self?.end()
        }
      }

      func end() {
        guard identifier != .invalid else { return }
        let active = identifier
        identifier = .invalid
        UIApplication.shared.endBackgroundTask(active)
      }
    }
  #endif

  private static func write(
    records: [BatteryRecord], settings: AppSettings?, language: String?
  ) async {
    // 参照型の記録と設定はメインアクター上で値に変換する。
    let settings = settings ?? .shared
    let language = language ?? LanguageSettings.shared.selection.rawValue
    // 分析画面と同じ異常記録を、前回値と推移の集計前に除く。
    let anomalousIDs = StaleCarryoverRecords.anomalousRegressionRecordIDs(in: records)
    let filtered = anomalousIDs.isEmpty ? records : records.filter { !anomalousIDs.contains($0.id) }
    let eligible = filtered.isEmpty ? records : filtered
    let entries: [WidgetBatterySnapshot.Entry] = eligible.map {
      (
        $0.deviceName, $0.deviceModelCode, $0.osVersion, $0.logDate, $0.cycleCount,
        $0.designCapacity, $0.nominalCapacity, $0.rawCapacity, $0.nominalHealthPercent,
        $0.healthPercent, $0.settingsDisplayPercent
      )
    }
    let source = settings.analysisDataSource.rawValue
    let accent = settings.accentColor.rawValue
    let previous = lastSnapshot
    do {
      let saved = try await Task.detached(priority: .utility) { () -> WidgetBatterySnapshot? in
        let snapshot = WidgetBatterySnapshot.build(
          from: entries, analysisDataSource: source, accentColor: accent, appLanguage: language)
        // 更新日時だけが異なる場合、初回のリロード後は書き込みも通知も省く。
        if let previous,
          previous.schemaVersion == snapshot.schemaVersion,
          previous.analysisDataSource == snapshot.analysisDataSource,
          previous.accentColor == snapshot.accentColor,
          previous.appLanguage == snapshot.appLanguage,
          previous.devices == snapshot.devices
        {
          return nil
        }
        try WidgetBatterySnapshot.save(snapshot)
        return snapshot
      }.value
      guard let saved else { return }
      lastSnapshot = saved
      MochiLogShortcuts.updateAppShortcutParameters()
      #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
      #endif
    } catch {
      print("ウィジェットのスナップショットを保存できませんでした: \(error.localizedDescription)")
    }
  }
}
