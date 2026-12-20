import Charts
import Combine
// HomeView.swift
// 別ファイルへ分離
import SwiftUI
import UniformTypeIdentifiers

// MARK: - メインタブビュー
struct MainTabView: View {
  @EnvironmentObject var dataStore: DataStore
  private let appSettings = AppSettings.shared
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @ObservedObject private var deviceProfiles = DeviceProfileStore.shared
  @State private var showingProfileConflicts = false
  @State private var showingTutorial = false
  @State private var showingDiscordAnnouncement = false
  @State private var showingExactDuplicates = false
  @State private var exactDuplicateExtraCount = 0
  @State private var showingStaleCarryover = false
  @State private var staleCarryoverExtraCount = 0
  @State private var selectedTab: AppTab
  @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
  @State private var prefersDetail = false
  @State private var accentColor: AppSettings.ThemeColor
  @State private var liveBatteryEnabled: Bool
  @State private var allowDuplicateRecords: Bool

  init() {
    // AppSettings.selectedTabIndexから初期値を取得
    let savedIndex = AppSettings.shared.selectedTabIndex
    let liveEnabled = AppSettings.shared.liveBatteryEnabled
    _selectedTab = State(
      initialValue: (savedIndex == 3 && !liveEnabled)
        ? .home : (AppTab(rawValue: savedIndex) ?? .home))
    _accentColor = State(initialValue: AppSettings.shared.accentColor)
    _liveBatteryEnabled = State(initialValue: liveEnabled)
    _allowDuplicateRecords = State(initialValue: AppSettings.shared.allowDuplicateRecords)
  }

  /// タブの定義
  enum AppTab: Int, CaseIterable, Identifiable {
    case home = 0
    case analytics = 1
    case settings = 2
    case liveBattery = 3

    var id: Int { rawValue }

    var title: String {
      switch self {
      case .home: return L10n.string("tab_home", table: "Home")
      case .analytics: return L10n.string("tab_analytics", table: "Analytics")
      case .liveBattery: return L10n.text("live_title", table: "MacTransfer")
      case .settings: return L10n.string("tab_settings", table: "Settings")
      }
    }

    var icon: String {
      switch self {
      case .home: return "house.fill"
      case .analytics: return "chart.line.uptrend.xyaxis"
      case .settings: return "gearshape.fill"
      case .liveBattery: return "battery.100percent"
      }
    }
  }

  // 起動直後でまだ通知を購読していない場合は、初回表示時に処理する。
  private static var pendingExternalNavigation = false

  static func open(_ tab: AppTab) {
    pendingExternalNavigation = true
    SharedImportQueue.shared.preserveExternalTab(tab.rawValue)
    NotificationCenter.default.post(name: .mochiLogDismissPresentedSheets, object: nil)
    AppSettings.shared.selectedTabIndex = tab.rawValue
  }

  private func dismissPresentedSheets() {
    Self.pendingExternalNavigation = false
    showingTutorial = false
    showingExactDuplicates = false
    showingStaleCarryover = false
    showingProfileConflicts = false
    showingDiscordAnnouncement = false
    if horizontalSizeClass == .compact {
      columnVisibility = .detailOnly
      prefersDetail = true
    }
  }

