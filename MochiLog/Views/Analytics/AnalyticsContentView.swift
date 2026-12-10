import SwiftUI

/// 分析画面のコンテンツビュー（バックグラウンドでデータ準備）
/// AnalyticsViewから使用される実データ表示用のコンポーネント
@MainActor
struct AnalyticsContentView: View {
  let records: [BatteryRecord]
  var dataRevision: Int = 0
  @Binding var selectedDevice: String?
  let cachedDeviceNames: [String]
  @Binding var selectedRange: RangePreset
  @AppStorage("cycleChartRange") private var cycleRange: RangePreset = .auto
  @State private var cycleWindowEnd = Date()
  private var independentCharts: Bool { UIDevice.current.userInterfaceIdiom == .pad }
  @Binding var windowEnd: Date

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @State private var availableWidth: CGFloat = 0
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass

  // MARK: - バックグラウンド計算用の状態
  @State private var isLoading = true
  @State private var cachedFilteredRecords: [BatteryRecord] = []
  @State private var cachedVisibleRecords: [BatteryRecord] = []  // 統計用（期間内のみ）
  @State private var cachedChartRecords: [BatteryRecord] = []  // グラフ用（前後バッファ付き）
  @State private var cachedAllDeviceNames: [String] = []  // チャート用デバイス名（cachedChartRecordsと同期）
  @State private var cachedStartDay: Date = Date()
  @State private var cachedEndDay: Date = Date()
  @State private var cachedUnit: AppSettings.ChartUnit = .day
  @State private var cachedCanMoveNext: Bool = false
  @State private var cachedCanMovePrevious: Bool = false
  @State private var lastQuickSignature: Int?
  @State private var lastParametersHash: Int?
  @State private var isPreparingChartData: Bool = false
  @State private var pendingParametersHash: Int?

  // MARK: - フィルタ済みレコード
  private var filteredRecords: [BatteryRecord] {
    cachedFilteredRecords
  }

  // MARK: - ナビゲーション
  private var effectiveRangeForNavigation: RangePreset {
    if selectedRange != .auto { return selectedRange }
    let now = Date()
    let pastRecords = filteredRecords.filter { $0.logDate <= now }
    let sourceRecords = pastRecords.isEmpty ? filteredRecords : pastRecords
    return ChartWindowNavigator.autoRange(for: sourceRecords)
  }

  private var effectiveWindowEndForNavigation: Date {
    if selectedRange != .auto { return windowEnd }
    return ChartWindowNavigator.effectiveEndDate(
      for: filteredRecords.map(\.logDate),
      windowEnd: windowEnd, range: selectedRange)
  }

  private var canMoveNext: Bool {
    selectedRange != .auto
      && ChartWindowNavigator.canMoveNext(
        currentEnd: effectiveWindowEndForNavigation,
        range: effectiveRangeForNavigation,
        records: filteredRecords)
  }

  private var canMovePrevious: Bool {
    selectedRange != .auto
      && ChartWindowNavigator.canMovePrevious(
        currentEnd: effectiveWindowEndForNavigation,
        range: effectiveRangeForNavigation,
        records: filteredRecords)
  }

  private func shiftWindow(backward: Bool) {
    windowEnd = ChartWindowNavigator.shiftWindow(
      currentEnd: effectiveWindowEndForNavigation,
      backward: backward,
      range: effectiveRangeForNavigation,
      records: filteredRecords
    )
  }

  private var cycleShiftWindow: ((Bool) -> Void)? {
    if independentCharts { return nil }
    return { shiftWindow(backward: $0) }
  }

  private func cycleTrend(unit: AppSettings.ChartUnit) -> some View {
    CycleTrendView(
      allRecords: cachedFilteredRecords, unit: unit,
      initialRange: selectedRange, allDeviceNames: cachedAllDeviceNames,
      sharedSelectedRange: independentCharts ? $cycleRange : $selectedRange,
      sharedWindowEnd: independentCharts ? $cycleWindowEnd : $windowEnd,
      sharedCanMoveNext: independentCharts ? nil : cachedCanMoveNext,
      sharedCanMovePrevious: independentCharts ? nil : cachedCanMovePrevious,
      sharedShiftWindow: cycleShiftWindow,
      sharedWindowEndValue: independentCharts ? cycleWindowEnd : windowEnd,
      sharedVisibleRecords: independentCharts ? nil : cachedChartRecords,
      sharedStartDay: independentCharts ? nil : cachedStartDay,
      sharedEndDay: independentCharts ? nil : cachedEndDay)
  }

