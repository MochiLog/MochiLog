import AppIntents
import Foundation

struct BatteryDeviceEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "registered_device"
  static let defaultQuery = BatteryDeviceEntityQuery()

  let deviceName: String
  var id: String { deviceName }
  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(deviceName)")
  }
}

struct BatteryDeviceEntityQuery: EntityQuery {
  func entities(for identifiers: [String]) async throws -> [BatteryDeviceEntity] {
    let names = Set(WidgetBatterySnapshot.load()?.devices.map(\.id) ?? [])
    return identifiers.filter(names.contains).map { BatteryDeviceEntity(deviceName: $0) }
  }

  func suggestedEntities() async throws -> [BatteryDeviceEntity] {
    WidgetBatterySnapshot.load()?.devices.map { BatteryDeviceEntity(deviceName: $0.deviceName) }
      ?? []
  }
}

struct BatteryStatusEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "intent_battery_status"
  static let defaultQuery = BatteryStatusEntityQuery()

  let id: String
  @Property(title: "device_name") var deviceName: String
  @Property(title: "intent_health_percent") var healthPercent: Double
  @Property(title: "intent_capacity_mah") var capacityMAh: Int
  @Property(title: "intent_design_capacity_mah") var designCapacityMAh: Int
  @Property(title: "cycle_count") var cycleCount: Int
  @Property(title: "intent_os_version") var osVersion: String
  @Property(title: "log_date") var recordedAt: Date

  init(device: WidgetBatterySnapshot.DeviceSummary, dataSource: String) {
    id = device.id
    deviceName = device.deviceName
    healthPercent = (device.displayedHealthPercent(for: dataSource) * 10).rounded() / 10
    capacityMAh = device.displayedCapacity(for: dataSource)
    designCapacityMAh = device.designCapacity
    cycleCount = device.cycleCount
    osVersion = device.displayOSVersion ?? L10n.string("unknown")
    recordedAt = device.logDate
  }

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(deviceName)", subtitle: "\(formattedHealth)")
  }

  private var formattedHealth: String {
    (healthPercent / 100).formatted(.percent.precision(.fractionLength(1)).locale(L10n.locale))
  }

  var summary: String {
    let locale = L10n.locale
    let date = recordedAt.formatted(.dateTime.year().month().day().hour().minute().locale(locale))
    return String(
      format: L10n.string("intent_summary_format"), locale: locale,
      deviceName, formattedHealth, capacityMAh, designCapacityMAh, cycleCount, date)
  }

  static func latest(for device: BatteryDeviceEntity?) -> BatteryStatusEntity? {
    guard let snapshot = WidgetBatterySnapshot.load() else { return nil }
    // 指定した端末を削除済みなら、別の端末の値を返さない。
    let record = snapshot.devices.first { device == nil || $0.id == device?.id }
    return record.map { BatteryStatusEntity(device: $0, dataSource: snapshot.analysisDataSource) }
  }
}

struct BatteryStatusEntityQuery: EntityQuery {
  func entities(for identifiers: [String]) async throws -> [BatteryStatusEntity] {
    guard let snapshot = WidgetBatterySnapshot.load() else { return [] }
    return identifiers.compactMap { id in
      guard let device = snapshot.devices.first(where: { $0.id == id }) else { return nil }
      return BatteryStatusEntity(device: device, dataSource: snapshot.analysisDataSource)
    }
  }
}

enum MochiLogSectionOption: String, AppEnum {
  case home, analytics, settings

  static let typeDisplayRepresentation: TypeDisplayRepresentation = "intent_section"
  static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
    .home: "tab_home", .analytics: "tab_analytics", .settings: "tab_settings",
  ]
}

struct GetLatestBatteryStatusIntent: AppIntent {
  static let title: LocalizedStringResource = "intent_latest_title"
  static let description = IntentDescription("intent_latest_description")

  @Parameter(title: "device_name") var device: BatteryDeviceEntity?

  func perform() async throws -> some IntentResult & ReturnsValue<BatteryStatusEntity?>
    & ProvidesDialog
  {
    let status = BatteryStatusEntity.latest(for: device)
    let text = status?.summary ?? L10n.string("intent_no_records")
    return .result(value: status, dialog: "\(text)")
  }
}

struct GetBatterySummaryTextIntent: AppIntent {
  static let title: LocalizedStringResource = "intent_summary_title"
  static let description = IntentDescription("intent_summary_description")

  @Parameter(title: "device_name") var device: BatteryDeviceEntity?

  func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
    let text = BatteryStatusEntity.latest(for: device)?.summary ?? L10n.string("intent_no_records")
    return .result(value: text, dialog: "\(text)")
  }
}

struct ListRegisteredDevicesIntent: AppIntent {
  static let title: LocalizedStringResource = "intent_devices_title"
  static let description = IntentDescription("intent_devices_description")

  func perform() async throws -> some IntentResult & ReturnsValue<[String]> & ProvidesDialog {
    let names = WidgetBatterySnapshot.load()?.devices.map(\.deviceName) ?? []
    let text =
      names.isEmpty
      ? L10n.string("intent_no_records")
      : names.formatted(.list(type: .and).locale(L10n.locale))
    return .result(value: names, dialog: "\(text)")
  }
}

struct OpenMochiLogSectionIntent: AppIntent {
  static let title: LocalizedStringResource = "intent_open_title"
  static let description = IntentDescription("intent_open_description")
  static let openAppWhenRun = true

  @Parameter(title: "intent_section") var section: MochiLogSectionOption

  @MainActor
  func perform() async throws -> some IntentResult {
    let tab: MainTabView.AppTab
    switch section {
    case .home: tab = .home
    case .analytics: tab = .analytics
    case .settings: tab = .settings
    }
    AppSettings.shared.selectedTabIndex = tab.rawValue
    return .result()
  }
}

struct MochiLogShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: GetLatestBatteryStatusIntent(),
      phrases: ["\(.applicationName)でバッテリーの状態を確認"])
    AppShortcut(
      intent: GetBatterySummaryTextIntent(),
      phrases: ["\(.applicationName)でバッテリーの概要を読み上げて"])
    AppShortcut(
      intent: OpenMochiLogSectionIntent(),
      phrases: ["\(.applicationName)でタブを開く"])
  }
}