  private var showsLiveBattery: Bool {
    if #available(iOS 17, *) {
      return liveBatteryEnabled && !ProcessInfo.processInfo.isiOSAppOnMac
    }
    return false
  }

  var body: some View {
    #if DEBUG
      let _ = print("[Performance] MainTabView.body構築開始")
      let startTime = CFAbsoluteTimeGetCurrent()
    #endif

    return VStack(spacing: 0) {
      if #available(iOS 17, *), !ProcessInfo.processInfo.isiOSAppOnMac {
        LocalCollectionStatusView(compact: true)
      }
      if !ProcessInfo.processInfo.isiOSAppOnMac {
        AutoRepairAndStaleBannerHost(
          staleCarryoverExtraCount: staleCarryoverExtraCount,
          onTapStaleCarryover: { showingStaleCarryover = true }
        )
      }
      if !deviceProfiles.conflicts.isEmpty
        || (!allowDuplicateRecords && exactDuplicateExtraCount > 0)
      {
        VStack(spacing: 6) {
          if !deviceProfiles.conflicts.isEmpty {
            Button {
              showingProfileConflicts = true
            } label: {
              HStack(spacing: 10) {
                MochiIconBadge(
                  systemName: "exclamationmark.triangle.fill",
                  tint: .orange,
                  size: 26,
                  iconFont: .caption.weight(.semibold)
                )
                Text(L10n.string("profile_conflict_banner", table: "Settings"))
                  .font(.subheadline.weight(.medium))
                  .foregroundStyle(.primary)
                  .multilineTextAlignment(.leading)
                  .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                  .font(.caption.weight(.semibold))
                  .foregroundStyle(.tertiary)
                  .accessibilityHidden(true)
              }
              .padding(.horizontal, 12)
              .padding(.vertical, 10)
              .mochiLoadingSurface(cornerRadius: 14)
              .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                  .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
              }
            }
            .buttonStyle(.plain)
          }
          if !allowDuplicateRecords && exactDuplicateExtraCount > 0 {
            Button {
              showingExactDuplicates = true
            } label: {
              HStack(spacing: 10) {
                MochiIconBadge(
                  systemName: "square.on.square",
                  tint: accentColor.color,
                  size: 26,
                  iconFont: .caption.weight(.semibold)
                )
                Text(
                  String(
                    format: L10n.string("exact_duplicates_banner", table: "ExactDuplicates"),
                    exactDuplicateExtraCount)
                )
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                  .font(.caption.weight(.semibold))
                  .foregroundStyle(.tertiary)
                  .accessibilityHidden(true)
              }
              .padding(.horizontal, 12)
              .padding(.vertical, 10)
              .mochiLoadingSurface(cornerRadius: 14)
              .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                  .strokeBorder(accentColor.color.opacity(0.25), lineWidth: 1)
              }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home.exactDuplicatesBanner")
          }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(uiColor: .systemGroupedBackground))
      }
      Group {
        if #available(iOS 18.0, *) {
          // iOS 18+: sidebarAdaptable スタイル（サイドバーを閉じると上部にタブバー）
          modernTabView
        } else if UIDevice.current.userInterfaceIdiom == .pad {
          // iOS 17以下 + iPad: Split View / Slide Over 切替でビューツリーが破棄されないよう NavigationSplitView を維持する
          legacySplitView
        } else {
          // iOS 17以下 + iPhone: 従来のTabView
          legacyTabView
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .background(RecordsObserverView())
    .sheet(isPresented: $showingProfileConflicts) {
      NavigationStack {
        DeviceProfilesView().toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button(L10n.string("close", table: "Common")) { showingProfileConflicts = false }
          }
        }
      }
    }
    .sheet(isPresented: $showingExactDuplicates) {
      NavigationStack {
        ExactDuplicatesReviewView(onClose: { showingExactDuplicates = false })
      }
      .environmentObject(dataStore)
    }
    .sheet(isPresented: $showingStaleCarryover) {
      NavigationStack {
        StaleRecordsReviewView(onClose: { showingStaleCarryover = false })
      }
      .environmentObject(dataStore)
    }
    .onAppear {
      #if DEBUG
        let elapsed = (CFAbsoluteTimeGetCurrent() - startTime) * 1000
        print("[Performance] MainTabView.body構築完了: \(String(format: "%.2f", elapsed))ms")
      #endif

      if Self.pendingExternalNavigation {
        dismissPresentedSheets()
        return
      }
      // 初回起動時にチュートリアルを表示（データがない場合のみ）
      let hasRecords = !dataStore.recordsDescending.isEmpty

      if !appSettings.hasCompletedTutorial {
        if hasRecords {
          // データが既に存在する場合はチュートリアルをスキップし、完了済みにする
          appSettings.hasCompletedTutorial = true
          checkAndShowDiscordAnnouncement()
        } else {
          // データがない場合のみチュートリアルを表示
          showingTutorial = true
        }
      } else {
        // チュートリアル完了済みの場合、アップデート後のDiscord案内をチェック
        checkAndShowDiscordAnnouncement()
      }
    }
    .onReceive(
      dataStore.$recordsDescending.combineLatest(
        appSettings.$allowDuplicateRecords.removeDuplicates())
    ) { newRecords, duplicatesAllowed in
      if allowDuplicateRecords != duplicatesAllowed {
        allowDuplicateRecords = duplicatesAllowed
      }
      scanExactDuplicates(in: newRecords, duplicatesAllowed: duplicatesAllowed)
    }
    .onReceive(appSettings.$liveBatteryEnabled.removeDuplicates()) { newValue in
      if liveBatteryEnabled != newValue {
        liveBatteryEnabled = newValue
      }
      if !newValue && selectedTab == .liveBattery {
        selectedTab = .home
      }
    }
    .onChange(of: selectedTab) { newValue in
      #if DEBUG
        print("[Performance] タブ切り替え: -> \(newValue.rawValue)")
      #endif
    }
    .sheet(isPresented: $showingTutorial) {
      TutorialView()
    }
    .sheet(isPresented: $showingDiscordAnnouncement) {
      DiscordAnnouncementView()
    }
    .onReceive(NotificationCenter.default.publisher(for: .mochiLogDismissPresentedSheets)) { _ in
      dismissPresentedSheets()
    }
    // AppSettings.selectedTabIndexの変更を監視してselectedTabに反映
    .onReceive(appSettings.$selectedTabIndex.removeDuplicates()) { newValue in
      if let newTab = AppTab(rawValue: newValue), newTab != selectedTab,
        newTab != .liveBattery || showsLiveBattery
      {
        selectedTab = newTab
      }
    }
    .onReceive(appSettings.$accentColor.removeDuplicates()) { newValue in
      accentColor = newValue
    }
    // selectedTabの変更をselectedTabIndexに反映
    .onChange(of: selectedTab) { newValue in
      if appSettings.selectedTabIndex != newValue.rawValue {
        appSettings.selectedTabIndex = newValue.rawValue
      }
    }
  }

  private func scanExactDuplicates(in records: [BatteryRecord], duplicatesAllowed: Bool) {
    exactDuplicateExtraCount =
      duplicatesAllowed
      ? 0 : ExactDuplicateRecords.groups(in: records).reduce(0) { $0 + $1.extraCount }
    staleCarryoverExtraCount =
      ProcessInfo.processInfo.isiOSAppOnMac
      ? 0 : StaleCarryoverRecords.groups(in: records).reduce(0) { $0 + $1.removableCount }
  }

  // MARK: - iOS 18+ sidebarAdaptable スタイル
  @available(iOS 18.0, *)
  private var modernTabView: some View {
    TabView(selection: $selectedTab) {
      Tab(AppTab.home.title, systemImage: AppTab.home.icon, value: .home) {
        HomeView()
      }
      Tab(AppTab.analytics.title, systemImage: AppTab.analytics.icon, value: .analytics) {
        AnalyticsView()
      }
      Tab(AppTab.settings.title, systemImage: AppTab.settings.icon, value: .settings) {
        SettingsView()
      }
      if showsLiveBattery {
        Tab(AppTab.liveBattery.title, systemImage: AppTab.liveBattery.icon, value: .liveBattery) {
          LiveBatteryView()
        }
      }
    }
    .animation(.smooth(duration: 0.35), value: showsLiveBattery)
    .tabViewStyle(.sidebarAdaptable)
    .tint(accentColor.color)
  }

  // MARK: - iOS 17以下 iPad用 NavigationSplitView

  /// List(selection:) 用のオプショナルバインディング
  private var sidebarSelection: Binding<AppTab?> {
    Binding<AppTab?>(
      get: { selectedTab },
      set: { if let tab = $0 { selectedTab = tab } }
    )
  }

  private var legacySplitView: some View {
    Group {
      if #available(iOS 17, *) {
        let column = Binding<NavigationSplitViewColumn>(
          get: { prefersDetail ? .detail : .sidebar },
          set: { prefersDetail = $0 == .detail })
        NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: column) {
          legacySidebar
        } detail: {
          legacyDetail
        }
      } else {
        NavigationSplitView(columnVisibility: $columnVisibility) {
          legacySidebar
        } detail: {
          legacyDetail
        }
      }
    }
    .onChange(of: horizontalSizeClass) { size in
      if size == .regular { columnVisibility = .automatic }
    }
    .tint(accentColor.color)
  }

  private var legacySidebar: some View {
    // List(selection:) を使って NavigationSplitView と正しく連携する
    // onTapGesture だと NavigationSplitView の内部選択状態と乖離し、
    // 設定画面訪問後に detail が切り替わらなくなる問題が発生する
    List(selection: sidebarSelection) {
      ForEach(AppTab.allCases.filter { $0 != .liveBattery || showsLiveBattery }) { tab in
        Label(tab.title, systemImage: tab.icon)
          .tag(tab)
      }
    }
    .navigationTitle("MochiLog")
    .listStyle(.sidebar)
  }

  private var legacyDetail: some View {
    Group {
      switch selectedTab {
      case .home:
        HomeView()
      case .analytics:
        AnalyticsView()
      case .settings:
        SettingsView()
      case .liveBattery:
        if #available(iOS 17, *), showsLiveBattery { LiveBatteryView() } else { HomeView() }
      }
    }
  }

  // MARK: - iOS 17以下 iPhone用 TabView
  private var legacyTabView: some View {
    TabView(selection: $selectedTab) {
      HomeView()
        .tabItem {
          Label(AppTab.home.title, systemImage: AppTab.home.icon)
        }
        .tag(AppTab.home)
      AnalyticsView()
        .tabItem {
          Label(AppTab.analytics.title, systemImage: AppTab.analytics.icon)
        }
        .tag(AppTab.analytics)
      SettingsView()
        .tabItem {
          Label(AppTab.settings.title, systemImage: AppTab.settings.icon)
        }
        .tag(AppTab.settings)
      if #available(iOS 17, *), showsLiveBattery {
        LiveBatteryView().tabItem {
          Label(AppTab.liveBattery.title, systemImage: AppTab.liveBattery.icon)
        }
        .tag(AppTab.liveBattery)
      }
    }
    .tint(accentColor.color)
  }

  // MARK: - Helper Methods

  /// アップデート検知：前回起動時のバージョンと現在のバージョンを比較し、Discord案内を表示
  private func checkAndShowDiscordAnnouncement() {
    guard let currentVersion = AppSettings.currentAppVersion else {
      return
    }

    let lastVersion = appSettings.lastSeenVersion

    // 初回起動（lastVersion == nil）の場合は表示しない
    // アップデート時（lastVersion != nil かつ 2.1.0以下 -> 現在のバージョン）の場合のみ表示
    if let lastVersion = lastVersion, lastVersion != currentVersion {
      // 2.1.0以下からのアップデートかチェック
      if compareVersion(lastVersion, lessThanOrEqual: "2.1.0") {
        print("[MainTabView] アップデート検知（2.1.0以下から）: \(lastVersion) -> \(currentVersion)")
        showingDiscordAnnouncement = true
      }
      // バージョンを更新（次回以降は表示しない）
      appSettings.lastSeenVersion = currentVersion
    } else if lastVersion == nil {
      // 初回起動時はバージョンを記録するだけ（チュートリアル後なので通常ここには来ない）
      appSettings.lastSeenVersion = currentVersion
    }
  }

  /// バージョン番号を比較する
  /// - Parameters:
  ///   - version: 比較元のバージョン（例: "2.0.5"）
  ///   - target: 比較対象のバージョン（例: "2.1.0"）
  /// - Returns: version <= target の場合 true
  private func compareVersion(_ version: String, lessThanOrEqual target: String) -> Bool {
    let versionComponents = version.split(separator: ".").compactMap { Int($0) }
    let targetComponents = target.split(separator: ".").compactMap { Int($0) }

    // 配列の長さを揃える
    let maxLength = max(versionComponents.count, targetComponents.count)
    let v = versionComponents + Array(repeating: 0, count: maxLength - versionComponents.count)
    let t = targetComponents + Array(repeating: 0, count: maxLength - targetComponents.count)

    // 各要素を比較
    for i in 0..<maxLength {
      if v[i] < t[i] {
        return true
      } else if v[i] > t[i] {
        return false
      }
    }

    // 完全に一致した場合も true（以下）
    return true
  }
}

