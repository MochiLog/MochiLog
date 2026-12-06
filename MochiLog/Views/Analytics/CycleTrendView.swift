import Charts
import Combine
import SwiftUI

struct CycleTrendView: View {
  let allRecords: [BatteryRecord]  // フィルタ前の全レコード（期間計算用）
  let unit: AppSettings.ChartUnit
  @State private var isChartReady: Bool = false  // 遅延レンダリング用
  var initialRange: RangePreset = .oneMonth  // 初期レンジ（サンプルモード用）
  var allDeviceNames: [String]?  // 全デバイス名（色固定用、nilの場合はallRecordsから計算）

  // iPhone用：親から渡される期間情報（Bindingがある場合は親と同期）
  var sharedSelectedRange: Binding<RangePreset>?
  var sharedWindowEnd: Binding<Date>?
  var sharedCanMoveNext: Bool?
  var sharedCanMovePrevious: Bool?
  var sharedShiftWindow: ((Bool) -> Void)?

  // iPhone用：windowEndの実値（SwiftUIのdiff検知用、Binding経由だと再描画がトリガーされない）
  var sharedWindowEndValue: Date?

  // iPhone連動時：親が計算済みのチャートデータと期間を流用し、再計算を完全に省く
  var sharedVisibleRecords: [BatteryRecord]? = nil
  var sharedStartDay: Date? = nil
  var sharedEndDay: Date? = nil

  // iPad用：独自の期間設定
  @State private var localSelectedRange: RangePreset = .oneMonth
  @State private var localWindowEnd: Date = Date()
  @State private var hasInitialized: Bool = false
  @State private var isUserInteracted: Bool = false
  @State private var accentColor = AppSettings.shared.accentColor

  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  private var chartHeight: CGFloat {
    dynamicTypeSize.isAccessibilitySize ? 320 : (horizontalSizeClass == .regular ? 280 : 200)
  }

  // 使用する期間設定（親から渡されていれば親の値、なければローカル）
  private var selectedRange: RangePreset {
    sharedSelectedRange?.wrappedValue ?? localSelectedRange
  }

  private var windowEnd: Date {
    sharedWindowEndValue ?? sharedWindowEnd?.wrappedValue ?? localWindowEnd
  }

  /// 全レコードのデバイス名（ソート済み）— 色の安定割り当て用
  private var sortedAllDeviceNames: [String] {
    allDeviceNames ?? Array(Set(allRecords.map { $0.deviceName })).sorted()
  }

  private func shiftWindow(backward: Bool) {
    if let sharedShift = sharedShiftWindow {
      sharedShift(backward)
    } else {
      let dates = allRecords.map(\.logDate)
      let effectiveRange = ChartWindowNavigator.effectiveRange(for: dates, range: selectedRange)
      let effectiveEnd = ChartWindowNavigator.effectiveEndDate(
        for: dates, windowEnd: windowEnd, range: selectedRange)
      let newEnd = ChartWindowNavigator.shiftWindow(
        currentEnd: effectiveEnd,
        backward: backward,
        range: effectiveRange,
        records: allRecords
      )
      if let sharedWindowEnd {
        sharedWindowEnd.wrappedValue = newEnd
      } else {
        localWindowEnd = newEnd
      }
    }
  }

