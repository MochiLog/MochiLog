import SwiftUI
import WidgetKit

struct BatteryCardView: View {
  @Environment(\.widgetFamily) private var family
  let card: BatteryCard
  let entry: BatteryEntry

  var body: some View {
    Group {
      if let device = entry.device {
        let reading = BatteryReading(entry: entry, device: device, l10n: entry.l10n)
        switch card {
        case .status: StatusView(reading: reading, small: family == .systemSmall)
        case .trend: TrendView(reading: reading, large: family == .systemLarge)
        case .devices: DevicesView(entry: entry, large: family == .systemLarge)
        case .lock: LockView(reading: reading, family: family)
        }
      } else {
        guide
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .modifier(WidgetCardBackgroundModifier(accessory: card == .lock, accent: entry.accent))
    .widgetURL(card.url)
  }

  @ViewBuilder private var guide: some View {
    let l10n = entry.l10n
    let needsImport = (entry.snapshot?.devices.isEmpty ?? true) || entry.deviceID == nil
    let title = needsImport ? l10n.string("no_records") : l10n.string("select_device")
    let instruction = needsImport ? l10n.string("import_guide") : l10n.string("edit_guide")
    switch family {
    case .accessoryInline:
      Label {
        Text(verbatim: title)
      } icon: {
        Image(systemName: "battery.0")
      }
    case .accessoryCircular:
      VStack(spacing: 1) {
        Image(systemName: "battery.0")
        Text(verbatim: title).font(.caption2).minimumScaleFactor(0.65).lineLimit(2)
      }.multilineTextAlignment(.center)
    case .accessoryRectangular:
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: title).font(.caption.bold()).lineLimit(1)
        Text(verbatim: instruction).font(.caption2).lineLimit(2)
      }
      .minimumScaleFactor(0.7).padding(.vertical, 1)
    default:
      VStack(spacing: 5) {
        if card != .lock {
          Image(systemName: "battery.0").font(.title).foregroundStyle(entry.accent)
            .widgetAccentIfAvailable()
        }
        Text(verbatim: title).font(.headline)
        Text(verbatim: instruction)
          .font(.caption).foregroundStyle(.secondary)
      }
      .multilineTextAlignment(.center).minimumScaleFactor(0.75)
    }
  }
}

struct BatteryReading {
  let entry: BatteryEntry
  let device: WidgetDevice
  let l10n: WidgetL10n

  var health: Double {
    let value = device.displayedHealthPercent(for: entry.source)
    return value.isFinite ? value : 0
  }
  var percent: String { l10n.percent(health) }
  var color: Color { entry.tint(health) }
  var capacity: String {
    let current = device.displayedCapacity(for: entry.source)
    guard device.designCapacity > 0 else { return "\(l10n.number(current)) mAh" }
    return "\(l10n.number(current)) / \(l10n.number(device.designCapacity)) mAh"
  }

  @ViewBuilder var delta: some View {
    if let difference = device.healthDeltaPercent(for: entry.source), difference.isFinite {
      Text(verbatim: l10n.percent(difference, signed: true))
        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        .accessibilityLabel(Text(verbatim: l10n.string("change")))
        .accessibilityValue(Text(verbatim: l10n.percent(difference, signed: true)))
    }
  }
}

private struct StatusView: View {
  let reading: BatteryReading
  let small: Bool

