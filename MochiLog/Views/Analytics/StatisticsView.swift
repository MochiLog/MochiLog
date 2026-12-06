import Combine
import SwiftUI

struct StatisticsView: View {
  let filteredRecords: [BatteryRecord]
  private let recordsByDevice: [String: [BatteryRecord]]

  init(filteredRecords: [BatteryRecord]) {
    self.filteredRecords = filteredRecords
    self.recordsByDevice = Dictionary(grouping: filteredRecords, by: \.deviceName)
  }
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  private let appSettings = AppSettings.shared
  @State private var deviceSortOrder = AppSettings.shared.deviceSortOrder
  @State private var analysisDataSource = AppSettings.shared.analysisDataSource
  @State private var accentColor = AppSettings.shared.accentColor

  private var deviceNames: [String] {
    let names = Set(recordsByDevice.keys)
    var remaining = names
    let preferred = deviceSortOrder.filter { remaining.remove($0) != nil }
    return preferred + remaining.sorted()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 6) {
        HStack(alignment: .center, spacing: 10) {
          MochiIconBadge(
            systemName: "chart.bar.xaxis",
            tint: accentColor.color,
            size: 30,
            iconFont: .caption.weight(.semibold)
          )
          Text(L10n.string("statistics", table: "Analytics"))
            .font(.headline)
        }
        Text(L10n.string("statistics_scope", table: "Analytics"))
          .font(.caption).foregroundStyle(.secondary)
      }

      if filteredRecords.isEmpty {
        Text(L10n.string("statistics_empty", table: "Analytics"))
          .font(.subheadline).foregroundStyle(.secondary)
          .padding(.vertical, 16)
      } else {
        LazyVGrid(
          columns: dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible())]
            : [GridItem(.adaptive(minimum: 280), spacing: 16)], alignment: .leading, spacing: 16
        ) {
          ForEach(deviceNames, id: \.self) { name in
            deviceStatistics(name)
          }
        }
      }
    }
    .padding(20)
    .frame(maxWidth: .infinity, alignment: .leading)
    .mochiCard()
    .accessibilityIdentifier("analytics.statistics")
    .onReceive(appSettings.$deviceSortOrder.removeDuplicates()) { newValue in
      if deviceSortOrder != newValue { deviceSortOrder = newValue }
    }
    .onReceive(appSettings.$analysisDataSource.removeDuplicates()) { newValue in
      if analysisDataSource != newValue { analysisDataSource = newValue }
    }
    .onReceive(appSettings.$accentColor.removeDuplicates()) { newValue in
      if accentColor != newValue { accentColor = newValue }
    }
  }

  @ViewBuilder
  private func deviceStatistics(_ name: String) -> some View {
    let records = (recordsByDevice[name] ?? [])
    let latest = records.max {
      if $0.logDate != $1.logDate { return $0.logDate < $1.logDate }
      if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
      return SelectedRecordDeletion.isUUIDAscending($0.id, $1.id)
    }
    if let latest {
      let first = records.filter {
        $0.logDate < latest.logDate && health($0).isFinite && health($0) > 0
      }
      .min {
        if $0.logDate != $1.logDate { return $0.logDate < $1.logDate }
        if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
        return SelectedRecordDeletion.isUUIDAscending($0.id, $1.id)
      }
      let latestHealth = health(latest)
      let statusColor = healthColor(latestHealth)
      let innerShape = RoundedRectangle(cornerRadius: 20, style: .continuous)

      VStack(alignment: .leading, spacing: 16) {
        HStack(alignment: .center, spacing: 10) {
          MochiIconBadge(
            systemName: MochiDeviceSymbol.systemName(for: name),
            tint: accentColor.color,
            size: 32,
            iconFont: .subheadline.weight(.semibold)
          )
          VStack(alignment: .leading, spacing: 2) {
            Text(DeviceLibrary.localizedName(for: name))
              .font(.headline)
            Text(latest.logDate, style: .date)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        VStack(alignment: .leading, spacing: 6) {
          Text(
            L10n.string(
              analysisDataSource == .nominal
                ? "stat_latest_nominal" : "stat_latest_actual", table: "Analytics")
          )
          .font(.caption).foregroundStyle(.secondary)
          Text(percent(latestHealth))
            .font(.system(.largeTitle, design: .rounded, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(statusColor)
        }
        Divider()
        let layout =
          dynamicTypeSize.isAccessibilitySize
          ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
          : AnyLayout(HStackLayout(alignment: .bottom, spacing: 12))
        layout {
          metric(
            L10n.string("record_count", table: "Analytics"), value: records.count.formatted(),
            icon: "doc.text")
          metric(
            L10n.string("cycle_count", table: "Analytics"), value: latest.cycleCount.formatted(),
            icon: "arrow.triangle.2.circlepath")
        }
        VStack(alignment: .leading, spacing: 6) {
          let canCompare = first != nil && latestHealth.isFinite && latestHealth > 0
          metric(
            L10n.string("stat_health_change", table: "Analytics"),
            value: canCompare ? capacityChange(latestHealth - health(first!)) : "—",
            icon: "arrow.left.arrow.right")
          if canCompare, let first {
            Text(
              "\(first.logDate.formatted(date: .abbreviated, time: .omitted)) – \(latest.logDate.formatted(date: .abbreviated, time: .omitted))"
            )
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            Text(L10n.string("stat_health_change_note", table: "Analytics"))
              .font(.caption).foregroundStyle(.secondary)
          } else {
            Text(L10n.string("stat_health_change_insufficient", table: "Analytics"))
              .font(.caption).foregroundStyle(.secondary)
          }
        }
      }
      .padding(18)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color(uiColor: .tertiarySystemGroupedBackground), in: innerShape)
      .overlay {
        innerShape
          .strokeBorder(Color.primary.opacity(0.05), lineWidth: 1)
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("statistics.device.\(name)")
    }
  }

  private func health(_ record: BatteryRecord) -> Double {
    analysisDataSource == .nominal ? record.nominalHealthPercent : record.healthPercent
  }

  private func percent(_ value: Double) -> String {
    guard value.isFinite else { return "—" }
    return (value / 100).formatted(.percent.precision(.fractionLength(1)))
  }

  private func capacityChange(_ value: Double) -> String {
    let rounded = (value * 10).rounded() / 10
    guard rounded != 0 else { return L10n.string("stat_health_unchanged", table: "Analytics") }
    let amount = (abs(rounded) / 100).formatted(.percent.precision(.fractionLength(1)))
    let format = L10n.string(
      rounded < 0 ? "stat_health_decreased" : "stat_health_increased", table: "Analytics")
    return String(format: format, amount)
  }

  private func metric(_ title: String, value: String, icon: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Label(title, systemImage: icon).font(.caption).foregroundStyle(.secondary)
      Text(value).font(.system(.title3, design: .rounded, weight: .medium)).monospacedDigit()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func healthColor(_ percent: Double) -> Color {
    if !percent.isFinite { return .secondary }
    if percent < 80 { return .red }
    if percent < 90 { return .orange }
    return accentColor.color
  }
}

#Preview {
  StatisticsView(filteredRecords: [])
}
