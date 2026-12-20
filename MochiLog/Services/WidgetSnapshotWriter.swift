import Foundation

#if canImport(WidgetKit)
  import WidgetKit
#endif

@MainActor
enum WidgetSnapshotWriter {
  // 起動後の初回だけ前回の保存内容を読み、以後は書き込み成功時に更新する。
  private static var lastSnapshot = WidgetBatterySnapshot.load()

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

    // 既定値はメインアクター上で設定の最新値から取得する。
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
    let snapshot = WidgetBatterySnapshot.build(
      from: entries, analysisDataSource: settings.analysisDataSource.rawValue,
      accentColor: settings.accentColor.rawValue, appLanguage: language)
    if let lastSnapshot,
      lastSnapshot.schemaVersion == snapshot.schemaVersion,
      lastSnapshot.analysisDataSource == snapshot.analysisDataSource,
      lastSnapshot.accentColor == snapshot.accentColor,
      lastSnapshot.appLanguage == snapshot.appLanguage,
      lastSnapshot.devices == snapshot.devices
    {
      return
    }

    do {
      try WidgetBatterySnapshot.save(snapshot)
      lastSnapshot = snapshot
      #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
      #endif
    } catch {
      print("ウィジェットのスナップショットを保存できませんでした: \(error.localizedDescription)")
    }
  }
}
