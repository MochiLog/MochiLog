import Combine
import SwiftUI

// MARK: - 分析ビュー
struct AnalyticsView: View {
  @State private var selectedDevice: String?
  private let appSettings = AppSettings.shared
  @EnvironmentObject private var dataStore: DataStore

  @State private var selectedRange: RangePreset = .auto
  // 表示ウィンドウの終了日時（endDate）。範囲を前後に移動すると変更される。デフォルトは現在時刻。
  @State private var windowEnd: Date = Date()

  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @State private var viewportHeight: CGFloat = 0
  @State private var showingTutorial = false
  @State private var showingSampleData = AppSettings.shared.showingSampleData
  @State private var accentColor = AppSettings.shared.accentColor
  @State private var isInitialized = false  // 初回表示完了フラグ
  @State private var savedRangeBeforeSample: RangePreset?
  @State private var savedWindowEndBeforeSample: Date?

  /// DataStoreからレコードを取得（キャッシュ済み、昇順）
  private var records: [BatteryRecord] {
    dataStore.recordsAscending
  }

  /// DataStoreからデバイス名リストを取得（キャッシュ済み）
  private var cachedDeviceNames: [String] {
    dataStore.deviceNames
  }

  /// 異常なサイクル巻き戻り記録を除外した分析対象レコードを返す（ウィンドウ計算・グラフ表示で統一）
  private func chartEligibleRecords(for device: String? = nil) -> [BatteryRecord] {
    let scoped = device.map { target in records.filter { $0.deviceName == target } } ?? records
    let anomalousIDs = StaleCarryoverRecords.anomalousRegressionRecordIDs(in: scoped)
    guard !anomalousIDs.isEmpty else { return scoped }
    return scoped.filter { !anomalousIDs.contains($0.id) }
  }

  /// データの分布に基づいて初期レンジを決定する（短い期間しかなければ小さいレンジを選ぶ）
  private func autoRange(for records: [BatteryRecord]) -> RangePreset {
    ChartWindowNavigator.autoRange(for: records)
  }

  /// レコードに応じて表示単位（Hour/Day/Week/Month）を自動決定する
  private func autoUnit(for records: [BatteryRecord], range: RangePreset) -> AppSettings.ChartUnit {
    guard !records.isEmpty else { return .day }

    let first = records.min(by: { $0.logDate < $1.logDate })!.logDate
    let last = records.max(by: { $0.logDate < $1.logDate })!.logDate
    let days = Calendar.current.dateComponents([.day], from: first, to: last).day ?? 0
    let count = records.count

    // 短い期間で多数のサンプルがある場合は hour
    if days <= 2 && count > 24 { return .hour }
    // 2週間以下は day が見やすい
    if days <= 14 { return .day }
    // 4ヶ月以下は週次表示
    if days <= 120 { return .week }
    // それ以上は月次表示
    return .month
  }

