import Charts
import SwiftUI

struct TrendView: View {
  let reading: BatteryReading
  let large: Bool

  var body: some View {
    let device = reading.device
    let l10n = reading.l10n
    let points = Array(
      device.recentPoints(for: reading.entry.source)
        .filter { $0.healthPercent.isFinite }.suffix(14))
    VStack(alignment: .leading, spacing: large ? 12 : 6) {
      HStack {
        DeviceLabel(device: device, l10n: l10n)
        Spacer(minLength: 0)
        CycleLabel(count: device.cycleCount, l10n: l10n).font(.caption).foregroundStyle(.secondary)
        if !large { percentage }
      }
      if large {
        HStack(alignment: .firstTextBaseline) {
          percentage
          reading.delta
          Spacer(minLength: 0)
          Text(verbatim: reading.capacity).font(.caption.weight(.medium))
        }
      }
      sparkline(points: points)
      if large {
        Divider()
        HStack {
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: l10n.string("last_record")).foregroundStyle(.secondary)
            Text(verbatim: l10n.date(device.logDate, year: true)).bold()
          }
          Spacer()
          if let os = device.displayOSVersion { Text(verbatim: os) }
        }.font(.caption)
      }
    }
    .lineLimit(1).minimumScaleFactor(0.7)
  }

  private var percentage: some View {
    Text(verbatim: reading.percent)
      .font(.system(large ? .largeTitle : .title3, design: .rounded, weight: .bold))
      .layoutPriority(1)
  }

  private static func healthDomain(_ values: [Double], fallback: Double) -> ClosedRange<Double> {
    let minValue = values.min() ?? fallback
    let maxValue = values.max() ?? fallback
    let padding = max(0.5, (maxValue - minValue) * 0.15)
    let base = max(0, minValue - padding)
    let upper = min(maxValue <= 100 ? 100 : Double.greatestFiniteMagnitude, maxValue + padding)
    // 負値だけの記録や丸めで上下限が一致した場合にも描画範囲を確保する。
    guard upper > 0 else { return 0...1 }
    guard base < upper else { return max(0, min(upper - 1, upper.nextDown))...upper }
    return base...upper
  }

  private func sparkline(points: [WidgetBatterySnapshot.TrendPoint]) -> some View {
    let domain = Self.healthDomain(points.map(\.healthPercent), fallback: reading.health)
    let last = points.last?.logDate ?? reading.device.logDate
    let first = points.first?.logDate ?? last
    let dates = Calendar.current.isDate(first, inSameDayAs: last) ? [last] : [first, last]
    let color = reading.color
    let l10n = reading.l10n
    // 1 件だけの場合や全件が同時刻の場合にも描画幅を確保する。
    let start = first < last ? first : last.addingTimeInterval(-86400)
    let dateLabel = l10n.string("last_record")
    let healthLabel = l10n.string("status_title")
    return Chart {
      if first < last {
        ForEach(points.indices, id: \.self) { index in
          let point = points[index]
          AreaMark(
            x: .value(dateLabel, point.logDate), yStart: .value(healthLabel, domain.lowerBound),
            yEnd: .value(healthLabel, point.healthPercent)
          )
          .foregroundStyle(
            LinearGradient(
              colors: [color.opacity(0.34), color.opacity(0.02)],
              startPoint: .top, endPoint: .bottom))
          LineMark(x: .value(dateLabel, point.logDate), y: .value(healthLabel, point.healthPercent))
            .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            .foregroundStyle(color)
        }
      } else {
        RuleMark(y: .value(healthLabel, reading.health))
          .lineStyle(StrokeStyle(lineWidth: 2, dash: [4, 3])).foregroundStyle(color.opacity(0.7))
      }
      PointMark(x: .value(dateLabel, last), y: .value(healthLabel, reading.health))
        .foregroundStyle(color).symbolSize(64)
    }
    .chartXScale(domain: start...last, range: .plotDimension(padding: 5))
    .chartYScale(domain: domain)
    .chartYAxis {
      if large {
        AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
          AxisGridLine()
          if let health = value.as(Double.self) {
            AxisValueLabel { Text(verbatim: l10n.percent(health)) }
          }
        }
      }
    }
    .chartXAxis {
      if large {
        AxisMarks(values: dates) { value in
          AxisGridLine()
          if let date = value.as(Date.self) {
            AxisValueLabel(anchor: date == last ? .topTrailing : .topLeading) {
              Text(verbatim: l10n.date(date))
            }
          }
        }
      }
    }
    .environment(\.locale, l10n.locale)
  }
}