// MARK: - DataStoreレコード監視（MainTabViewの再描画抑制用）
private struct RecordsObserverView: View {
  @EnvironmentObject private var dataStore: DataStore

  var body: some View {
    Color.clear
      .frame(width: 0, height: 0)
      .allowsHitTesting(false)
  }
}

// MARK: - 自動修復進捗・持ち越し候補バナーホスト
/// 自動修復（PCからの再受信・データ修復）の進捗バナーと、修復完了後の持ち越し候補バナーを管理する
/// MainTabView 本体の再描画負荷を避けるため、進捗の @ObservedObject 購読をこのビューに局所化している
private struct AutoRepairAndStaleBannerHost: View {
  let staleCarryoverExtraCount: Int
  let onTapStaleCarryover: () -> Void

  var body: some View {
    if #available(iOS 17, *) {
      AutoRepairBannerIOS17(
        staleCarryoverExtraCount: staleCarryoverExtraCount,
        onTapStaleCarryover: onTapStaleCarryover
      )
    } else {
      AutoRepairBannerLegacy(
        staleCarryoverExtraCount: staleCarryoverExtraCount,
        onTapStaleCarryover: onTapStaleCarryover
      )
    }
  }
}

@available(iOS 17, *)
private struct AutoRepairBannerIOS17: View {
  // MacTransferManager / SharedImportQueue の無関係なステータス更新でホーム上部が再レイアウトされるのを防ぐため、
  // 進捗プロパティだけを removeDuplicates() で購読する
  @State private var transferProgress = MacTransferManager.shared.autoRepairProgress
  @State private var importProgress = SharedImportQueue.shared.activeImportProgress
  let staleCarryoverExtraCount: Int
  let onTapStaleCarryover: () -> Void

