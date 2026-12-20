import Charts
import Combine
import SwiftUI

struct HealthTrendView: View {
  let visibleRecords: [BatteryRecord]
  let startDay: Date
  let endDay: Date
  let unit: AppSettings.ChartUnit
  @Binding var selectedRange: RangePreset
  let canMoveNext: Bool
  let canMovePrevious: Bool
  let shiftWindow: (Bool) -> Void
  let allDeviceNames: [String]  // 色の安定割り当て用（全デバイス名ソート済み）
  var allFilteredRecords: [BatteryRecord]? = nil
  @AppStorage("healthChartXAxisMode") private var xAxisModeRaw: String = HealthChartXAxisMode.date
    .rawValue
  @AppStorage("showOSUpdateMarkers") private var showOSUpdateMarkers: Bool = true
  @State private var plotWidth: CGFloat = 0
  @State private var isChartReady: Bool = false  // 遅延レンダリング用

  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  private var chartHeight: CGFloat {
    dynamicTypeSize.isAccessibilitySize ? 320 : (horizontalSizeClass == .regular ? 280 : 200)
  }
  private let appSettings = AppSettings.shared
  @State private var analysisDataSource = AppSettings.shared.analysisDataSource
  @State private var accentColor = AppSettings.shared.accentColor

  var body: some View {
    #if DEBUG
      let _ = print(
        "[Performance] HealthTrendView.body構築開始 - visibleRecords: \(visibleRecords.count)件")
    #endif

    return VStack(alignment: .leading, spacing: 14) {
      TrendChartTitle(
        systemName: "chart.line.uptrend.xyaxis", tint: accentColor.color,
        title: L10n.string(
          analysisDataSource == .nominal ? "health_trend_nominal" : "health_trend_actual",
          table: "Analytics"))

      chartControls
      if !isChartReady {
        Color.clear.frame(height: chartHeight)
      } else if axisMode == .cycles {
        cycleComparison
      } else {
        healthChartView
      }
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .padding(20)
    .mochiCard()
    .onAppear {
      // 次のランループでChart描画を開始（タブ切り替えアニメーションをブロックしない）
      if !isChartReady {
        DispatchQueue.main.async {
          isChartReady = true
        }
      }
    }
    .onReceive(appSettings.$analysisDataSource.removeDuplicates()) { newValue in
      if analysisDataSource != newValue {
        analysisDataSource = newValue
      }
    }
    .onReceive(appSettings.$accentColor.removeDuplicates()) { newValue in
      if accentColor != newValue {
        accentColor = newValue
      }
    }
  }

  private var axisMode: HealthChartXAxisMode {
    HealthChartXAxisMode(rawValue: xAxisModeRaw) ?? .date
  }

  private var axisPicker: some View {
    Picker(L10n.string("health_axis_mode", table: "Analytics"), selection: $xAxisModeRaw) {
      Text(L10n.string("date", table: "Common")).tag(HealthChartXAxisMode.date.rawValue)
      Text(L10n.string("health_axis_cycles", table: "Analytics"))
        .tag(HealthChartXAxisMode.cycles.rawValue)
    }
    .pickerStyle(.segmented)
    .accessibilityIdentifier("analytics.health.axisMode")
  }

  private var updateToggle: some View {
    OSUpdateToggle(isOn: $showOSUpdateMarkers)
      .accessibilityIdentifier("analytics.health.osMarkers")
  }

  private var chartControls: some View {
    VStack(alignment: .leading, spacing: 10) {
      if axisMode == .cycles {
        axisPicker
      } else if dynamicTypeSize.isAccessibilitySize
        || (horizontalSizeClass == .compact && dynamicTypeSize >= .xxLarge)
      {
        axisPicker
        updateToggle
      } else {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 8) {
            axisPicker.frame(minWidth: 200)
            updateToggle.fixedSize()
          }
          VStack(alignment: .leading, spacing: 8) {
            axisPicker
            updateToggle
          }
        }
      }

      if axisMode == .date {
        ChartRangeSelector(
          selectedRange: $selectedRange,
          canMoveNext: canMoveNext,
          canMovePrevious: canMovePrevious,
          shiftWindow: shiftWindow,
          startDay: startDay,
          endDay: endDay)
      } else {
        Text(L10n.string("cycle_comparison_caption", table: "Analytics"))
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private var emptyMessage: some View {
    Text(L10n.string("no_records_for_device", table: "Analytics"))
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .center)
      .padding()
  }

  private func healthDomain(_ values: some Sequence<Double>) -> ClosedRange<Double> {
    var lower = 68.0
    var upper = 107.0
    for value in values where value.isFinite {
      lower = min(lower, value - 3)
      upper = max(upper, value + 3)
    }
    return max(0, lower)...upper
  }

  @ViewBuilder
  private var cycleComparison: some View {
    let useNominal = analysisDataSource == .nominal
    let points = ChartAnalyticsEnhancements.cycleComparisonPoints(
      from: (allFilteredRecords ?? visibleRecords).map { record in
        let health = useNominal ? record.nominalHealthPercent : record.healthPercent
        return (record.logDate, record.deviceName, record.chartTimelineKey, record.cycleCount, health)
      })
    if points.isEmpty {
      emptyMessage
    } else {
      let series = TrendChartSeries(
        visibleNames: Set(points.map(\.deviceName)), allNames: allDeviceNames)
      comparisonChart(points: points, series: series)
      AccessibleChartLegend(names: series.names, colors: series.colors)
    }
  }

  private func comparisonChart(points: [CycleComparisonPoint], series: TrendChartSeries)
    -> some View
  {
    let cycleLabel = L10n.string("cycle_count", table: "Analytics")
    let capacityLabel = L10n.string(
      analysisDataSource == .nominal ? "nominal_capacity" : "real_capacity", table: "Analytics")
    let deviceLabel = L10n.string("device_name", table: "Common")
    let symbols = series.symbolPoints(points, by: \.timelineKey)

    return Chart {
      ForEach(points) { point in
        LineMark(
          x: .value(cycleLabel, point.cycleCount),
          y: .value(capacityLabel, point.healthPercent),
          series: .value(deviceLabel, point.timelineKey)
        )
        .foregroundStyle(by: .value(deviceLabel, point.deviceName))
        .interpolationMethod(.linear)
        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
      }
      ForEach(symbols) { point in
        PointMark(
          x: .value(cycleLabel, point.cycleCount),
          y: .value(capacityLabel, point.healthPercent)
        )
        .foregroundStyle(by: .value(deviceLabel, point.deviceName))
        .symbolSize(34)
      }
    }
    .chartForegroundStyleScale(domain: series.names, range: series.colors)
    .chartLegend(.hidden)
    .chartXScale(domain: ChartAnalyticsEnhancements.cycleXDomain(for: points))
    .chartXAxis {
      AxisMarks(values: .automatic(desiredCount: dynamicTypeSize >= .xxLarge ? 3 : 5)) { _ in
        AxisGridLine().foregroundStyle(Color.primary.opacity(0.06))
        AxisValueLabel(collisionResolution: .greedy(minimumSpacing: 6))
      }
    }
    .chartYScale(domain: healthDomain(points.lazy.map(\.healthPercent)))
    .chartYAxis { healthAxis }
    .padding(.trailing, 12)
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    .mochiChartRendering()
    .frame(height: chartHeight)
  }

  private var healthAxis: some AxisContent {
    AxisMarks(values: .automatic(desiredCount: 5)) { value in
      AxisGridLine()
        .foregroundStyle(Color.primary.opacity(0.06))
      AxisValueLabel {
        if let percent = value.as(Double.self) {
          Text(percent / 100, format: .percent.precision(.fractionLength(0)))
        }
      }
    }
  }

  // MARK: - チャートビュー（bodyから分離してコンパイラの型チェック負荷を軽減）
  @ViewBuilder
  private var healthChartView: some View {
    let useNominal = analysisDataSource == .nominal
    let finiteRecords = visibleRecords.filter {
      (useNominal ? $0.nominalHealthPercent : $0.healthPercent).isFinite
    }
    if finiteRecords.isEmpty {
      emptyMessage
    } else {
      let series = TrendChartSeries(
        visibleNames: Set(finiteRecords.map(\.deviceName)), allNames: allDeviceNames)
      let chartRecords = ChartAxisHelper.downsampledRecords(
        finiteRecords, startDay: startDay, endDay: endDay)
      let domain = healthDomain(
        finiteRecords.lazy.map { useNominal ? $0.nominalHealthPercent : $0.healthPercent })
      dateChart(chartRecords: chartRecords, series: series, domain: domain)
      AccessibleChartLegend(names: series.names, colors: series.colors)
    }
  }

  private func dateChart(
    chartRecords: [BatteryRecord], series: TrendChartSeries, domain: ClosedRange<Double>
  ) -> some View {
    let dateLabel = L10n.string("date", table: "Common")
    let capacityLabel = L10n.string(
      analysisDataSource == .nominal ? "nominal_capacity" : "real_capacity", table: "Analytics")
    let deviceNameLabel = L10n.string("device_name", table: "Common")
    let useNominal = analysisDataSource == .nominal
    let symbols = series.symbolPoints(chartRecords, by: \.chartTimelineKey)
    let singleDeviceColor =
      (series.names.count == 1 && chartRecords.count >= 2
        && chartRecords.allSatisfy { $0.physicalDeviceID == chartRecords.first?.physicalDeviceID })
      ? series.colors.first : nil

    let updates = OSUpdateMarks(
      records: allFilteredRecords ?? visibleRecords, startDay: startDay, endDay: endDay,
      isEnabled: showOSUpdateMarkers, plotWidth: plotWidth,
      deviceColors: Dictionary(uniqueKeysWithValues: zip(series.names, series.colors)))

    return Chart {
      updates
      if let areaColor = singleDeviceColor {
        ForEach(chartRecords) { record in
          AreaMark(
            x: .value(dateLabel, record.logDate),
            yStart: .value(capacityLabel, domain.lowerBound),
            yEnd: .value(
              capacityLabel,
              useNominal ? record.nominalHealthPercent : record.healthPercent)
          )
          .interpolationMethod(.linear)
          .foregroundStyle(
            LinearGradient(
              colors: [areaColor.opacity(0.16), areaColor.opacity(0.0)],
              startPoint: .top,
              endPoint: .bottom
            )
          )
        }
      }

      ForEach(chartRecords) { record in
        LineMark(
          x: .value(dateLabel, record.logDate),
          y: .value(
            capacityLabel,
            useNominal ? record.nominalHealthPercent : record.healthPercent),
          series: .value(deviceNameLabel, record.chartTimelineKey)
        )
        .foregroundStyle(
          by: .value(deviceNameLabel, record.deviceName)
        )
        .interpolationMethod(.linear)
        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
      }

      ForEach(symbols) { record in
        PointMark(
          x: .value(dateLabel, record.logDate),
          y: .value(capacityLabel, useNominal ? record.nominalHealthPercent : record.healthPercent)
        )
        .foregroundStyle(by: .value(deviceNameLabel, record.deviceName))
        .symbol(.circle)
        .symbolSize(34)
      }
    }
    .chartForegroundStyleScale(
      domain: series.names,
      range: series.colors
    )
    .chartLegend(.hidden)
    .chartYScale(domain: domain)
    .chartXAxis {
      let (strideComponent, strideCount, labelFormat) =
        ChartAxisHelper.calculateXAxisStride(
          startDay: startDay, endDay: endDay, isCompact: horizontalSizeClass == .compact)

      AxisMarks(values: .stride(by: strideComponent, count: strideCount)) { value in
        AxisGridLine()
          .foregroundStyle(Color.primary.opacity(0.06))

        AxisValueLabel(collisionResolution: .greedy(minimumSpacing: 6)) {
          if let date = value.as(Date.self) {
            switch labelFormat {
            case .monthDay:
              Text(date.formatted(.dateTime.month(.defaultDigits).day()))
            case .monthOnly:
              Text(date.formatted(.dateTime.month(.defaultDigits)))
            case .yearOnly:
              Text(date.formatted(.dateTime.year()))
            }
          }
        }
      }
    }
    .chartXScale(domain: updates.dateDomain)
    .chartYAxis { healthAxis }
    .trendPlotStyle(width: $plotWidth, hasMarkers: !updates.isEmpty)
    // 数値軸だけ文字サイズの上限を設け、凡例と統計には利用者の設定を反映する。
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    .mochiChartRendering()
    .frame(height: chartHeight)
  }
}

#Preview {
  HealthTrendView(
    visibleRecords: [],
    startDay: Date(),
    endDay: Date(),
    unit: .day,
    selectedRange: .constant(.oneMonth),
    canMoveNext: false,
    canMovePrevious: false,
    shiftWindow: { _ in },
    allDeviceNames: []
  )
}
