import Charts
import SwiftUI

struct TrendView: View {
  let reading: BatteryReading
  let large: Bool

  var body: some View {
    let device = reading.device
    let l10n = reading.l10n
    let points = Array(device.recentPoints(for: reading.entry.source).suffix(14))
    VStack(alignment: .leading, spacing: large ? 12 : 6) {
      HStack {
        DeviceLabel(device: device)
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

  private func sparkline(points: [WidgetBatterySnapshot.TrendPoint]) -> some View {
    let values = points.map(\.healthPercent)
    let last = points.last?.logDate ?? reading.device.logDate
    let first = points.first?.logDate ?? last
    let minValue = values.min() ?? reading.health
    let maxValue = values.max() ?? reading.health
    let padding = max(0.5, (maxValue - minValue) * 0.15)
    let base = minValue - padding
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
            x: .value(dateLabel, point.logDate), yStart: .value(healthLabel, base),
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
    .chartYScale(domain: base...(maxValue + padding))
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
      if large && first < last {
        AxisMarks(values: [first, last]) { value in
          AxisGridLine()
          if let date = value.as(Date.self) {
            AxisValueLabel(anchor: date == first ? .topLeading : .topTrailing) {
              Text(verbatim: l10n.date(date))
            }
          }
        }
      }
    }
    .environment(\.locale, l10n.locale)
  }
}