  var body: some View {
    let range = selectedRange
    let end = windowEnd
    let resolvedStartDay: Date
    let resolvedEndDay: Date
    let resolvedVisibleRecords: [BatteryRecord]
    let resolvedCanMoveNext: Bool
    let resolvedCanMovePrevious: Bool

    if let precomputedVisible = sharedVisibleRecords,
      let precomputedStart = sharedStartDay,
      let precomputedEnd = sharedEndDay
    {
      resolvedStartDay = precomputedStart
      resolvedEndDay = precomputedEnd
      resolvedVisibleRecords = precomputedVisible
      resolvedCanMoveNext = range != .auto && (sharedCanMoveNext ?? false)
      resolvedCanMovePrevious = range != .auto && (sharedCanMovePrevious ?? false)
    } else {
      let recordDates = allRecords.map(\.logDate)
      let window = ChartWindowNavigator.computeChartWindow(
        recordDates: recordDates, windowEnd: end, range: range)
      resolvedStartDay = window.startDay
      resolvedEndDay = window.endDay
      resolvedVisibleRecords = ChartWindowNavigator.visibleRecordsWithContext(
        in: allRecords,
        start: window.startDay,
        end: window.endDay
      )
      if range == .auto {
        resolvedCanMoveNext = false
        resolvedCanMovePrevious = false
      } else {
        resolvedCanMoveNext =
          sharedCanMoveNext
          ?? ChartWindowNavigator.canMoveNext(
            currentEnd: end, range: range, records: allRecords)
        resolvedCanMovePrevious =
          sharedCanMovePrevious
          ?? ChartWindowNavigator.canMovePrevious(
            currentEnd: end, range: range, records: allRecords)
      }
    }

    #if DEBUG
      let _ = print(
        "[Performance] CycleTrendView.body構築開始 - allRecords: \(allRecords.count)件, visible: \(resolvedVisibleRecords.count)件"
      )
    #endif

    return VStack(alignment: .leading, spacing: 14) {
      HStack(alignment: .center, spacing: 10) {
        MochiIconBadge(
          systemName: "arrow.triangle.2.circlepath",
          tint: accentColor.color,
          size: 30,
          iconFont: .caption.weight(.semibold)
        )
        Text(L10n.string("cycle_trend", table: "Analytics"))
          .font(.headline)
      }

      if allRecords.isEmpty {
        Text(L10n.string("no_records_for_device", table: "Analytics"))
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .center)
          .padding()
      } else {
        // iPad向け期間セレクター
        if horizontalSizeClass == .regular || UIDevice.current.userInterfaceIdiom == .pad {
          ChartRangeSelector(
            selectedRange: Binding(
              get: { selectedRange },
              set: {
                isUserInteracted = true
                if let sharedSelectedRange {
                  sharedSelectedRange.wrappedValue = $0
                  if sharedShiftWindow == nil, let sharedWindowEnd {
                    sharedWindowEnd.wrappedValue =
                      ChartWindowNavigator.adjustedWindowEndForRangeChange(
                        range: $0, currentEnd: windowEnd, records: allRecords)
                  }
                } else {
                  localSelectedRange = $0
                  localWindowEnd = ChartWindowNavigator.adjustedWindowEndForRangeChange(
                    range: $0, currentEnd: localWindowEnd, records: allRecords)
                }
              }
            ),
            canMoveNext: resolvedCanMoveNext,
            canMovePrevious: resolvedCanMovePrevious,
            shiftWindow: { backward in
              isUserInteracted = true
              shiftWindow(backward: backward)
            },
            startDay: resolvedStartDay,
            endDay: resolvedEndDay,
            identifierPrefix: "chart.cycle"
          )
        }

        if isChartReady {
          let chartRecords = ChartAxisHelper.downsampledRecords(
            resolvedVisibleRecords, startDay: resolvedStartDay, endDay: resolvedEndDay)
          let series = resolveVisibleSeries(for: chartRecords, allNames: sortedAllDeviceNames)
          let maxCycle = resolvedVisibleRecords.reduce(0) { max($0, $1.cycleCount) }

          cycleChartView(
            chartRecords: chartRecords,
            visibleDeviceNames: series.names,
            visibleDeviceColors: series.colors,
            startDay: resolvedStartDay,
            endDay: resolvedEndDay,
            maxCycle: maxCycle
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
    .onReceive(AppSettings.shared.$accentColor.removeDuplicates()) { newValue in
      if accentColor != newValue { accentColor = newValue }
    }
    .onAppear {
      // 初期レンジを設定（一度だけ、親から渡されていない場合のみ）
      if !hasInitialized && sharedSelectedRange == nil {
        localSelectedRange = initialRange
        localWindowEnd = ChartWindowNavigator.initializeWindowEnd(
          for: allRecords, range: initialRange)
        hasInitialized = true
      }
      if !hasInitialized, sharedShiftWindow == nil, let sharedWindowEnd {
        sharedWindowEnd.wrappedValue = ChartWindowNavigator.adjustedWindowEndForRangeChange(
          range: selectedRange, currentEnd: windowEnd, records: allRecords)
        hasInitialized = true
      }
      // 次のランループでChart描画を開始（タブ切り替えアニメーションをブロックしない）
      if !isChartReady {
        DispatchQueue.main.async {
          isChartReady = true
        }
      }
    }
    .onChange(
      of: sharedShiftWindow == nil
        ? ChartWindowNavigator.recordSignature(allRecords, selectedDevice: nil) : 0
    ) { _ in
      guard sharedShiftWindow == nil else { return }
      let newEnd = ChartWindowNavigator.adjustedWindowEndForRangeChange(
        range: selectedRange, currentEnd: windowEnd, records: allRecords)
      if let sharedWindowEnd {
        sharedWindowEnd.wrappedValue = newEnd
      } else {
        localWindowEnd = newEnd
      }
    }
    .onChange(of: initialRange) { _ in
      // iPad独立モードで、ユーザー操作がまだない場合は initialRange の変更に追従
      // （サンプルモード開始時などに外部から3年レンジを設定できるようにする）
      if !isUserInteracted && sharedSelectedRange == nil {
        localSelectedRange = initialRange
        localWindowEnd = ChartWindowNavigator.initializeWindowEnd(
          for: allRecords, range: initialRange)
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
      // フォールバック: sortedAllDeviceNamesにない場合はデバイス名のハッシュから色を選択
      #if DEBUG
        print(
          "[Warning] Device '\(deviceName)' not found in sortedAllDeviceNames, using fallback color"
        )
      #endif
      let fallbackIndex = Int(UInt(bitPattern: deviceName.hashValue) % UInt(palette.count))
      return palette[fallbackIndex]
    }
    return (visibleDeviceNames, visibleDeviceColors)
  }

  // MARK: - チャートビュー（bodyから分離してコンパイラの型チェック負荷を軽減）
  @ViewBuilder
  private func cycleChartView(
    chartRecords: [BatteryRecord],
    visibleDeviceNames: [String],
    visibleDeviceColors: [Color],
    startDay: Date,
    endDay: Date,
    maxCycle: Int
  ) -> some View {
    let dateLabel = L10n.string("date", table: "Common")
    let cycleCountLabel = L10n.string("cycle_count", table: "Analytics")
    let deviceNameLabel = L10n.string("device_name", table: "Common")
    let singleDeviceColor =
      (visibleDeviceNames.count == 1 && chartRecords.count >= 2)
      ? visibleDeviceColors.first : nil

    Chart {
      if let areaColor = singleDeviceColor {
        ForEach(chartRecords) { record in
          AreaMark(
            x: .value(dateLabel, record.logDate),
            yStart: .value(cycleCountLabel, 0),
            yEnd: .value(cycleCountLabel, record.cycleCount)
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
          y: .value(cycleCountLabel, record.cycleCount)
        )
        .foregroundStyle(
          by: .value(deviceNameLabel, record.deviceName)
        )
        .interpolationMethod(.linear)
        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
      }

      if !chartRecords.isEmpty {
        let deviceGroups = Dictionary(grouping: chartRecords) { $0.deviceName }

        ForEach(visibleDeviceNames, id: \.self) { deviceName in
          let deviceRecords = deviceGroups[deviceName] ?? []
          let thinningFactor = max(1, deviceRecords.count / 10)

          ForEach(
            Array(deviceRecords.enumerated().filter { $0.offset % thinningFactor == 0 }),
            id: \.element.id
          ) { _, pointRecord in
            PointMark(
              x: .value(dateLabel, pointRecord.logDate),
              y: .value(cycleCountLabel, pointRecord.cycleCount)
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
    .chartYScale(
      domain: 0...max(10, Double(maxCycle) * 1.15)
    )
    .chartYAxis {
      AxisMarks(values: .automatic(desiredCount: 5)) { value in
        AxisGridLine()
          .foregroundStyle(Color.primary.opacity(0.06))
        AxisValueLabel()
      }
    }
    .chartXScale(
      domain: startDay...(Calendar.current.date(byAdding: .day, value: 1, to: endDay) ?? endDay)
    )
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
  CycleTrendView(
    allRecords: [],
    unit: .day
  )
}
