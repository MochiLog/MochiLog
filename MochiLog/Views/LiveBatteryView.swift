import Combine
import SwiftUI

@available(iOS 17, *)
struct LiveBatteryView: View {
  @ObservedObject private var manager = LiveBatteryManager.shared
  @ObservedObject private var local = LocalDiagnosticsManager.shared
  @State private var localAutomaticCollectionEnabled = AppSettings.shared
    .localAutomaticCollectionEnabled
  @State private var accentColor = AppSettings.shared.accentColor
  private func text(_ key: String) -> String { L10n.text(key, table: "MacTransfer") }

  private var sources: [LiveBatterySource] {
    let pairs = manager.activePairings
    let totals = Dictionary(grouping: pairs, by: { $0.platform == "windows" ? "Windows" : "Mac" })
      .mapValues(\.count)
    var indices: [String: Int] = [:]
    let computers = pairs.flatMap { pair -> [LiveBatterySource] in
      let platform = pair.platform == "windows" ? "Windows" : "Mac"
      let index = indices[platform, default: 0] + 1
      indices[platform] = index
      let name = totals[platform, default: 0] > 1 ? "\(platform) \(index)" : platform
      let own = LiveBatterySource(
        id: pair.hostID, physicalDeviceID: pair.physicalDeviceID,
        model: pair.model, name: name, reading: manager.readings[pair.hostID],
        state: manager.states[pair.hostID] ?? "waiting")
      let shared = (manager.sharedSources[pair.hostID] ?? [:]).sorted {
        $0.key.uuidString < $1.key.uuidString
      }
      .filter { $0.value.scope == CloudLogSharingState.shared.scope }
      .map { id, source in
        LiveBatterySource(
          id: pair.hostID, physicalDeviceID: id,
          model: source.model, name: name, reading: source.reading, state: source.state)
      }
      return [own] + shared
    }
    if localAutomaticCollectionEnabled && local.configured {
      let own = LiveBatterySource(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000010")!,
        physicalDeviceID: PhysicalDeviceIdentityStore.current(),
        model: DeviceLibrary.localModelIdentifier() ?? "",
        name: text("local_source"), reading: local.reading, state: local.state)
      return computers + [own]
    }
    return computers
  }

