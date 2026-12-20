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
    return names.flatMap { name -> [Point] in
      let group = groups[name] ?? []
      let interval = max(1, group.count / 10)
      return group.enumerated().compactMap { index, point in
        index % interval == 0 || (includeLast && index == group.count - 1) ? point : nil
      }
    }
  }
}

struct OSUpdateToggle: View {
  @Binding var isOn: Bool

  var body: some View {
    Toggle(isOn: $isOn) {
      HStack(spacing: 4) {
        Image(systemName: isOn ? "arrow.up.circle.fill" : "arrow.up.circle")
        Text(L10n.string("os_update_chip", table: "Analytics"))
          .font(.caption.weight(.semibold))
      }
      .frame(minHeight: 24)
      .fixedSize()
    }
    .toggleStyle(.button)
    .buttonBorderShape(.capsule)
    .accessibilityLabel(L10n.string("os_update_markers", table: "Analytics"))
  }
}

/// 間引き前の全履歴から更新を検出し、狭いグラフでは実際の幅に合わせてさらに絞る。
struct OSUpdateMarks: ChartContent {
  private struct Badge: Identifiable {
    let marker: OSUpdateMarker
    let offset: CGFloat
    var id: String { marker.id }
  }

  private let badges: [Badge]
  private static let badgeWidth: CGFloat = 42
  var isEmpty: Bool { badges.isEmpty }

  init(records: [BatteryRecord], startDay: Date, endDay: Date, isEnabled: Bool, plotWidth: CGFloat)
  {
    guard isEnabled, plotWidth > 0,
      let end = Calendar.current.date(byAdding: .day, value: 1, to: endDay), end > startDay
    else {
      badges = []
      return
    }
    let markers = ChartAnalyticsEnhancements.osUpdateMarkers(
      from: records.map { ($0.logDate, $0.deviceName, $0.osVersion) },
      startDay: startDay, endDay: endDay)
    let halfWidth = Self.badgeWidth / 2
    var selected: [Badge] = []
    var nextCenter = CGFloat.infinity
    for marker in markers.reversed() {
      let x = plotWidth * marker.date.timeIntervalSince(startDay) / end.timeIntervalSince(startDay)
      let center = max(halfWidth, min(x, plotWidth - halfWidth))
      guard nextCenter - center >= Self.badgeWidth + 3 else { continue }
      selected.append(Badge(marker: marker, offset: center - x))
      nextCenter = center
    }
    badges = selected.reversed()
  }

  var body: some ChartContent {
    let dateLabel = L10n.string("date", table: "Common")
    ForEach(badges) { badge in
      let marker = badge.marker
      RuleMark(x: .value(dateLabel, marker.date))
        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
        .foregroundStyle(Color.secondary.opacity(0.48))
        .annotation(position: .top, spacing: 2) {
          Text(marker.shortLabel)
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .frame(maxWidth: Self.badgeWidth)
            .background(Color.secondary.opacity(0.14), in: Capsule())
            .offset(x: badge.offset)
        }
        .accessibilityLabel(DeviceLibrary.localizedName(for: marker.deviceName))
        .accessibilityValue("\(marker.previousVersion) → \(marker.osVersion)")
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
              .onAppear { width.wrappedValue = geometry.size.width }
              .onChange(of: geometry.size.width) { width.wrappedValue = $0 }
          }
        }
        .padding(.top, hasMarkers ? 22 : 0)
        .clipped()
        .padding(.trailing, 24)
    }
  }
}
