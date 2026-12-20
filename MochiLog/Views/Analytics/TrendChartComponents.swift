import Charts
import SwiftUI

/// 表示範囲や横軸が変わっても、全端末の並びを基準に色を固定する。
struct TrendChartSeries {
  let names: [String]
  let colors: [Color]

  init(visibleNames: Set<String>, allNames: [String]) {
    names = visibleNames.sorted()
    let indices = Dictionary(allNames.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
    let palette = ChartAxisHelper.deviceColorPalette
    colors = names.map { name in
      let index = indices[name] ?? Int(UInt(bitPattern: name.hashValue) % UInt(palette.count))
      return palette[index % palette.count]
    }
  }

  /// 折れ線を維持したまま、端末ごとに点の表示数を抑える。
  func symbolPoints<Point>(
    _ points: [Point], by device: KeyPath<Point, String>, includeLast: Bool = true
  ) -> [Point] {
    let groups = Dictionary(grouping: points, by: { $0[keyPath: device] })
    return groups.keys.sorted().flatMap { key -> [Point] in
      let group = groups[key] ?? []
      let interval = max(1, group.count / 10)
      return group.enumerated().compactMap { index, point in
        index % interval == 0 || (includeLast && index == group.count - 1) ? point : nil
      }
    }
  }
}

struct TrendChartTitle: View {
  let systemName: String
  let tint: Color
  let title: String
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    let layout =
      dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
      : AnyLayout(HStackLayout(spacing: 10))
    return layout {
      MochiIconBadge(
        systemName: systemName,
        tint: tint,
        size: 30,
        iconFont: .caption.weight(.semibold)
      )
      Text(title)
        .font(.headline)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

struct OSUpdateToggle: View {
  @Binding var isOn: Bool

  var body: some View {
    let tint = isOn ? Color.accentColor : Color.secondary
    Toggle(isOn: $isOn) {
      HStack(spacing: 4) {
        Image(systemName: isOn ? "arrow.up.circle.fill" : "arrow.up.circle")
        Text(L10n.string("os_update_chip", table: "Analytics"))
      }
      .font(.caption.weight(.semibold))
      .foregroundStyle(isOn ? Color.accentColor : Color.primary)
      .padding(.horizontal, 12)
      .frame(minHeight: 44)
      .background(tint.opacity(isOn ? 0.16 : 0.08), in: Capsule())
      .overlay(Capsule().strokeBorder(tint.opacity(isOn ? 0.5 : 0.3)))
      .contentShape(Capsule())
    }
    .toggleStyle(.button)
    .buttonStyle(.plain)
    .accessibilityLabel(L10n.string("os_update_markers", table: "Analytics"))
  }
}

/// 間引き前の全履歴から更新を検出し、狭いグラフでは実際の幅に合わせてさらに絞る。
struct OSUpdateMarks: ChartContent {
  private struct Badge: Identifiable {
    let marker: OSUpdateMarker
    let offset: CGFloat
    let color: Color?
    var id: String { marker.id }
  }

  private let badges: [Badge]
  private static let badgeWidth: CGFloat = 52
  var isEmpty: Bool { badges.isEmpty }
  let dateDomain: ClosedRange<Date>

  init(
    records: [BatteryRecord], startDay: Date, endDay: Date, isEnabled: Bool,
    plotWidth: CGFloat, deviceColors: [String: Color]
  ) {
    let calendar = Calendar.current
    let start = calendar.startOfDay(for: startDay)
    let lastDay = calendar.startOfDay(for: endDay)
    let end = calendar.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay
    dateDomain = start...max(start, end)
    guard isEnabled, end > start, !deviceColors.isEmpty else {
      badges = []
      return
    }

    // 初回の計測前もバッジ分の余白を確保し、端では補正後の中心間距離で重なりを判定する。
    let width = plotWidth > 0 ? plotWidth : 300
    let halfWidth = min(Self.badgeWidth, width) / 2
    func position(_ date: Date) -> CGFloat {
      width * date.timeIntervalSince(start) / end.timeIntervalSince(start)
    }
    func center(_ date: Date) -> CGFloat {
      max(halfWidth, min(position(date), width - halfWidth))
    }
    let markers = ChartAnalyticsEnhancements.osUpdateMarkers(
      from: records.compactMap { record in
        guard deviceColors[record.deviceName] != nil else { return nil }
        return (record.logDate, record.deviceName, record.chartTimelineKey, record.osVersion)
      },
      startDay: start, endDay: lastDay,
      badgesOverlap: { center($0) - center($1) < Self.badgeWidth + 3 })
    badges = markers.map { marker in
      Badge(
        marker: marker, offset: center(marker.date) - position(marker.date),
        color: deviceColors.count > 1 ? deviceColors[marker.deviceName] : nil)
    }
  }

  private func label(for badge: Badge) -> some View {
    HStack(spacing: 1) {
      if let color = badge.color {
        Circle().fill(color).frame(width: 5, height: 5)
          .accessibilityHidden(true)
      }
      Text(badge.marker.shortLabel)
        .accessibilityHidden(true)
        .font(.caption2.weight(.semibold).monospacedDigit())
        .fontWidth(badge.marker.shortLabel.count > 6 ? .condensed : .standard)
        .dynamicTypeSize(...DynamicTypeSize.large)
        .lineLimit(1)
        .minimumScaleFactor(0.85)
    }
    .padding(.horizontal, 2)
    .padding(.vertical, 2)
    .frame(width: Self.badgeWidth)
    .background(Color.secondary.opacity(0.14), in: Capsule())
  }

  var body: some ChartContent {
    let dateLabel = L10n.string("date", table: "Common")
    ForEach(badges) { badge in
      let marker = badge.marker
      let rule = RuleMark(x: .value(dateLabel, marker.date))
        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
        .foregroundStyle(Color.secondary.opacity(0.48))
        .accessibilityLabel(DeviceLibrary.localizedName(for: marker.deviceName))
        .accessibilityValue("\(marker.previousVersion) → \(marker.osVersion)")
      if #available(iOS 17.0, *) {
        rule.annotation(
          position: .top, spacing: 2,
          overflowResolution: .init(x: .disabled, y: .fit(to: .chart))
        ) {
          label(for: badge).offset(x: badge.offset)
        }
      } else {
        rule.annotation(position: .top, spacing: 2) {
          label(for: badge).offset(x: badge.offset)
        }
      }
    }
  }
}

extension View {
  /// 期間外の折れ線を切り取りつつ、上端の更新バッジ用に余白を確保する。
  func trendPlotStyle(width: Binding<CGFloat>, hasMarkers: Bool) -> some View {
    chartPlotStyle { plotArea in
      plotArea
        .background {
          GeometryReader { geometry in
            Color.clear
              .onAppear {
                if geometry.size.width > 0 { width.wrappedValue = geometry.size.width }
              }
              .onChange(of: geometry.size.width) { newWidth in
                if newWidth > 0 { width.wrappedValue = newWidth }
              }
          }
        }
        .padding(.top, hasMarkers ? 22 : 0)
        .clipped()
        .padding(.trailing, 24)
    }
  }
}
