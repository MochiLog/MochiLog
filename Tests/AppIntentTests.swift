import AppIntents
import Foundation

// 実際の画面を開かずに遷移先を検証する。
@MainActor enum MainTabView {
  enum AppTab { case home, analytics, settings }
  static var selected: AppTab?
  static func open(_ tab: AppTab) { selected = tab }
}

// 引数なしの読み込みは、一時ディレクトリ内のテストデータだけを参照する。
nonisolated extension WidgetBatterySnapshot {
  static var testDirectory: URL { URL(fileURLWithPath: CommandLine.arguments[1]) }
  static func load() -> Self? { load(from: testDirectory) }
}

@main struct AppIntentTests {
  static func main() async throws {
    precondition(L10n.language == CommandLine.arguments[3])
    try await Task.detached { try await checkBatteryIntents() }.value
    for (section, tab) in [
      (MochiLogSectionOption.analytics, MainTabView.AppTab.analytics), (.settings, .settings),
      (.home, .home),
    ] {
      let intent = OpenMochiLogSectionIntent()
      intent.section = section
      _ = try await intent.perform()
      precondition(MainTabView.selected == tab)
    }
    print("PASS \(L10n.language)")
  }

  nonisolated static func checkBatteryIntents() async throws {
    typealias Snapshot = WidgetBatterySnapshot
    let name = "iPhone SE (第3世代)"
    let display = DeviceNameLocalizer.localizedName(for: name)
    let deleted = "iPad (第9世代)"
    let visibleDeleted = DeviceNameLocalizer.localizedName(for: deleted)
    let latest = GetLatestBatteryStatusIntent()
    let summary = GetBatterySummaryTextIntent()
    let list = ListRegisteredDevicesIntent()
    // 記録のない状態で、指定なしと削除済み端末を区別する。
    let first = try await summary.perform().value
    precondition(first == L10n.string("intent_no_records") && first != "intent_no_records")
    let ids = [deleted, name, deleted]
    let resolved = try await BatteryDeviceEntityQuery().entities(for: ids)
    precondition(resolved.map(\.id) == ids)
    latest.device = resolved[0]
    summary.device = resolved[0]
    let missing = try await summary.perform().value!
    precondition(missing.contains(visibleDeleted))

    // 別の端末が登録されても、削除済みの識別子を最新端末に置き換えない。
    let date = Date(timeIntervalSince1970: 1_777_777_777)
    let newest: Snapshot.Entry = (
      name, nil, "iPhone OS ", date, 123, 0, 1278, 1345, 84.25, 90.25, nil
    )
    let older: Snapshot.Entry = (
      "iPhone Air MagSafeバッテリー", nil, "iOS 16", date.addingTimeInterval(-1), 89, 2500, 1800, 1960,
      72, 78.4, nil
    )
    let snapshot = Snapshot.build(
      from: [newest, older], analysisDataSource: "actual", accentColor: "green",
      appLanguage: L10n.language)
    try Snapshot.save(snapshot, to: Snapshot.testDirectory)
    let result = try await latest.perform().value ?? nil
    precondition(result == nil)
    let after = try await summary.perform().value
    precondition(after == missing)

    // 識別子は正規名のまま、表示名と返却する一覧だけを翻訳する。
    let choices = try await BatteryDeviceEntityQuery().suggestedEntities()
    let states = try await BatteryStatusEntityQuery().suggestedEntities()
    let matches = try await BatteryStatusEntityQuery().entities(for: ids)
    precondition(matches.map(\.id) == [name])
    let names = try await list.perform().value!
    precondition(
      choices.map(\.id) == [name, older.deviceName] && choices.map(\.localizedName) == names)
    precondition(states.map(\.id) == [name, older.deviceName] && states.map(\.deviceName) == names)
    precondition(names == [display, DeviceNameLocalizer.localizedName(for: older.deviceName)])
    precondition(names[1] == L10n.string("magsafe_battery_name", table: "Localizable"))
    precondition(states[0].healthPercent == 90.25 && states[0].capacityMAh == 1345)

    // 小数点以下の境界値は表示時だけ丸める。
    let health = (90.25 / 100).formatted(.percent.precision(.fractionLength(1)).locale(L10n.locale))
    let text = states[0].summary
    precondition(states[1].summary.contains(names[1]))
    precondition(text.contains(display) && text.contains(health) && text.contains("123"))
    precondition(
      text.components(separatedBy: "mAh").count == 2
        && states[1].summary.components(separatedBy: "mAh").count == 3)
    if L10n.language == "en" { precondition(health == "90.2%") }
    latest.device = nil
    let recent = try await latest.perform().value ?? nil
    precondition(recent?.id == name)
    summary.device = choices[1]
    let other = try await summary.perform().value
    precondition(other == states[1].summary)

    for invalid in [Double.nan, .infinity, -.infinity] {
      let device = Snapshot.DeviceSummary(
        deviceName: name, modelCode: nil, osVersion: nil, logDate: date, cycleCount: 12,
        designCapacity: -1, nominalCapacity: 1800, rawCapacity: 1300, nominalHealthPercent: invalid,
        actualHealthPercent: invalid, settingsDisplayPercent: nil,
        previousNominalHealthPercent: nil, previousActualHealthPercent: nil,
        recentNominalPoints: [], recentActualPoints: [])
      let status = BatteryStatusEntity(device: device, dataSource: "actual")
      precondition(
        status.healthPercent == 0 && status.summary.components(separatedBy: "mAh").count == 2)
    }
  }
}