  var embeddedInSettings = false
  @ViewBuilder var body: some View {
    if embeddedInSettings { content } else { NavigationStack { content } }
  }
  private var content: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 12) {
            MochiIconBadge(
              systemName: "battery.100percent",
              tint: accentColor.color,
              size: 40,
              iconFont: .title3.weight(.semibold),
              cornerRadius: 12
            )
            Text(text("live_title"))
              .font(.title2.bold())
          }
          Text(text("live_note"))
            .font(.subheadline)
            .foregroundStyle(.secondary)
          Text(text("live_network_note"))
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        HStack(spacing: 10) {
          Button {
            Task {
              async let pc: () = manager.receiveNow();
              async let own: () = local.receiveBatteryNow(); _ = await (pc, own)
            }
          } label: {
            Label(text("live_receive"), systemImage: "arrow.down.circle")
          }
          .buttonStyle(.borderedProminent)
          .accessibilityIdentifier("live.receive")
          .disabled(manager.busy || local.batteryBusy)

          Button {
            Task {
              async let pc: () = manager.receiveNow(refresh: true);
              async let own: () = local.receiveBatteryNow(); _ = await (pc, own)
            }
          } label: {
            Label(text("live_request"), systemImage: "paperplane")
          }
          .buttonStyle(.bordered)
          .accessibilityIdentifier("live.send")

          if manager.busy || local.batteryBusy {
            ProgressView()
              .padding(.leading, 4)
          }
        }

        let currentSources = sources
        if currentSources.isEmpty {
          MochiEmptyStateView(
            systemImage: "laptopcomputer.and.iphone",
            title: text("live_pair_first"),
            description: text("live_pair_detail"),
            tint: accentColor.color
          ) {
            NavigationLink {
              AutomaticCollectionSettingsView()
            } label: {
              Text(text("live_pair_open"))
                .frame(maxWidth: 260)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
          }
          .frame(maxWidth: .infinity)
          .mochiCard()
        }
        ForEach(LiveBatteryComparison.devices(currentSources)) { device in
          deviceCard(device)
        }
      }
      .padding()
      .frame(maxWidth: 1100, alignment: .leading)
      .frame(maxWidth: .infinity)
    }
    .background(Color(uiColor: .systemGroupedBackground))
    .labelStyle(.automatic)
    .navigationTitle(text("live_title"))
    .navigationBarTitleDisplayMode(.inline)
    .onAppear {
      manager.updateActivity(); local.updateActivity()
    }
    .onReceive(AppSettings.shared.$localAutomaticCollectionEnabled.removeDuplicates()) { newValue in
      if localAutomaticCollectionEnabled != newValue {
        localAutomaticCollectionEnabled = newValue
      }
    }
    .onReceive(AppSettings.shared.$accentColor.removeDuplicates()) { newValue in
      if accentColor != newValue {
        accentColor = newValue
      }
    }
  }

  private func deviceName(_ device: LiveBatteryDeviceReadings) -> String {
    let model = device.sources.first?.model ?? ""
    let name = DeviceLibrary.getDeviceName(for: model) ?? model
    return DeviceLibrary.localizedName(for: name)
  }

  private func deviceCard(_ device: LiveBatteryDeviceReadings) -> some View {
    let readings = device.sources.map(\.reading)
    let fields = LiveBatteryComparison.summary(readings)
    let common = fields.filter(\.isCommon)
    let differences = fields.filter { !$0.isCommon }
    let resolvedDeviceName = deviceName(device)
    let iconName =
      device.sources.first?.model.hasPrefix("iPad") == true
      ? "ipad" : MochiDeviceSymbol.systemName(for: resolvedDeviceName)

    return VStack(alignment: .leading, spacing: 18) {
      HStack(spacing: 10) {
        MochiIconBadge(
          systemName: iconName,
          tint: accentColor.color,
          size: 34,
          iconFont: .subheadline.weight(.semibold)
        )
        Text(resolvedDeviceName)
          .font(.headline)
          .accessibilityIdentifier("live.deviceName")
      }
      if device.sources.count > 1 {
        Text(text("live_common")).font(.subheadline.weight(.semibold))
      }
      Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 12) {
        GridRow {
          Text(text("live_field")); Text(text("live_value"))
        }
        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        ForEach(common) { field in
          Divider().gridCellColumns(2)
          GridRow(alignment: .top) {
            Text(text("live_" + field.id))
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, alignment: .leading)
            Text(field.values.first.flatMap { $0 }?.display(text: text) ?? text("live_missing"))
              .fontWeight(.medium)
              .monospacedDigit()
              .textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
              .accessibilityIdentifier("live." + field.id)
          }
        }
      }.font(.callout)
      if !differences.isEmpty {
        VStack(alignment: .leading, spacing: 8) {
          Text(text("live_differences")).font(.subheadline.weight(.semibold))
            .accessibilityIdentifier("live.differences")
          Text(text("live_compare_note")).font(.caption).foregroundStyle(.secondary)
        }
        ForEach(differences) { field in
          let diffShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
          VStack(alignment: .leading, spacing: 10) {
            Text(text("live_" + field.id)).font(.callout.weight(.semibold))
            ForEach(Array(device.sources.enumerated()), id: \.element.id) { index, source in
              HStack(alignment: .top) {
                Text(source.name).foregroundStyle(.secondary)
                Spacer()
                Text(field.values[index]?.display(text: text) ?? text("live_missing"))
                  .fontWeight(.medium)
                  .monospacedDigit()
                  .textSelection(.enabled)
                  .fixedSize(horizontal: false, vertical: true)
                  .accessibilityIdentifier("live.diff." + field.id + "." + source.name)
              }
            }
          }
          .padding(14)
          .background(Color(uiColor: .tertiarySystemGroupedBackground), in: diffShape)
          .overlay {
            diffShape.strokeBorder(Color.primary.opacity(0.05), lineWidth: 1)
          }
        }
      }
      if readings.contains(where: { $0 != nil }) {
        LiveBatteryDetailsDisclosure(device: device, readings: readings, text: text)
      }
      Divider()
      Text(text("live_sources")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      ForEach(device.sources) { source in
        let isCurrent = source.state == "current"
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            Text(source.name).font(.callout.weight(.medium))
            Spacer()
            Label(
              text("live_state_" + source.state),
              systemImage: isCurrent ? "checkmark.circle.fill" : "clock"
            )
            .font(.caption.weight(.medium))
            .foregroundStyle(isCurrent ? Color.green : Color.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
              (isCurrent ? Color.green : Color.secondary).opacity(0.12),
              in: Capsule()
            )
          }
          if let reading = source.reading {
            HStack(alignment: .firstTextBaseline) {
              Text(text("live_last"))
              Text(
                reading.acquiredAt, format: .dateTime.year().month().day().hour().minute().second())
                .monospacedDigit()
            }.font(.caption).foregroundStyle(.secondary)
          }
        }
      }
    }
    .padding(20)
    .mochiCard()
  }
}

