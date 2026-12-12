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
      HStack(alignment: .center, spacing: 10) {
        MochiIconBadge(
          systemName: "chart.line.uptrend.xyaxis",
          tint: accentColor.color,
          size: 30,
          iconFont: .caption.weight(.semibold)
        )
        Text(
          L10n.string(
            analysisDataSource == .nominal
              ? "health_trend_nominal" : "health_trend_actual",
            table: "Analytics")
        )
        .font(.headline)
      }

      if visibleRecords.isEmpty {
        Text(L10n.string("no_records_for_device", table: "Analytics"))
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .center)
          .padding()
      } else {
        // チャートコントロール：範囲のみ（表示単位は親が決定）
        ChartRangeSelector(
          selectedRange: $selectedRange,
          canMoveNext: canMoveNext,
          canMovePrevious: canMovePrevious,
          shiftWindow: shiftWindow,
          startDay: startDay,
          endDay: endDay
        )

        if isChartReady {
          let chartRecords = ChartAxisHelper.downsampledRecords(
            visibleRecords, startDay: startDay, endDay: endDay)
          let series = resolveVisibleSeries(for: chartRecords, allNames: allDeviceNames)

          healthChartView(
            chartRecords: chartRecords, visibleDeviceNames: series.names,
            visibleDeviceColors: series.colors
          )
          AccessibleChartLegend(names: series.names, colors: series.colors)
        } else {
          Color.clear
            .frame(height: chartHeight)
        }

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

  /// 表示対象デバイス名とその固定配色を O(D) で計算する
  private func resolveVisibleSeries(
    for chartRecords: [BatteryRecord], allNames: [String]
  ) -> (names: [String], colors: [Color]) {
    var deviceNameIndex: [String: Int] = [:]
    deviceNameIndex.reserveCapacity(allNames.count)
    for (index, name) in allNames.enumerated() where deviceNameIndex[name] == nil {
      deviceNameIndex[name] = index
    }
    var visibleNameSet = Set<String>()
    for record in chartRecords { visibleNameSet.insert(record.deviceName) }
    let visibleDeviceNames = visibleNameSet.sorted()
    let palette = ChartAxisHelper.deviceColorPalette
    let visibleDeviceColors = visibleDeviceNames.map { deviceName -> Color in
      if let index = deviceNameIndex[deviceName] {
        return palette[index % palette.count]
      }
      // フォールバック: allDeviceNamesにない場合はデバイス名のハッシュから色を選択
      #if DEBUG
        print("[Warning] Device '\(deviceName)' not found in allDeviceNames, using fallback color")
      #endif
      let fallbackIndex = Int(UInt(bitPattern: deviceName.hashValue) % UInt(palette.count))
      return palette[fallbackIndex]
    }
    return (visibleDeviceNames, visibleDeviceColors)
  }

  private var healthDomain: ClosedRange<Double> {
    let useNominal = analysisDataSource == .nominal
    var minVal: Double?
    var maxVal: Double?
    for record in visibleRecords {
      let value = useNominal ? record.nominalHealthPercent : record.healthPercent
      guard value.isFinite else { continue }
      if let curMin = minVal {
        if value < curMin { minVal = value }
      } else {
        minVal = value
      }
      if let curMax = maxVal {
        if value > curMax { maxVal = value }
      } else {
        maxVal = value
      }
    }
    return min(68, (minVal ?? 68) - 3)...max(107, (maxVal ?? 107) + 3)
  }

  // MARK: - チャートビュー（bodyから分離してコンパイラの型チェック負荷を軽減）
  @ViewBuilder
  private func healthChartView(
    chartRecords: [BatteryRecord], visibleDeviceNames: [String], visibleDeviceColors: [Color]
  ) -> some View {
    let dateLabel = L10n.string("date", table: "Common")
    let capacityLabel = L10n.string("real_capacity", table: "Analytics")
    let deviceNameLabel = L10n.string("device_name", table: "Common")
    let useNominal = analysisDataSource == .nominal
    let domain = healthDomain
    let finiteRecords = chartRecords.filter {
      (useNominal ? $0.nominalHealthPercent : $0.healthPercent).isFinite
    }
    let singleDeviceColor =
      (visibleDeviceNames.count == 1 && finiteRecords.count >= 2)
      ? visibleDeviceColors.first : nil

    Chart {
      if let areaColor = singleDeviceColor {
        ForEach(finiteRecords) { record in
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

      ForEach(finiteRecords) { record in
        LineMark(
          x: .value(dateLabel, record.logDate),
          y: .value(
            capacityLabel,
            useNominal ? record.nominalHealthPercent : record.healthPercent)
        )
        .foregroundStyle(
          by: .value(deviceNameLabel, record.deviceName)
        )
        .interpolationMethod(.linear)
        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
      }

      if !finiteRecords.isEmpty {
        let deviceGroups = Dictionary(grouping: finiteRecords) { $0.deviceName }

        ForEach(visibleDeviceNames, id: \.self) { deviceName in
          let deviceRecords = deviceGroups[deviceName] ?? []
          let thinningFactor = max(1, deviceRecords.count / 10)

          ForEach(
            Array(
              deviceRecords.enumerated().filter {
                $0.offset % thinningFactor == 0 || $0.offset == deviceRecords.count - 1
              }),
            id: \.element.id
          ) { _, pointRecord in
            PointMark(
              x: .value(dateLabel, pointRecord.logDate),
              y: .value(
                capacityLabel,
                useNominal ? pointRecord.nominalHealthPercent : pointRecord.healthPercent)
            )
            .foregroundStyle(
              by: .value(deviceNameLabel, pointRecord.deviceName)
            )
            .symbol(.circle)
            .symbolSize(34)
          }
        }
      }
    }
    .chartForegroundStyleScale(
      domain: visibleDeviceNames,
      range: visibleDeviceColors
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

        AxisValueLabel {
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
    .chartXScale(
      domain: startDay...(Calendar.current.date(byAdding: .day, value: 1, to: endDay) ?? endDay)
    )
    .chartYAxis {
      AxisMarks(values: .automatic(desiredCount: 5)) { value in
        AxisGridLine()
          .foregroundStyle(Color.primary.opacity(0.06))
        AxisValueLabel {
          if let intValue = value.as(Double.self) {
            Text(intValue / 100, format: .percent.precision(.fractionLength(0)))
          }
        }
      }
    }
    .chartPlotStyle { plotArea in
      plotArea
        .clipped()
        .padding(.trailing, 24)
    }
    // Keep numeric axes legible without letting them consume the entire plot.
    // The external legend and the surrounding statistics retain the user's text size.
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