  var body: some View {
    // Group は子ビューが 0 件のとき .onReceive 自体が購読解除されるため、実体コンテナ VStack を使用する
    VStack(spacing: 0) {
      if let transfer = transferProgress {
        AutoRepairProgressCard(
          title: transfer.isAutomaticRepair
            ? L10n.string("auto_repair_title", table: "BatchImport")
            : L10n.string("batch_receive_title", table: "BatchImport"),
          detail: transfer.total.map {
            String(
              format: L10n.string("auto_repair_receiving_progress", table: "BatchImport"),
              transfer.completed, $0)
          }
            ?? String(
              format: L10n.string("auto_repair_receiving_count", table: "BatchImport"),
              transfer.completed),
          completed: transfer.completed,
          total: transfer.total
        )
      } else if let importing = importProgress {
        AutoRepairProgressCard(
          title: importing.isAutomaticRepair
            ? L10n.string("auto_repair_title", table: "BatchImport")
            : L10n.string("batch_importing_title", table: "BatchImport"),
          detail: importing.isAutomaticRepair
            ? String(
              format: L10n.string("auto_repair_applying_progress", table: "BatchImport"),
              importing.completed, importing.total)
            : String(
              format: L10n.string("progress_count", table: "BatchImport"),
              importing.completed, importing.total),
          completed: importing.completed,
          total: importing.total
        )
      } else if staleCarryoverExtraCount > 0 {
        StaleCarryoverBannerRow(count: staleCarryoverExtraCount, action: onTapStaleCarryover)
      }
    }
    .onReceive(MacTransferManager.shared.$autoRepairProgress.removeDuplicates()) { newValue in
      if transferProgress != newValue { transferProgress = newValue }
    }
    .onReceive(SharedImportQueue.shared.$activeImportProgress.removeDuplicates()) { newValue in
      if importProgress != newValue { importProgress = newValue }
    }
  }
}

private struct AutoRepairBannerLegacy: View {
  @State private var importProgress = SharedImportQueue.shared.activeImportProgress
  let staleCarryoverExtraCount: Int
  let onTapStaleCarryover: () -> Void

  var body: some View {
    // Group は子ビューが 0 件のとき .onReceive 自体が購読解除されるため、実体コンテナ VStack を使用する
    VStack(spacing: 0) {
      if let importing = importProgress {
        AutoRepairProgressCard(
          title: importing.isAutomaticRepair
            ? L10n.string("auto_repair_title", table: "BatchImport")
            : L10n.string("batch_importing_title", table: "BatchImport"),
          detail: importing.isAutomaticRepair
            ? String(
              format: L10n.string("auto_repair_applying_progress", table: "BatchImport"),
              importing.completed, importing.total)
            : String(
              format: L10n.string("progress_count", table: "BatchImport"),
              importing.completed, importing.total),
          completed: importing.completed,
          total: importing.total
        )
      } else if staleCarryoverExtraCount > 0 {
        StaleCarryoverBannerRow(count: staleCarryoverExtraCount, action: onTapStaleCarryover)
      }
    }
    .onReceive(SharedImportQueue.shared.$activeImportProgress.removeDuplicates()) { newValue in
      if importProgress != newValue { importProgress = newValue }
    }
  }
}

/// 画面上部に表示する自動修復の進捗＆アプリを閉じないでくださいバナー
private struct AutoRepairProgressCard: View {
  let title: String
  let detail: String
  let completed: Int
  let total: Int?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        ProgressView()
          .controlSize(.small)
        VStack(alignment: .leading, spacing: 2) {
          Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
          Text(detail)
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .contentTransition(.numericText())
        }
        Spacer(minLength: 4)
        if let total, total > 0 {
          Text("\(min(completed, total))/\(total)")
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(.orange)
            .contentTransition(.numericText())
        }
      }

      if let total, total > 0 {
        ProgressView(value: Double(min(completed, total)), total: Double(total))
          .tint(.orange)
      }

      HStack(spacing: 6) {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.caption)
          .foregroundStyle(.orange)
        Text(L10n.string("auto_repair_do_not_close", table: "BatchImport"))
          .font(.caption.weight(.medium))
          .foregroundStyle(.orange)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .mochiLoadingSurface(cornerRadius: 14)
    .overlay {
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .strokeBorder(Color.orange.opacity(0.38), lineWidth: 1)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
    .background(Color(uiColor: .systemGroupedBackground))
    .accessibilityIdentifier("home.autoRepairProgressBanner")
  }
}

/// 過去分キャッシュ持ち越し候補の確認画面を開くバナー
private struct StaleCarryoverBannerRow: View {
  let count: Int
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 10) {
        MochiIconBadge(
          systemName: "clock.arrow.circlepath",
          tint: .orange,
          size: 26,
          iconFont: .caption.weight(.semibold)
        )
        Text(
          String(
            format: L10n.string("stale_carryover_banner", table: "ExactDuplicates"),
            count)
        )
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.primary)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: "chevron.right")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.tertiary)
          .accessibilityHidden(true)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 10)
      .mochiLoadingSurface(cornerRadius: 14)
      .overlay {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
      }
    }
    .buttonStyle(.plain)
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
    .background(Color(uiColor: .systemGroupedBackground))
    .accessibilityIdentifier("home.staleCarryoverBanner")
  }
}

// MARK: - ホームビュー本体
struct HomeView: View {
  @EnvironmentObject var dataStore: DataStore
  @Environment(\.horizontalSizeClass) var horizontalSizeClass
  let appSettings = AppSettings.shared

  /// DataStoreからレコードを取得（キャッシュ済み）
  var records: [BatteryRecord] {
    dataStore.recordsDescending
  }

  private var allRecordIDs: Set<UUID> { Set(records.map(\.id)) }

  @State private var showingFilePicker = false
  @State var showingErrorAlert = false
  @State var errorMessage = ""
  @State var selectedRecord: BatteryRecord?
  /// iPadでナビゲーションによる詳細表示に使用する
  @State var navigatingRecord: BatteryRecord?
  @State var pendingRawLogData: Data?
  @State var pendingRawLogFilename = ""
  @State var pendingRawLogSource = ""
  @State var rawLogSaveFailed = false
  @State var silentArchive: Task<Void, Error>?
  @State var pendingParseResult: LogParser.ParseResult?
  @State var pendingSourcePhysicalDeviceID: UUID?
  @State var showingWatchSelection = false
  @State var isProcessing = false
  @State var showingMismatchAlert = false
  @State private var showingManualDevicePicker = false
  @State var showingMagSafeSelection = false