/// 展開時のみ生バッテリーフィールドの比較計算を実行する DisclosureGroup ラッパー
@available(iOS 17, *)
private struct LiveBatteryDetailsDisclosure: View {
  let device: LiveBatteryDeviceReadings
  let readings: [LiveBatteryReading?]
  let text: (String) -> String
  @State private var isExpanded = false

  var body: some View {
    DisclosureGroup(isExpanded: $isExpanded) {
      if isExpanded {
        ComparedRawBatteryFieldsView(
          fields: LiveBatteryComparison.details(readings),
          names: device.sources.map(\.name), text: text)
        ForEach(device.sources.filter { $0.reading != nil && $0.reading?.fields.isEmpty == true }) {
          source in
          Text(source.name + ": " + text("live_details_missing")).font(.caption)
        }
      }
    } label: {
      Label(text("live_details"), systemImage: "list.bullet.rectangle")
    }
    .accessibilityIdentifier("live.details")
  }
}

@available(iOS 17, *)
private struct ComparedRawBatteryFieldsView: View {
  let fields: [ComparedBatteryField<BatteryFieldPath, RawBatteryField>]
  let names: [String]
  let text: (String) -> String

  private func value(_ field: RawBatteryField?) -> String {
    guard let field else { return text("live_missing") }
    return field.kind == "boolean" && (field.value == "true" || field.value == "false")
      ? text(field.value == "true" ? "live_true" : "live_false")
      : (field.kind == "data" ? "Base64 · " : "") + field.value
  }

  var body: some View {
    let grouped = Dictionary(grouping: fields, by: { $0.id.group })
    let sortedGroups = grouped.keys.sorted()
    VStack(alignment: .leading, spacing: 14) {
      Text(text("live_details_note")).font(.caption).foregroundStyle(.secondary)
      if fields.isEmpty { Text(text("live_details_empty")).font(.caption) }
      ForEach(sortedGroups, id: \.self) { group in
        let groupFields = grouped[group] ?? []
        DisclosureGroup {
          VStack(alignment: .leading, spacing: 12) {
            ForEach(groupFields) { field in
              VStack(alignment: .leading, spacing: 6) {
                Text(field.id.label).font(.subheadline.weight(.medium)).textSelection(.enabled)
                if field.isCommon {
                  Text(value(field.values.first.flatMap { $0 }))
                    .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).frame(
                      maxWidth: .infinity, alignment: .leading)
                } else {
                  ForEach(names.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 3) {
                      HStack {
                        Text(names[index])
                        Spacer()
                        Text(field.values[index]?.kind ?? "")
                      }.font(.caption).foregroundStyle(.secondary)
                      Text(value(field.values[index])).font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                  }
                }
                Divider()
              }
            }
          }.padding(.top, 8)
        } label: {
          HStack {
            Text(group.isEmpty ? text("live_details_general") : group)
            Spacer()
            Text(String(groupFields.count)).font(.caption).foregroundStyle(.secondary)
          }
        }
      }
    }
  }
}