  var body: some View {
    #if DEBUG
      let bodyStartTime = CFAbsoluteTimeGetCurrent()
      let _ = print("[Performance] AnalyticsView.body構築開始 - records: \(records.count)件")
      let _ = print(
        "[Redraw] AnalyticsView states - showingSampleData: \(showingSampleData), selectedRange: \(selectedRange.rawValue), selectedDevice: \(selectedDevice ?? "nil")"
      )
    #endif

    return NavigationStack {
      analyticsContent
        .onAppear {
          #if DEBUG
            let appearStartTime = CFAbsoluteTimeGetCurrent()
            let bodyElapsed = (appearStartTime - bodyStartTime) * 1000
            print(
              "[Performance] AnalyticsView.onAppear開始 (body構築から: \(String(format: "%.2f", bodyElapsed))ms)"
            )
          #endif

          initializeViewIfNeeded()
          isInitialized = true  // 初回表示完了を記録

          #if DEBUG
            let appearElapsed = (CFAbsoluteTimeGetCurrent() - appearStartTime) * 1000
            let totalElapsed = (CFAbsoluteTimeGetCurrent() - bodyStartTime) * 1000
            print(
              "[Performance] AnalyticsView.onAppear完了: \(String(format: "%.2f", appearElapsed))ms")
            print("[Performance] AnalyticsView 合計初期化時間: \(String(format: "%.2f", totalElapsed))ms")
          #endif
        }
        .onChange(of: selectedDevice) { _ in
          handleDeviceChange()
        }
        .onChange(of: cachedDeviceNames) { names in
          if let selected = selectedDevice, !names.contains(selected) {
            selectedDevice = nil
          }
        }
        .onChange(of: selectedRange) { newValue in
          #if DEBUG
            print("[Redraw] selectedRange onChange: \(newValue.rawValue)")
          #endif
          // サンプルモード中は保存・ウィンドウ更新を行わない
          guard !showingSampleData else {
            return
          }
          // レンジ変更時にAppSettingsに保存（再起動後も保持）
          appSettings.selectedChartRange = newValue.rawValue

          // レンジ変更時に終了日を適切に更新（異常巻き戻り記録を除外した対象で計算）
          let filteredRecords = chartEligibleRecords(for: selectedDevice)

          windowEnd = ChartWindowNavigator.adjustedWindowEndForRangeChange(
            range: newValue,
            currentEnd: windowEnd,
            records: filteredRecords
          )
        }
        .onChange(of: showingSampleData) { newValue in
          #if DEBUG
            print("[Redraw] showingSampleData onChange: \(newValue)")
          #endif
          if newValue {
            saveRangeBeforeSampleIfNeeded()
            // サンプルモード開始時に3年レンジに設定
            selectedRange = .threeYears
          } else {
            restoreRangeAfterSampleIfNeeded()
          }
          // ガード: 既に同じ値なら何もしない
          guard appSettings.showingSampleData != newValue else {
            return
          }
          appSettings.showingSampleData = newValue
        }
        .onReceive(appSettings.$showingSampleData.removeDuplicates()) { newValue in
          if showingSampleData != newValue {
            showingSampleData = newValue
          }
        }
        .onReceive(appSettings.$accentColor.removeDuplicates()) { newValue in
          if accentColor != newValue {
            accentColor = newValue
          }
        }
        .navigationTitle(L10n.string("analytics", table: "Analytics"))
        .background(Color(.systemGroupedBackground))
        .dismissSheetsOnExternalNavigation($showingTutorial)
        .sheet(isPresented: $showingTutorial) {
          TutorialView()
        }
    }
  }

  // MARK: - メインコンテンツ
  @ViewBuilder
  private var analyticsContent: some View {
    if showingSampleData {
      // サンプルモードON → サンプルグラフ表示
      ScrollView {
        SampleDataAnalyticsContent(
          showingSampleData: $showingSampleData,
          selectedRange: $selectedRange
        )
      }
    } else if !records.isEmpty {
      // コンテンツビュー（バックグラウンドでデータ計算）
      AnalyticsContentView(
        records: records,
        dataRevision: dataStore.revision,
        selectedDevice: $selectedDevice,
        cachedDeviceNames: cachedDeviceNames,  // キャッシュから取得
        selectedRange: $selectedRange,
        windowEnd: $windowEnd
      )
    } else {
      // データなし + サンプルモードOFF → ボタン表示（中央配置）
      noDataView
    }
  }