  // MARK: - バッチインポート（共有メニューからの複数ファイル処理）用
  /// SharedImportQueue の進捗・結果更新で HomeView 全体が再描画されないよう非購読参照とし、
  /// $revision のみ .onReceive で購読してシート内ラッパーで結果配列を購読する
  private let sharedImports = SharedImportQueue.shared
  var batchImportResults: [FileImportResult] {
    get { sharedImports.results }
    nonmutating set { sharedImports.results = newValue }
  }
  /// バッチ結果シートの表示フラグ
  @State var showingBatchResults = false
  @State var pendingBatchReview: PendingBatchReview?
  @State private var forceFullWatchPicker = false
  @State private var showingRegisterWatchAlert = false
  @State private var watchNameToRegister = ""
  @State private var showingParseErrorSavedAlert = false
  @State private var showingDebugLogsSheet = false
  @State private var showingReorderSheet = false
  @State private var showingTutorial = false
  @State private var selectingRecords = false
  @State private var selectedRecordIDs: Set<UUID> = []
  @State private var pendingRecordDeletion: SelectedRecordDeletion.Plan?
  @State private var showingRecordDeletionConfirmation = false
  @State private var showingRecordDeletionResult = false
  @State private var recordDeletionResult = ""

  // デバイス手動選択モード用
  @State var showingDeviceSelectionFromRegistered = false
  @State var showingDeviceSelectionFullList = false

  @State private var showingSampleData = AppSettings.shared.showingSampleData
  @State private var showPopupOnLoad = AppSettings.shared.showPopupOnLoad
  @State private var registeredWatches = AppSettings.shared.registeredWatches
  @State private var allowDuplicateRecords = AppSettings.shared.allowDuplicateRecords
  @State private var accentColor = AppSettings.shared.accentColor

  @State private var viewportHeight: CGFloat = 0
  @State private var lastReconciledRevision = -1

  // デバッグ用：このHomeViewインスタンスを識別するID
  private let instanceID = UUID()

  /// 処理済みのログハッシュとタイムスタンプ（複数インスタンスで共有）
  private static var lastProcessedLogHash: Int?
  private static var lastProcessedTime: Date?

  /// 現在処理中のcontentHash（複数のHomeViewインスタンスでの重複処理を防ぐ）
  static var processingContentHashes: Set<Int> = []
  static var processingLock = NSLock()