  var body: some View {
    let device = reading.device
    let l10n = reading.l10n
    Group {
      if small {
        VStack(spacing: 5) {
          DeviceLabel(device: device, l10n: l10n)
          ring
          HStack {
            CycleLabel(count: device.cycleCount, l10n: l10n)
            Spacer(minLength: 3)
            Text(verbatim: l10n.date(device.logDate))
          }.font(.caption2.weight(.medium)).foregroundStyle(.secondary)
        }
      } else {
        HStack(spacing: 16) {
          ring
          VStack(alignment: .leading, spacing: 5) {
            DeviceLabel(device: device, l10n: l10n)
            if let os = device.displayOSVersion {
              Text(verbatim: os).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Label {
              Text(verbatim: reading.capacity)
            } icon: {
              Image(systemName: "battery.100")
            }
            Label {
              Text(verbatim: "\(l10n.number(device.cycleCount)) \(l10n.string("cycles"))")
            } icon: {
              Image(systemName: "arrow.triangle.2.circlepath")
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: l10n.string("cycles")))
            .accessibilityValue(Text(verbatim: l10n.number(device.cycleCount)))
            Label {
              Text(verbatim: l10n.date(device.logDate, year: true))
            } icon: {
              Image(systemName: "calendar")
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .font(.caption.weight(.medium))
        }
      }
    }
    .minimumScaleFactor(0.7).lineLimit(1)
    .dynamicTypeSize(...(small ? DynamicTypeSize.accessibility5 : .large))
  }

  private var ring: some View {
    let stroke: CGFloat = small ? 7 : 10
    return ZStack {
      Circle().stroke(reading.color.opacity(0.16), lineWidth: stroke)
      Circle().trim(from: 0, to: min(1, max(0, reading.health / 100)))
        .stroke(reading.color.gradient, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
        .rotationEffect(.degrees(-90))
        .widgetAccentIfAvailable()
      VStack(spacing: 0) {
        Text(verbatim: reading.percent)
          .font(.system(size: small ? 20 : 29, weight: .bold, design: .rounded))
        reading.delta
      }
      .minimumScaleFactor(small ? 0.55 : 0.7)
      .dynamicTypeSize(...(small ? DynamicTypeSize.large : .accessibility5))
      .padding(.horizontal, stroke)
    }
    .padding(stroke / 2).aspectRatio(1, contentMode: .fit)
  }
}

private struct DevicesView: View {
  let entry: BatteryEntry
  let large: Bool

  var body: some View {
    let devices = Array((entry.snapshot?.devices ?? []).prefix(large ? 5 : 3))
    let l10n = entry.l10n
    if large, devices.count == 1, let device = devices.first {
      // 比較相手がないときは同じ端末の推移で余白を活用する。
      let reading = BatteryReading(entry: entry, device: device, l10n: l10n)
      VStack(spacing: 12) {
        TrendView(reading: reading, large: true)
        HealthBar(health: reading.health, color: reading.color)
      }
    } else {
      let compact = large && devices.count == 5
      VStack(spacing: compact ? 4 : (large ? 10 : 5)) {
        if large || devices.count == 1 {
          HStack {
            Text(verbatim: l10n.string("devices_title")).font(.headline)
            Spacer()
            Image(systemName: "battery.100").foregroundStyle(entry.accent)
              .widgetAccentIfAvailable()
          }
          Divider()
        }
        ForEach(devices) { device in
          let health = device.displayedHealthPercent(for: entry.source)
          let color = entry.tint(health)
          VStack(alignment: .leading, spacing: compact ? 2 : 4) {
            HStack(spacing: 8) {
              DeviceLabel(device: device, l10n: l10n)
              Spacer(minLength: 0)
              CycleLabel(count: device.cycleCount, l10n: l10n)
                .font(.caption).foregroundStyle(.secondary).layoutPriority(1)
              Text(verbatim: l10n.percent(health))
                .font(
                  .system(
                    large || devices.count == 1 ? .title3 : .subheadline,
                    design: .rounded, weight: .bold)
                )
                .layoutPriority(1)
            }
            HealthBar(health: health, color: color)
            if devices.count == 1 {
              Text(verbatim: l10n.date(device.logDate, year: true))
                .font(.caption).foregroundStyle(.secondary)
            }
          }.frame(maxHeight: devices.count == 1 ? nil : .infinity)
        }
      }
      .lineLimit(1).minimumScaleFactor(0.75)
      .dynamicTypeSize(...(!large || compact ? DynamicTypeSize.large : .accessibility5))
    }
  }
}

private struct LockView: View {
  let reading: BatteryReading
  let family: WidgetFamily

  @ViewBuilder var body: some View {
    let device = reading.device
    let l10n = reading.l10n
    switch family {
    case .accessoryCircular:
      Gauge(value: min(100, max(0, reading.health)), in: 0...100) {
        Image(systemName: device.symbol)
      } currentValueLabel: {
        Text(verbatim: reading.percent).minimumScaleFactor(0.5).lineLimit(1)
      }.gaugeStyle(.accessoryCircular)
    case .accessoryInline:
      let localizedName = DeviceNameLocalizer.localizedName(
        for: device.deviceName, language: l10n.languageCode)
      Label {
        Text(
          verbatim: "\(reading.percent) · ↻\(l10n.number(device.cycleCount)) · \(localizedName)"
        )
      } icon: {
        Image(systemName: "battery.100")
      }
    default:
      VStack(alignment: .leading, spacing: 3) {
        DeviceLabel(device: device, l10n: l10n)
        HStack(spacing: 5) {
          Text(verbatim: reading.percent).bold()
          CycleLabel(count: device.cycleCount, l10n: l10n)
          Spacer(minLength: 0)
          Text(verbatim: l10n.date(device.logDate))
        }.font(.caption).lineLimit(1).minimumScaleFactor(0.7)
        HealthBar(health: reading.health, color: .primary)
      }
    }
  }
}
