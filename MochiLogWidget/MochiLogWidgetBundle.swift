import AppIntents
import SwiftUI
import WidgetKit

private struct BatteryProvider: TimelineProvider {
  func placeholder(in context: Context) -> BatteryEntry { .sample() }

  func getSnapshot(in context: Context, completion: @escaping (BatteryEntry) -> Void) {
    completion(context.isPreview ? .sample() : .current())
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<BatteryEntry>) -> Void) {
    completion(BatteryEntry.current().timeline)
  }
}

@available(iOS 17.0, *)
struct WidgetDeviceOption: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "device"
  static let defaultQuery = Query()
  let id: String
  var displayRepresentation: DisplayRepresentation {
    let l10n = WidgetL10n()
    let localizedName = DeviceNameLocalizer.localizedName(for: id, language: l10n.languageCode)
    return DisplayRepresentation(title: "\(localizedName)")
  }

  struct Query: EntityQuery {
    func suggestedEntities() async throws -> [WidgetDeviceOption] {
      WidgetBatterySnapshot.load()?.devices.map { WidgetDeviceOption(id: $0.id) } ?? []
    }

    func entities(for identifiers: [String]) async throws -> [WidgetDeviceOption] {
      // 削除・改名された端末も保存済みの識別子を返し、未選択との区別を保つ。
      identifiers.map(WidgetDeviceOption.init)
    }
  }
}

@available(iOS 17.0, *)
struct SelectDeviceIntent: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "select_device"
  @Parameter(title: "device") var device: WidgetDeviceOption?
}

@available(iOS 17.0, *)
private struct SelectedDeviceProvider: AppIntentTimelineProvider {
  func placeholder(in context: Context) -> BatteryEntry { .sample() }

  func snapshot(for configuration: SelectDeviceIntent, in context: Context) async -> BatteryEntry {
    context.isPreview ? .sample() : .current(deviceID: configuration.device?.id)
  }

  func timeline(for configuration: SelectDeviceIntent, in context: Context) async
    -> Timeline<BatteryEntry>
  {
    BatteryEntry.current(deviceID: configuration.device?.id).timeline
  }
}

enum BatteryCard: String {
  case status = "BatteryStatusWidget"
  case trend = "BatteryTrendWidget"
  case devices = "MultiDeviceWidget"
  case lock = "BatteryLockScreenWidget"

  var url: URL? {
    switch self {
    case .status, .lock: return URL(string: "mochilog://open?tab=home")
    case .trend, .devices: return URL(string: "mochilog://open?tab=analytics")
    }
  }

  @MainActor
  func configure(_ configuration: some WidgetConfiguration) -> some WidgetConfiguration {
    let l10n = WidgetL10n()
    let title: String
    let description: String
    let families: [WidgetFamily]
    switch self {
    case .status:
      title = l10n.string("status_title")
      description = l10n.string("status_description")
      families = [.systemSmall, .systemMedium]
    case .trend:
      title = l10n.string("trend_title")
      description = l10n.string("trend_description")
      families = [.systemMedium, .systemLarge]
    case .devices:
      title = l10n.string("devices_title")
      description = l10n.string("devices_description")
      families = [.systemMedium, .systemLarge]
    case .lock:
      title = l10n.string("lock_title")
      description = l10n.string("lock_description")
      families = [.accessoryCircular, .accessoryRectangular, .accessoryInline]
    }
    return configuration.configurationDisplayName(Text(verbatim: title))
      .description(Text(verbatim: description)).supportedFamilies(families)
  }
}

@MainActor
protocol BatteryWidget: Widget {
  static var card: BatteryCard { get }
}

extension BatteryWidget {
  var body: some WidgetConfiguration {
    Self.card.configure(
      StaticConfiguration(kind: Self.card.rawValue, provider: BatteryProvider()) {
        BatteryCardView(card: Self.card, entry: $0)
      })
  }
}

struct BatteryStatusWidget: BatteryWidget { static let card = BatteryCard.status }
struct BatteryTrendWidget: BatteryWidget { static let card = BatteryCard.trend }
struct MultiDeviceWidget: BatteryWidget { static let card = BatteryCard.devices }
struct BatteryLockScreenWidget: BatteryWidget { static let card = BatteryCard.lock }

@available(iOS 17.0, *)
private struct SelectableWidget<Definition: BatteryWidget>: Widget {
  var body: some WidgetConfiguration {
    Definition.card.configure(
      AppIntentConfiguration(
        kind: Definition.card.rawValue, intent: SelectDeviceIntent.self,
        provider: SelectedDeviceProvider()
      ) {
        BatteryCardView(card: Definition.card, entry: $0)
      })
  }
}

@available(iOS 17.0, *)
private struct SelectableWidgetBundle: WidgetBundle {
  var body: some Widget {
    SelectableWidget<BatteryStatusWidget>()
    SelectableWidget<BatteryTrendWidget>()
    MultiDeviceWidget()
    SelectableWidget<BatteryLockScreenWidget>()
  }
}

private struct LegacyWidgetBundle: WidgetBundle {
  var body: some Widget {
    BatteryStatusWidget()
    BatteryTrendWidget()
    MultiDeviceWidget()
    BatteryLockScreenWidget()
  }
}

// iOS 16 で main() が無限再帰しないよう、起動処理を WidgetBundle から分離する。
@main
enum MochiLogWidgetBundle {
  static func main() {
    // 同じウィジェットの構成が混在しないよう、OS に応じて一方だけを登録する。
    if #available(iOS 17.0, *) {
      SelectableWidgetBundle.main()
    } else {
      LegacyWidgetBundle.main()
    }
  }
}