  var body: some View {
    #if DEBUG
      let startTime = CFAbsoluteTimeGetCurrent()
      let _ = print("[Performance] HomeView.body構築開始")
    #endif

    NavigationStack {
      ZStack {
        homeContent
        processingOverlay
      }
      .navigationTitle("MochiLog")
      .toolbar {
        if selectingRecords {
          ToolbarItem(placement: .navigationBarLeading) {
            Button(L10n.string("cancel", table: "Common")) { endRecordSelection() }
              .accessibilityIdentifier("home.selection.cancel")
          }
          ToolbarItem(placement: .navigationBarTrailing) {
            let allIDs = allRecordIDs
            let isAllSelected = selectedRecordIDs == allIDs
            Button(
              L10n.string(
                isAllSelected ? "records_deselect_all" : "records_select_all", table: "Home")
            ) {
              selectedRecordIDs = isAllSelected ? [] : allIDs
            }
            .accessibilityIdentifier("home.selection.selectAll")
          }
        } else {
          if !records.isEmpty && !showingSampleData && !ProcessInfo.processInfo.isiOSAppOnMac {
            ToolbarItem(placement: .navigationBarTrailing) {
              Button(L10n.string("records_select", table: "Home")) {
                selectingRecords = true
              }
              .disabled(isProcessing)
              .accessibilityIdentifier("home.selection.begin")
            }
          }
          if !records.isEmpty || showingSampleData {
            ToolbarItem(placement: .navigationBarTrailing) {
              Button(action: { showingReorderSheet = true }) {
                Image(systemName: "arrow.up.arrow.down")
              }
            }
          }
          ToolbarItem(placement: .navigationBarTrailing) {
            Button(action: { showingFilePicker = true }) {
              Image(systemName: "plus")
            }
            .disabled(isProcessing)
          }
        }
      }
      .safeAreaInset(edge: .bottom) {
        if selectingRecords {
          HStack(spacing: 16) {
            Text(
              String(
                format: L10n.string("records_selected_count", table: "Home"),
                selectedRecordIDs.count)
            )
            .font(.subheadline.weight(.semibold))
            .monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("home.selection.count")
            Button(role: .destructive) {
              pendingRecordDeletion = .init(ids: selectedRecordIDs, records: records)
              showingRecordDeletionConfirmation = true
            } label: {
              Label(L10n.string("delete", table: "Common"), systemImage: "trash")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .tint(.red)
            .disabled(selectedRecordIDs.isEmpty)
            .accessibilityIdentifier("home.selection.delete")
          }
          .padding(.horizontal, 16)
          .padding(.vertical, 12)
          .background(.bar)
          .overlay(alignment: .top) {
            Divider()
          }
        }
      }
      .alert(
        L10n.string("records_delete_title", table: "Home"),
        isPresented: $showingRecordDeletionConfirmation
      ) {
        Button(L10n.string("delete", table: "Common"), role: .destructive) {
          confirmRecordDeletion()
        }
        Button(L10n.string("cancel", table: "Common"), role: .cancel) {
          showingRecordDeletionConfirmation = false
          pendingRecordDeletion = nil
        }
      } message: {
        let baseMessage = String(
          format: L10n.string("records_delete_message", table: "Home"),
          pendingRecordDeletion?.ids.count ?? 0)
        let syncNotice =
          dataStore.isICloudEnabled
          ? "\n" + L10n.string("records_delete_sync_notice", table: "Home") : ""
        Text(baseMessage + syncNotice)
      }
      .alert(
        L10n.string("records_delete_title", table: "Home"),
        isPresented: $showingRecordDeletionResult
      ) {
        Button(L10n.string("ok", table: "Common"), role: .cancel) {}
      } message: {
        Text(recordDeletionResult)
      }
      .sheet(isPresented: $showingReorderSheet) {
        DeviceReorderView(
          items: DeviceReorderView.orderedItems(
            showingSampleData ? SampleDataProvider.sampleDeviceNames : dataStore.deviceNames,
            order: appSettings.deviceSortOrder),
          onSave: { newOrder in
            appSettings.deviceSortOrder = newOrder
          }
        )
      }
      .fileImporter(
        isPresented: $showingFilePicker,
        allowedContentTypes: [
          .json,
          .plainText,
          .data,
          .folder,
          UTType(filenameExtension: "zip")!,
          UTType(filenameExtension: "ips")!,
          UTType(filenameExtension: "synced")!,  // .ips.ca.synced ファイル用
        ],
        allowsMultipleSelection: true
      ) { result in
        Task {
          await handleFileImport(result: result)
        }
      }
      .alert(L10n.string("error", table: "Common"), isPresented: $showingErrorAlert) {
        Button(L10n.string("ok", table: "Common"), role: .cancel) {}
      } message: {
        Text(errorMessage)
      }
      .sheet(item: $selectedRecord) { record in
        NavigationStack {
          RecordDetailView(record: record, showsCloseButton: true)
        }
      }
      .navigationDestination(
        isPresented: Binding(
          get: { navigatingRecord != nil },
          set: { if !$0 { navigatingRecord = nil } }
        )
      ) {
        if let record = navigatingRecord {
          RecordDetailView(record: record)
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: .mochiLogDismissPresentedSheets)) { _ in
        dismissPresentedSheets()
      }
      .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ProcessSharedLog")))
      {
        notification in
        // 通知のuserInfoから直接テキストを取得
        guard let text = notification.userInfo?["text"] as? String, !text.isEmpty else {
          print("[HomeView] Skipping notification (no text)")
          // 空の通知の場合も処理フラグをリセット
          NotificationCenter.default.post(
            name: NSNotification.Name("SharedLogProcessingCompleted"),
            object: nil
          )
          return
        }

        // Determine whether we should process silently (don't show UI)
        let silent = (notification.userInfo?["silent"] as? Bool) ?? false
        let contentHash = notification.userInfo?["contentHash"] as? Int

        // 複数のHomeViewインスタンスでの重複処理を防ぐ
        if let hash = contentHash {
          HomeView.processingLock.lock()
          let isAlreadyProcessing = HomeView.processingContentHashes.contains(hash)
          if !isAlreadyProcessing {
            HomeView.processingContentHashes.insert(hash)
          }
          HomeView.processingLock.unlock()

          if isAlreadyProcessing {
            print(
              "[HomeView] Instance \(instanceID) skipping duplicate processing for hash: \(hash)")
            return
          }

          // 10秒後に自動的にクリーンアップ（処理が失敗した場合のフェイルセーフ）
          DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            HomeView.processingLock.lock()
            HomeView.processingContentHashes.remove(hash)
            HomeView.processingLock.unlock()
          }
        }

        print(
          "[HomeView] Instance \(instanceID) processing shared log, silent=\(silent), hash=\(String(describing: contentHash))"
        )
        processLogTextAsync(text, silent: silent, contentHash: contentHash,
          original: notification.userInfo?["data"] as? Data,
          filename: notification.userInfo?["filename"] as? String)
      }
      .task { await consumeSharedImports() }
      .onReceive(sharedImports.$revision) { _ in
        Task { await consumeSharedImports() }
      }
      .onReceive(
        NotificationCenter.default.publisher(for: NSNotification.Name("ShowRecordDetail"))
      ) { notification in
        print("[HomeView] Instance \(instanceID) received ShowRecordDetail notification")
        guard let logDate = notification.userInfo?["logDate"] as? Date,
          let deviceName = notification.userInfo?["deviceName"] as? String
        else {
          return
        }

        // recordsから該当するレコードを検索
        if let record = records.first(where: {
          $0.deviceName == deviceName && abs($0.logDate.timeIntervalSince(logDate)) < 1.0
        }) {
          print("[HomeView] Instance \(instanceID) showing detail for \(deviceName)")
          showRecordDetail(record)
        } else {
          print("[HomeView] Instance \(instanceID) record not found yet, waiting...")
        }
      }
      .onReceive(
        NotificationCenter.default.publisher(for: NSNotification.Name("ShowImportError"))
      ) { notification in
        if let error = notification.userInfo?["errorMessage"] as? String {
          errorMessage = error
          showingErrorAlert = true
        }
      }
      .onReceive(
        NotificationCenter.default.publisher(for: NSNotification.Name("DeleteAllDataPerformed"))
      ) { _ in
        // Clear transient UI and pending state when all data is removed
        clearPendingImportState()
        selectedRecord = nil
        navigatingRecord = nil
        showingMismatchAlert = false
        showingWatchSelection = false
        forceFullWatchPicker = false
        showingManualDevicePicker = false
        showingRegisterWatchAlert = false
        showingDeviceSelectionFromRegistered = false
        showingDeviceSelectionFullList = false
      }
      .onReceive(
        NotificationCenter.default.publisher(for: NSNotification.Name("ParseErrorSaved"))
      ) {
        _ in
        // デバッグログ表示設定がオンの場合のみアラートを表示
        if showPopupOnLoad {
          showingParseErrorSavedAlert = true
        }
      }
      .alert(
        L10n.string("log_saved", table: "Home"), isPresented: $showingParseErrorSavedAlert
      ) {
        Button(L10n.string("view_log", table: "Records")) {
          // アラートが閉じた後にシートを開く
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            showingDebugLogsSheet = true
          }
        }
        Button(L10n.string("ok", table: "Common"), role: .cancel) {}
      } message: {
        Text(L10n.string("log_saved_message", table: "Home"))
      }
      .sheet(isPresented: $showingDebugLogsSheet) {
        NavigationStack { DebugLogsView() }
      }
      .sheet(isPresented: $showingTutorial) {
        TutorialView()
      }
      .onAppear {
        #if DEBUG
          let bodyElapsed = (CFAbsoluteTimeGetCurrent() - startTime) * 1000
          print("[Performance] HomeView.body構築完了: \(String(format: "%.2f", bodyElapsed))ms")
          print("[Performance] HomeView.onAppear開始")
        #endif

        if lastReconciledRevision != dataStore.revision {
          reconcileRecordsIfNeeded()
          lastReconciledRevision = dataStore.revision
        }
        // UserDefaultsフォールバックは廃止（MochiLogAppから直接Notificationが送信される）
      }
      .onReceive(dataStore.$recordsDescending) { updatedRecords in
        let validIDs = Set(updatedRecords.map(\.id))
        if !selectedRecordIDs.isEmpty {
          selectedRecordIDs.formIntersection(validIDs)
        }
        if !showingSampleData {
          if let nav = navigatingRecord, !validIDs.contains(nav.id) {
            navigatingRecord = nil
          }
          if let sel = selectedRecord, !validIDs.contains(sel.id) {
            selectedRecord = nil
          }
        }
        finishBatchReviewIfSaved(in: updatedRecords)
      }
      .onChange(of: showingSampleData) { newValue in
        if newValue { endRecordSelection() }
        if appSettings.showingSampleData != newValue {
          appSettings.showingSampleData = newValue
        }
      }
      .onReceive(appSettings.$showingSampleData.removeDuplicates()) { newValue in
        if showingSampleData != newValue {
          showingSampleData = newValue
        }
      }
      .onReceive(appSettings.$showPopupOnLoad.removeDuplicates()) { newValue in
        if showPopupOnLoad != newValue {
          showPopupOnLoad = newValue
        }
      }
      .onReceive(appSettings.$registeredWatches.removeDuplicates()) { newValue in
        if registeredWatches != newValue {
          registeredWatches = newValue
        }
      }
      .onReceive(appSettings.$allowDuplicateRecords.removeDuplicates()) { newValue in
        if allowDuplicateRecords != newValue {
          allowDuplicateRecords = newValue
        }
      }
      .onReceive(appSettings.$accentColor.removeDuplicates()) { newValue in
        if accentColor != newValue {
          accentColor = newValue
        }
      }
      .sheet(
        isPresented: $showingWatchSelection,
        onDismiss: {
          forceFullWatchPicker = false
          if pendingParseResult != nil { clearPendingImportState() }
        }
      ) {
        // 他 iPhone 由来の共有 Watch ログは自端末登録 Watch で代替できないため常に全機種ピッカーを開く
        let isForeignSharedWatch =
          pendingBatchReview.map { CloudLogSharingState.sharedToken(in: $0.sourceURL) != nil }
          ?? false
        if registeredWatches.isEmpty || isForeignSharedWatch || forceFullWatchPicker {
          HierarchicalDevicePickerView(initialCategory: .watch, lockCategory: true) {
            name, identifier in
            completeRecordWithSelectedDevice(name: name, identifier: identifier, showDetail: false) {
              _ in
              selectedRecord = nil
              // 自端末の初回 Watch ログ時のみ登録提案を行う（他端末共有ログで誤登録させない）
              if !isForeignSharedWatch && registeredWatches.isEmpty {
                watchNameToRegister = name
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                  showingRegisterWatchAlert = true
                }
              }
            }
          }
        } else {
          RegisteredWatchSelectSheet(
            onSelect: { selectedWatch in
              completeRecordWithSelectedDevice(
                name: selectedWatch,
                identifier: DeviceLibrary.getIdentifierForDeviceName(selectedWatch),
                showDetail: false
              ) { _ in
                selectedRecord = nil
              }
            },
            onSelectOtherModel: {
              forceFullWatchPicker = true
            }
          )
        }
      }
      .alert(
        L10n.string("register_watch_title", table: "Settings"),
        isPresented: $showingRegisterWatchAlert
      ) {
        Button(L10n.string("register", table: "Common")) {
          appSettings.registerWatch(model: watchNameToRegister)
        }
        Button(L10n.string("cancel", table: "Common"), role: .cancel) {}
      } message: {
        Text(L10n.string("register_watch_message", table: "Settings"))
      }
      .alert(
        L10n.string("mismatch_warning_title", table: "Home"),
        isPresented: $showingMismatchAlert
      ) {
        Button(L10n.string("select_manually", table: "Home")) {
          showingManualDevicePicker = true
        }
        Button(L10n.string("cancel", table: "Common"), role: .cancel) {
          clearPendingImportState()
        }
      } message: {
        Text(L10n.string("mismatch_warning_message", table: "Home"))
      }
      .alert(
        L10n.string("select_device", table: "Common"),
        isPresented: $showingMagSafeSelection
      ) {
        Button(DeviceLibrary.localizedName(for: "iPhone Air")) {
          completeRecordWithSelectedDevice(name: "iPhone Air", identifier: "iPhone18,4")
        }
        Button(DeviceLibrary.localizedName(for: "iPhone Air MagSafeバッテリー")) {
          completeRecordWithSelectedDevice(name: "iPhone Air MagSafeバッテリー", identifier: "A3385")
        }
        Button(L10n.string("cancel", table: "Common"), role: .cancel) {
          clearPendingImportState()
        }
      } message: {
        Text(L10n.string("magsafe_selection_message"))
      }
      .sheet(
        isPresented: $showingManualDevicePicker,
        onDismiss: {
          if pendingParseResult != nil { clearPendingImportState() }
        }
      ) {
        HierarchicalDevicePickerView { name, identifier in
          completeRecordWithSelectedDevice(name: name, identifier: identifier, showDetail: false) {
            _ in
            selectedRecord = nil
            if name.contains("Apple Watch") && registeredWatches.isEmpty {
              watchNameToRegister = name
              DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                showingRegisterWatchAlert = true
              }
            }
          }
        }
      }
      // MARK: - デバイス手動選択モード用シート
      .sheet(
        isPresented: $showingDeviceSelectionFromRegistered,
        onDismiss: {
          if pendingParseResult != nil { clearPendingImportState() }
        }
      ) {
        // 登録済みデバイスから選択
        RegisteredDeviceSelectSheet { selectedDevice in
          completeRecordWithSelectedDevice(
            name: selectedDevice,
            identifier: DeviceLibrary.getIdentifierForDeviceName(selectedDevice)
          )
        }
      }
      .sheet(
        isPresented: $showingDeviceSelectionFullList,
        onDismiss: {
          if pendingParseResult != nil { clearPendingImportState() }
        }
      ) {
        // 全端末リストから選択（iPhone/iPadのみ）
        HierarchicalDevicePickerView(allowedCategories: [.iphone, .ipad]) { name, identifier in
          completeRecordWithSelectedDevice(name: name, identifier: identifier)
        }
      }
      // MARK: - バッチインポート結果シート
      .sheet(isPresented: $showingBatchResults) {
        HomeBatchImportSheetHost { result in
          if let sourceURL = result.sourceURL, !CloudLogSharingState.allowsImport(sourceURL) {
            NotificationCenter.default.post(
              name: NSNotification.Name("ShowImportError"), object: nil,
              userInfo: [
                "errorMessage": L10n.string("cloud_sharing_unavailable", table: "Settings")
              ])
            return
          }
          // 1. シートを閉じる
          showingBatchResults = false

          // 2. 少し待ってから、選択されたファイルの手動インポートを開始
          if let text = result.rawText ?? result.reviewBytes.flatMap({ try? LogTextReader.decode($0) }) {
            if let sourceURL = result.sourceURL, let signature = result.reviewSignature {
              pendingBatchReview = PendingBatchReview(
                sourceURL: sourceURL,
                signature: signature,
                existingRecordIDs: Set(records.map(\.id)),
                expectedRecordID: result.transportRecordID, original: result.reviewBytes)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
              guard canContinueBatchReview() else { return }
              processLogTextAsync(
                text, silent: false, contentHash: text.hashValue,
                physicalDeviceID: result.physicalDeviceID, original: result.reviewBytes,
                filename: result.filename, review: pendingBatchReview)
            }
          }
        } onDismiss: {
          showingBatchResults = false
        }
      }
    }
  }

  @ViewBuilder
  private var homeContent: some View {
    if showingSampleData {
      SampleDataHomeView(
        showingSampleData: $showingSampleData,
        onRecordTap: { record in
          showRecordDetail(record)
        },
        openFilePicker: {
          showingFilePicker = true
        })
    } else if !records.isEmpty {
      RecordListView(
        records: records,
        recordsByDevice: dataStore.recordsByDevice,
        onRecordTap: { record in
          showRecordDetail(record)
        },
        onRecordDelete: { record in
          deleteRecords([record])
        },
        showContextMenu: !selectingRecords,
        isSelecting: selectingRecords,
        selectedRecordIDs: $selectedRecordIDs
      )
    } else {
      noDataView
    }
  }

  private func dismissPresentedSheets() {
    selectedRecord = nil
    navigatingRecord = nil
    showingBatchResults = false
    showingReorderSheet = false
    showingDebugLogsSheet = false
    showingTutorial = false
    showingFilePicker = false
    showingWatchSelection = false
    showingManualDevicePicker = false
    showingDeviceSelectionFromRegistered = false
    showingDeviceSelectionFullList = false
    if showingMismatchAlert || showingMagSafeSelection {
      clearPendingImportState()
    }
    showingMismatchAlert = false
    showingMagSafeSelection = false
    showingRegisterWatchAlert = false
    showingParseErrorSavedAlert = false
    showingErrorAlert = false
    showingRecordDeletionResult = false
    endRecordSelection()
  }

  private func endRecordSelection() {
    selectingRecords = false
    showingRecordDeletionConfirmation = false
    selectedRecordIDs = []
    pendingRecordDeletion = nil
  }

  private func confirmRecordDeletion() {
    guard let plan = pendingRecordDeletion else { return }
    do {
      let result = try SelectedRecordDeletion.delete(plan, from: dataStore)
      if let selectedRecord, plan.ids.contains(selectedRecord.id) { self.selectedRecord = nil }
      if let navigatingRecord, plan.ids.contains(navigatingRecord.id) {
        self.navigatingRecord = nil
      }
      endRecordSelection()
      if result.skipped > 0 {
        recordDeletionResult = String(
          format: L10n.string("records_delete_changed", table: "Home"),
          result.deleted, result.skipped)
        showingRecordDeletionResult = true
      }
    } catch {
      pendingRecordDeletion = nil
      errorMessage =
        L10n.string("records_delete_failed", table: "Home")
        + "\n" + error.localizedDescription
      showingErrorAlert = true
    }
  }

  private var noDataView: some View {
    GeometryReader { geo in
      ScrollView {
        MochiEmptyStateView(
          systemImage: "battery.75",
          title: L10n.string("no_data", table: "Home"),
          description: L10n.string("no_data_description", table: "Home"),
          tint: accentColor.color
        ) {
          VStack(spacing: 10) {
            Button {
              withAnimation { showingSampleData = true }
            } label: {
              Label(L10n.string("view_sample_data", table: "Home"), systemImage: "eye")
                .frame(maxWidth: 260)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            Button {
              showingTutorial = true
            } label: {
              Label(L10n.string("view_tutorial", table: "Home"), systemImage: "play.circle")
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
      .modifier(ScrollBounceBehaviorModifier())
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

  @ViewBuilder
  private var processingOverlay: some View {
    if isProcessing {
      Color.black.opacity(0.28)
        .ignoresSafeArea()
      VStack(spacing: 14) {
        ProgressView()
          .controlSize(.large)
        Text(L10n.string("parsing_log", table: "Home"))
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.primary)
      }
      .padding(.horizontal, 28)
      .padding(.vertical, 24)
      .mochiLoadingSurface(cornerRadius: 20)
      .overlay {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
          .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
      }
    }
  }
}

/// SharedImportQueue の変更購読をバッチ結果シート内に局所化し、HomeView 全体の再描画を防ぐラッパー
private struct HomeBatchImportSheetHost: View {
  @ObservedObject private var sharedImports = SharedImportQueue.shared
  let onResolve: (FileImportResult) -> Void
  let onDismiss: () -> Void

  var body: some View {
    BatchImportResultView(
      results: $sharedImports.results,
      isAutomaticRepair: sharedImports.isAutomaticRepairActive,
      onResolve: onResolve,
      onDismiss: onDismiss
    )
  }
}