  // MARK: - データなしビュー
  @ViewBuilder
  private var noDataView: some View {
    GeometryReader { geo in
      ScrollView {
        MochiEmptyStateView(
          systemImage: "chart.line.uptrend.xyaxis",
          title: L10n.string("no_data", table: "Home"),
          description: L10n.string("no_data_description", table: "Home"),
          tint: accentColor.color
        ) {
          VStack(spacing: 10) {
            Button {
              withAnimation { appSettings.showingSampleData = true }
            } label: {
              Label(L10n.string("view_sample_data", table: "Home"), systemImage: "eye")
                .frame(maxWidth: 260)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            Button {
              showingTutorial = true
            } label: {
              Label(
                L10n.string("view_tutorial", table: "Home"), systemImage: "play.circle")
                .frame(maxWidth: 260)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
          }
          .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        // 「実スクロール」を作らないため、viewportより 1pt 小さくする
        .frame(minHeight: max(0, viewportHeight - 1))
      }
      .modifier(ScrollBounceBehaviorModifier())  // バウンスは常に有効（iOS 16.4+）
      .onAppear {
        viewportHeight = geo.size.height
      }
      .onChange(of: geo.size.height) { newValue in
        // 回転など「大きい変化」だけ追従。Large Title の伸縮由来の揺れは無視。
        if abs(newValue - viewportHeight) > 80 {
          viewportHeight = newValue
        }
      }
    }
  }

  // MARK: - 初期化処理
  private func initializeViewIfNeeded() {
    // 削除済みデバイスが選択されたままになっていれば解除する
    if let selected = selectedDevice, !cachedDeviceNames.contains(selected) {
      selectedDevice = nil
    }
    // サンプルモードまたはデータがない場合は何もしない
    guard !showingSampleData && !records.isEmpty else { return }

    // 保存されたレンジがあればそれを使用、なければ自動選択
    if let savedRangeString = appSettings.selectedChartRange,
      let savedRange = RangePreset(rawValue: savedRangeString)
    {
      selectedRange = savedRange
    } else if !appSettings.hasAutoInitializedChartRange {
      selectedRange = .auto
      appSettings.hasAutoInitializedChartRange = true
    }

    // ウィンドウ終了日を設定（異常巻き戻り記録を除外した対象で計算）
    let eligibleRecords = chartEligibleRecords(for: selectedDevice)
    windowEnd = ChartWindowNavigator.initializeWindowEnd(
      for: eligibleRecords, range: selectedRange)
  }

  // MARK: - records変更時の処理（キャッシュから取得するため不要）
  // 削除済み

  // MARK: - デバイス変更時の処理
  private func handleDeviceChange() {
    Task { @MainActor in
      let filteredRecords = chartEligibleRecords(for: selectedDevice)

      if !appSettings.hasAutoInitializedChartRange {
        selectedRange = .auto
        windowEnd = ChartWindowNavigator.initializeWindowEnd(
          for: filteredRecords, range: selectedRange)
        appSettings.hasAutoInitializedChartRange = true
      } else {
        let start = ChartWindowNavigator.windowStart(
          for: windowEnd, range: selectedRange, allRecords: filteredRecords)
        if !ChartWindowNavigator.windowContainsData(
          start: start, end: windowEnd, in: filteredRecords)
        {
          windowEnd = ChartWindowNavigator.initializeWindowEnd(
            for: filteredRecords, range: selectedRange)
        }
      }
    }
  }

  private func healthColor(_ percent: Double) -> Color {
    if percent < 80 { return .red }
    if percent < 90 { return .orange }
    return appSettings.accentColor.color
  }

  // MARK: - サンプルモード前後のレンジ復元
  private func saveRangeBeforeSampleIfNeeded() {
    guard savedRangeBeforeSample == nil else { return }
    savedRangeBeforeSample = selectedRange
    savedWindowEndBeforeSample = windowEnd
  }

  private func restoreRangeAfterSampleIfNeeded() {
    guard let savedRange = savedRangeBeforeSample else { return }
    selectedRange = savedRange

    if let savedEnd = savedWindowEndBeforeSample {
      windowEnd = savedEnd
    } else {
      let filteredRecords = chartEligibleRecords(for: selectedDevice)
      windowEnd = ChartWindowNavigator.initializeWindowEnd(
        for: filteredRecords, range: selectedRange)
    }

    savedRangeBeforeSample = nil
    savedWindowEndBeforeSample = nil
  }
}

// MARK: - ScrollBounceBehavior iOS 16.4+ 互換モディファイア
struct ScrollBounceBehaviorModifier: ViewModifier {
  func body(content: Content) -> some View {
    if #available(iOS 16.4, *) {
      content.scrollBounceBehavior(.always)
    } else {
      content
    }
  }
}

#Preview {
  AnalyticsView()
    .environmentObject(DataStore.create(iCloudEnabled: false))
}