  var body: some View {
    #if DEBUG
      let _ = print(
        "[Performance] AnalyticsContentView.body構築 - isLoading: \(isLoading), cachedVisibleRecords: \(cachedVisibleRecords.count)件"
      )
    #endif

    ZStack {
      if isLoading && cachedVisibleRecords.isEmpty {
        // 初回ローディング中
        VStack(spacing: 16) {
          ProgressView()
            .scaleEffect(1.2)
          Text(L10n.string("preparing_data", table: "Home"))
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        // コンテンツ表示
        ScrollView {
          LazyVStack(spacing: 20) {
            // デバイス選択ピッカー（スクロールと一緒に動く）
            DevicePickerView(deviceNames: cachedDeviceNames, selectedDevice: $selectedDevice)

            // iPad: 2列レイアウト、iPhone: 1列レイアウト
            if horizontalSizeClass == .regular && availableWidth >= 740
              && !dynamicTypeSize.isAccessibilitySize
            {
              // iPad向け：グラフと統計を同じ幅にまとめる
              VStack(spacing: 20) {
                // iPad向け2列グリッド
                HStack(alignment: .top, spacing: 20) {
                  // ヘルス推移グラフ
                  HealthTrendView(
                    visibleRecords: cachedChartRecords,
                    startDay: cachedStartDay,
                    endDay: cachedEndDay,
                    unit: cachedUnit,
                    selectedRange: $selectedRange,
                    canMoveNext: cachedCanMoveNext,
                    canMovePrevious: cachedCanMovePrevious,
                    shiftWindow: shiftWindow,
                    allDeviceNames: cachedAllDeviceNames
                  )

                  // サイクル推移グラフ
                  cycleTrend(unit: cachedUnit)
                }

                // 統計情報（iPad）
                if !cachedFilteredRecords.isEmpty {
                  StatisticsView(filteredRecords: cachedVisibleRecords)
                }
              }
              .frame(maxWidth: 1200)
            } else {
              // iPhone向け1列レイアウト
              // ヘルス推移グラフ
              HealthTrendView(
                visibleRecords: cachedChartRecords,
                startDay: cachedStartDay,
                endDay: cachedEndDay,
                unit: cachedUnit,
                selectedRange: $selectedRange,
                canMoveNext: cachedCanMoveNext,
                canMovePrevious: cachedCanMovePrevious,
                shiftWindow: shiftWindow,
                allDeviceNames: cachedAllDeviceNames
              )

              // サイクル推移グラフ（iPhoneでは親と期間を共有）
              cycleTrend(unit: cachedUnit)

              // 統計情報（iPhone）
              if !cachedFilteredRecords.isEmpty {
                StatisticsView(filteredRecords: cachedVisibleRecords)
              }
            }
          }
          .frame(maxWidth: 1200)
          .padding(horizontalSizeClass == .regular ? 24 : 16)
          .frame(maxWidth: .infinity)
        }
      }

      if isLoading && !cachedVisibleRecords.isEmpty {
        VStack(spacing: 8) {
          ProgressView()
            .scaleEffect(1.0)
          Text(L10n.string("preparing_data", table: "Home"))
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .mochiLoadingSurface(cornerRadius: 12)
        .allowsHitTesting(false)
      }
    }
    .background {
      GeometryReader { geometry in
        Color.clear
          .onAppear { availableWidth = geometry.size.width }
          .onChange(of: geometry.size.width) { availableWidth = $0 }
      }
    }
    .onAppear {
      #if DEBUG
        let startTime = CFAbsoluteTimeGetCurrent()
        print("[Performance] AnalyticsContentView.onAppear開始")
      #endif

      prepareFilteredRecordsIfNeeded()

      #if DEBUG
        let elapsed = (CFAbsoluteTimeGetCurrent() - startTime) * 1000
        print("[Performance] AnalyticsContentView.onAppear完了: \(String(format: "%.2f", elapsed))ms")
      #endif
    }
    .onChange(of: dataRevision) { _ in
      prepareFilteredRecordsIfNeeded()
    }
    .onChange(of: selectedDevice) { _ in
      prepareFilteredRecordsIfNeeded()
    }
    .onChange(of: windowEnd) { _ in
      prepareChartDataIfNeeded()
    }
    .onChange(of: selectedRange) { _ in
      prepareChartDataIfNeeded()
    }
  }

  // MARK: - フィルタ済みレコードを準備
  private func prepareFilteredRecordsIfNeeded() {
    #if DEBUG
      let startTime = CFAbsoluteTimeGetCurrent()
    #endif

    let quickSignature = Self.quickSignature(records: records, selectedDevice: selectedDevice)
    if quickSignature == lastQuickSignature, lastParametersHash != nil {
      #if DEBUG
        print("[Performance] prepareFilteredRecordsIfNeededスキップ（キャッシュ有効）")
      #endif
      return
    }

    #if DEBUG
      print("[Performance] prepareFilteredRecordsIfNeeded開始")
    #endif

    let deviceFiltered: [BatteryRecord]
    if let device = selectedDevice {
      deviceFiltered = records.filter { $0.deviceName == device }
    } else {
      deviceFiltered = records
    }
    // 補助測定値欠落の異常なサイクル巻き戻り記録（Watch等の初期値再送スパイク）はグラフ・統計から除外する
    let anomalousIDs = StaleCarryoverRecords.anomalousRegressionRecordIDs(in: deviceFiltered)
    cachedFilteredRecords =
      anomalousIDs.isEmpty
      ? deviceFiltered
      : deviceFiltered.filter { !anomalousIDs.contains($0.id) }

    lastQuickSignature = quickSignature

    #if DEBUG
      let elapsed = (CFAbsoluteTimeGetCurrent() - startTime) * 1000
      print("[Performance] prepareFilteredRecordsIfNeeded完了: \(String(format: "%.2f", elapsed))ms")
    #endif

    prepareChartDataIfNeeded()
  }

  // MARK: - バックグラウンドでチャートデータを準備
  @MainActor
  private func prepareChartDataIfNeeded() {
    #if DEBUG
      let startTime = CFAbsoluteTimeGetCurrent()
    #endif

    // パラメータの同値チェック（Hasherを1インスタンスで完結させることでiOS 16の再現性を保証）
    let parametersHash = Self.makeParametersHash(
      records: cachedFilteredRecords,
      windowEnd: windowEnd,
      selectedRange: selectedRange,
      selectedDevice: selectedDevice,
      allDeviceNames: cachedDeviceNames
    )

    // 変更がなければスキップ（先行ローディングが残らないよう確実に解除）
    if parametersHash == lastParametersHash {
      if !isPreparingChartData {
        isLoading = false
      }
      #if DEBUG
        print("[Performance] prepareChartDataIfNeededスキップ（パラメータ未変更）")
      #endif
      return
    }

    if isPreparingChartData {
      pendingParametersHash = parametersHash
      #if DEBUG
        print("[Performance] prepareChartDataIfNeeded保留（処理中）- メインスレッドブロック対策")
      #endif
      return
    }

    #if DEBUG
      print(
        "[Performance] prepareChartDataIfNeeded開始 - records: \(cachedFilteredRecords.count)件, range: \(selectedRange.rawValue)"
      )
    #endif
    isPreparingChartData = true
    isLoading = true

    // スナップショットを取得（デバイス切り替え時のクラッシュ防止）
    let filteredSnapshot = cachedFilteredRecords
    let recordDates = filteredSnapshot.map { $0.logDate }
    let currentWindowEnd = windowEnd
    let currentRange = selectedRange

    // DataStore が保持するソート済みデバイス名リストをそのまま再利用する
    let allDeviceNamesSnapshot = cachedDeviceNames

    // ウィンドウ計算はMainActorで実行（軽量）
    #if DEBUG
      let windowStartTime = CFAbsoluteTimeGetCurrent()
    #endif
    let result = computeWindow(
      recordDates: recordDates,
      windowEnd: currentWindowEnd,
      range: currentRange
    )
    #if DEBUG
      let windowElapsed = (CFAbsoluteTimeGetCurrent() - windowStartTime) * 1000
      print(
        "[Performance] prepareChartDataIfNeeded - ウィンドウ計算: \(String(format: "%.2f", windowElapsed))ms"
      )
    #endif

    // Task.detached で非同期実行（DispatchQueue + @MainActor の混在を排除）
    Task.detached(priority: .userInitiated) {
      #if DEBUG
        let bgStartTime = CFAbsoluteTimeGetCurrent()
      #endif

      // 可視インデックスをバックグラウンドで計算（日範囲比較で startOfDay の反復を排除）
      let calendar = Calendar.current
      let startDay = result.startDay
      let endDay = result.endDay
      let nextDayAfterEnd = calendar.date(byAdding: .day, value: 1, to: endDay)
      var visibleIndexes: [Int] = []
      visibleIndexes.reserveCapacity(recordDates.count)
      for (index, date) in recordDates.enumerated() {
        let inWindow: Bool
        if let nextDayAfterEnd {
          inWindow = date >= startDay && date < nextDayAfterEnd
        } else {
          let d = calendar.startOfDay(for: date)
          inWindow = d >= startDay && d <= endDay
        }
        if inWindow { visibleIndexes.append(index) }
      }

      #if DEBUG
        let bgElapsed = (CFAbsoluteTimeGetCurrent() - bgStartTime) * 1000
        print(
          "[Performance] prepareChartDataIfNeeded - バックグラウンド処理: \(String(format: "%.2f", bgElapsed))ms, 可視レコード: \(visibleIndexes.count)件"
        )
      #endif

      // MainActor に戻って UI 更新
      await MainActor.run {
        let latestHash = Self.makeParametersHash(
          records: cachedFilteredRecords,
          windowEnd: windowEnd, selectedRange: selectedRange, selectedDevice: selectedDevice,
          allDeviceNames: cachedDeviceNames)
        guard latestHash == parametersHash else {
          isPreparingChartData = false
          pendingParametersHash = nil
          prepareChartDataIfNeeded()
          return
        }
        #if DEBUG
          let uiUpdateStartTime = CFAbsoluteTimeGetCurrent()
        #endif

        let visibleStart = result.startDay
        let visibleEnd = result.endDay

        // 統計用
        cachedVisibleRecords = visibleIndexes.map { filteredSnapshot[$0] }

        // チャート描画用
        cachedChartRecords = ChartWindowNavigator.visibleRecordsWithContext(
          in: filteredSnapshot,
          start: visibleStart,
          end: visibleEnd
        )

        cachedStartDay = visibleStart
        cachedEndDay = visibleEnd
        cachedUnit = result.unit
        cachedAllDeviceNames = allDeviceNamesSnapshot
        if currentRange == .auto {
          cachedCanMoveNext = false
          cachedCanMovePrevious = false
        } else {
          cachedCanMoveNext = ChartWindowNavigator.canMoveNext(
            currentEnd: currentWindowEnd, range: currentRange, records: filteredSnapshot)
          cachedCanMovePrevious = ChartWindowNavigator.canMovePrevious(
            currentEnd: currentWindowEnd, range: currentRange, records: filteredSnapshot)
        }
        lastParametersHash = parametersHash

        #if DEBUG
          let uiUpdateElapsed = (CFAbsoluteTimeGetCurrent() - uiUpdateStartTime) * 1000
          let totalElapsed = (CFAbsoluteTimeGetCurrent() - startTime) * 1000
          print(
            "[Performance] prepareChartDataIfNeeded - UI更新: \(String(format: "%.2f", uiUpdateElapsed))ms"
          )
          print(
            "[Performance] prepareChartDataIfNeeded完了（合計）: \(String(format: "%.2f", totalElapsed))ms"
          )
          print("[Performance] isLoadingをfalseに設定")
        #endif

        isLoading = false
        isPreparingChartData = false

        // 完了後に現在値を同じハッシュ関数で再計算し、変化があれば再実行
        let currentHash = Self.makeParametersHash(
          records: cachedFilteredRecords,
          windowEnd: windowEnd,
          selectedRange: selectedRange,
          selectedDevice: selectedDevice,
          allDeviceNames: cachedDeviceNames
        )

        if parametersHash != currentHash || pendingParametersHash != nil {
          pendingParametersHash = nil
          #if DEBUG
            print("[Performance] prepareChartDataIfNeeded - パラメータ変更検出、再実行")
          #endif
          prepareChartDataIfNeeded()
        }
      }
    }
  }

  /// パラメータハッシュを計算（同一入力で常に同じ値を返す安定ハッシュ）
  private static func makeParametersHash(
    records: [BatteryRecord],
    windowEnd: Date,
    selectedRange: RangePreset,
    selectedDevice: String?,
    allDeviceNames: [String]
  ) -> Int {
    var hasher = Hasher()
    hasher.combine(quickSignature(records: records, selectedDevice: selectedDevice))
    hasher.combine(windowEnd)
    hasher.combine(selectedRange)
    hasher.combine(selectedDevice)
    hasher.combine(allDeviceNames)
    return hasher.finalize()
  }

  @MainActor
  private func computeWindow(
    recordDates: [Date],
    windowEnd: Date,
    range: RangePreset
  ) -> (startDay: Date, endDay: Date, unit: AppSettings.ChartUnit) {
    ChartWindowNavigator.computeChartWindow(
      recordDates: recordDates, windowEnd: windowEnd, range: range)
  }

  private static func quickSignature(
    records: [BatteryRecord],
    selectedDevice: String?
  ) -> Int {
    ChartWindowNavigator.recordSignature(records, selectedDevice: selectedDevice)
  }
}
