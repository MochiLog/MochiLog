import AppIntents
import Foundation

nonisolated struct BatteryDeviceEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "registered_device"
  static let defaultQuery = BatteryDeviceEntityQuery()

  let deviceName: String
  var id: String { deviceName }
  var localizedName: String { DeviceNameLocalizer.localizedName(for: deviceName) }

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(localizedName)")
  }
}

nonisolated struct BatteryDeviceEntityQuery: EntityQuery {
  func entities(for identifiers: [String]) async throws -> [BatteryDeviceEntity] {
    // 削除済みの識別子も復元し、端末の指定なしと区別する。
    identifiers.map { BatteryDeviceEntity(deviceName: $0) }
  }

  func suggestedEntities() async throws -> [BatteryDeviceEntity] {
    WidgetBatterySnapshot.load()?.devices.map { BatteryDeviceEntity(deviceName: $0.id) }
      ?? []
  }
}

// プロパティラッパーの可変ストレージに影響しないよう、準拠側で非隔離を指定する。
struct BatteryStatusEntity: nonisolated AppEntity {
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

  nonisolated init(device: WidgetBatterySnapshot.DeviceSummary, dataSource: String) {
    id = device.id
    deviceName = DeviceNameLocalizer.localizedName(for: device.deviceName)
    let health = device.displayedHealthPercent(for: dataSource)
    healthPercent = health.isFinite ? health : 0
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
    (healthPercent / 100).formatted(
      .percent.precision(.fractionLength(1)).rounded(rule: .toNearestOrEven).locale(L10n.locale))
  }

  var summary: String {
    let locale = L10n.locale
    let date = recordedAt.formatted(.dateTime.year().month().day().hour().minute().locale(locale))
    guard designCapacityMAh > 0 else {
      return String(
        format: L10n.string("intent_summary_format_no_design"), locale: locale,
        deviceName, formattedHealth, capacityMAh, cycleCount, date)
    }
    return String(
      format: L10n.string("intent_summary_format"), locale: locale,
      deviceName, formattedHealth, capacityMAh, designCapacityMAh, cycleCount, date)
  }

  static func missingRecordsMessage(for device: BatteryDeviceEntity?) -> String {
    guard let device else { return L10n.string("intent_no_records") }
    return String(
      format: L10n.string("intent_device_not_found"), locale: L10n.locale, device.localizedName)
  }

  static func latest(for device: BatteryDeviceEntity?) -> BatteryStatusEntity? {
    guard let snapshot = WidgetBatterySnapshot.load() else { return nil }
    // 指定した端末を削除済みなら、別の端末の値を返さない。
    let record = snapshot.devices.first { device == nil || $0.id == device?.id }
    return record.map { BatteryStatusEntity(device: $0, dataSource: snapshot.analysisDataSource) }
  }
}

nonisolated struct BatteryStatusEntityQuery: EntityQuery {
  func entities(for identifiers: [String]) async throws -> [BatteryStatusEntity] {
    guard let snapshot = WidgetBatterySnapshot.load() else { return [] }
    return identifiers.compactMap { id in
      guard let device = snapshot.devices.first(where: { $0.id == id }) else { return nil }
      return BatteryStatusEntity(device: device, dataSource: snapshot.analysisDataSource)
    }
  }

  func suggestedEntities() async throws -> [BatteryStatusEntity] {
    guard let snapshot = WidgetBatterySnapshot.load() else { return [] }
    return snapshot.devices.map {
      BatteryStatusEntity(device: $0, dataSource: snapshot.analysisDataSource)
    }
  }
}

nonisolated enum MochiLogSectionOption: String, AppEnum {
  case home, analytics, settings

  static let typeDisplayRepresentation: TypeDisplayRepresentation = "intent_section"
  static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
    .home: "tab_home", .analytics: "tab_analytics", .settings: "tab_settings",
  ]
}

struct GetLatestBatteryStatusIntent: nonisolated AppIntent {
  static let title: LocalizedStringResource = "intent_latest_title"
  static let description = IntentDescription("intent_latest_description")

  @Parameter(title: "device_name") var device: BatteryDeviceEntity?

  nonisolated func perform() async throws -> some IntentResult & ReturnsValue<BatteryStatusEntity?>
    & ProvidesDialog
  {
    let status = BatteryStatusEntity.latest(for: device)
    let text = status?.summary ?? BatteryStatusEntity.missingRecordsMessage(for: device)
    return .result(value: status, dialog: "\(text)")
  }
}

struct GetBatterySummaryTextIntent: nonisolated AppIntent {
  static let title: LocalizedStringResource = "intent_summary_title"
  static let description = IntentDescription("intent_summary_description")

  @Parameter(title: "device_name") var device: BatteryDeviceEntity?

  nonisolated func perform() async throws -> some IntentResult & ReturnsValue<String>
    & ProvidesDialog
  {
    let text =
      BatteryStatusEntity.latest(for: device)?.summary
      ?? BatteryStatusEntity.missingRecordsMessage(for: device)
    return .result(value: text, dialog: "\(text)")
  }
}

nonisolated struct ListRegisteredDevicesIntent: AppIntent {
  static let title: LocalizedStringResource = "intent_devices_title"
  static let description = IntentDescription("intent_devices_description")

  func perform() async throws -> some IntentResult & ReturnsValue<[String]> & ProvidesDialog {
    let names =
      WidgetBatterySnapshot.load()?.devices.map {
        DeviceNameLocalizer.localizedName(for: $0.deviceName)
      } ?? []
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

  @available(iOS 26.0, *)
  static var supportedModes: IntentModes { .foreground(.immediate) }

  @Parameter(title: "intent_section") var section: MochiLogSectionOption

  @MainActor
  func perform() async throws -> some IntentResult {
    let tab: MainTabView.AppTab
    switch section {
    case .home: tab = .home
    case .analytics: tab = .analytics
    case .settings: tab = .settings
    }
    MainTabView.open(tab)
    return .result()
  }
}

struct MochiLogShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: GetLatestBatteryStatusIntent(),
      phrases: [
        "Check battery health in \(.applicationName)",
        "How is my battery doing in \(.applicationName)",
      ],
      shortTitle: "intent_latest_short_title", systemImageName: "battery.100percent")
    AppShortcut(
      intent: GetBatterySummaryTextIntent(),
      phrases: [
        "Read my battery summary in \(.applicationName)",
        "Give me a battery summary in \(.applicationName)",
      ],
      shortTitle: "intent_summary_short_title", systemImageName: "text.bubble")
    AppShortcut(
      intent: OpenMochiLogSectionIntent(),
      phrases: [
        "Open \(\.$section) in \(.applicationName)",
        "Show \(\.$section) in \(.applicationName)",
      ],
      shortTitle: "intent_open_short_title", systemImageName: "rectangle.on.rectangle")
  }
}
