import AppIntents
import Combine
import SwiftUI
import UIKit
import WatchConnectivity

#if canImport(WidgetKit)
  import WidgetKit
#endif

extension Notification.Name {
  static let mochiLogDismissPresentedSheets = Notification.Name("MochiLogDismissPresentedSheets")
}

extension View {
  /// ウィジェットや Siri からの遷移時は、シートの表示元で各状態を解除する。
  func dismissSheetsOnExternalNavigation(_ presentations: Binding<Bool>...) -> some View {
    onReceive(NotificationCenter.default.publisher(for: .mochiLogDismissPresentedSheets)) { _ in
      for presentation in presentations where presentation.wrappedValue {
        presentation.wrappedValue = false
      }
    }
  }
}

/// UIKit delegates retain batch URL delivery and collection lifecycle callbacks.
/// MochiLogApplication owns SwiftUI startup so older saved scenes remain valid.
final class MochiLogApp: UIResponder, UIApplicationDelegate {
  private static let appGroupIdentifier = AppGroupConfiguration.identifier

  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    prepareApplicationSupportDirectories()
    RawLogArchiveStore.shared.cleanInterruptedExports()
    CrashDiagnostics.shared.start()
    if #available(iOS 17, *) {
      MacTransferManager.appendDebugEvent(
        "Application launch: state=\(application.applicationState.rawValue), background=\(application.applicationState == .background), unlocked=\(application.isProtectedDataAvailable)"
      )
      let restoredConfigurations = application.openSessions.map {
        "\($0.configuration.name ?? "unnamed")/\($0.configuration.delegateClass.map(NSStringFromClass) ?? "none")"
      }.sorted().joined(separator: ", ")
      MacTransferManager.appendDebugEvent(
        "Scene lifecycle: entry=SwiftUI, restored=[\(restoredConfigurations)]")
      LocalCollectionScheduler.register()
    }
    if #available(iOS 27, *) { LocalDevicePairing.register() }
    WatchConnectivityManager.shared.fallbackStoreProvider = { MochiLogRootView.sharedStore }
    WatchConnectivityManager.shared.startSession()
    MochiLogShortcuts.updateAppShortcutParameters()
    // 承認待ち・中断された寄付トランザクションを起動直後から確実に監視する
    if AppDistribution.supportsInAppPurchases { _ = DonationManager.shared }
    // Share Extension の中断残留 .pending / 古い Review ファイルを定期掃除する
    if let inboxRoot = SharedLogInbox.root {
      Task.detached(priority: .utility) {
        SharedLogInbox.cleanupStaleItems(at: inboxRoot)
      }
    }
    return true
  }

  func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
    #if canImport(WidgetKit)
      // 初回ロック解除前に共有ファイルを読めなかったウィジェットも更新する。
      WidgetCenter.shared.reloadAllTimelines()
    #endif
    if #available(iOS 17, *) { LocalDiagnosticsManager.shared.updateActivity() }
  }

  func application(
    _ application: UIApplication,
    configurationForConnecting connectingSceneSession: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    // Keep this name and class stable for installations with saved UIKit sessions.
    // SwiftUI forwards scene events to this delegate for new/legacy SwiftUI sessions.
    let configuration = UISceneConfiguration(
      name: "MochiLog Main Scene", sessionRole: connectingSceneSession.role)
    configuration.sceneClass = UIWindowScene.self
    configuration.delegateClass = MochiLogSceneDelegate.self
    return configuration
  }

  static func route(_ urls: [URL]) {
    let files = urls.filter(\.isFileURL)
    if !files.isEmpty {
      ErrorLogStore.shared.saveLog(
        message: "[Import receipt] Received \(files.count) file URL(s): "
          + files.map(\.lastPathComponent).joined(separator: ", "), rawText: nil)
    }
    for url in urls {
      if url.scheme?.lowercased() == "mochilog" {
        handleShortcutCallback(url)
      } else {
        let interactive = AppSettings.shared.openAppAfterShareImport
        SharedImportQueue.shared.enqueue(
          url,
          presentsResults: interactive && files.count > 1,
          opensDetail: interactive && files.count == 1)
      }
    }
  }

  private func prepareApplicationSupportDirectories() {
    do {
      let fileManager = FileManager.default
      let appSupportURL = try fileManager.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      try fileManager.createDirectory(at: appSupportURL, withIntermediateDirectories: true)
      print("Database path checked: \(appSupportURL.path)")
      try ensureAppGroupApplicationSupport(in: fileManager)
    } catch {
      print("Failed to create Application Support directory: \(error)")
    }
  }

  private func ensureAppGroupApplicationSupport(in fileManager: FileManager) throws {
    guard
      let containerURL = fileManager.containerURL(
        forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier)
    else {
      return
    }
    let libraryURL = containerURL.appendingPathComponent("Library", isDirectory: true)
    let appGroupSupportURL = libraryURL.appendingPathComponent(
      "Application Support", isDirectory: true)
    try fileManager.createDirectory(at: appGroupSupportURL, withIntermediateDirectories: true)
    print("App Group database path checked: \(appGroupSupportURL.path)")
  }

  private static func handleShortcutCallback(_ url: URL) {
    switch url.host?.lowercased() {
    case "open":
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
      let tab: MainTabView.AppTab
      let value = components?.queryItems?.first { $0.name.lowercased() == "tab" }?.value
      switch value?.lowercased() {
      case "home": tab = .home
      case "analytics": tab = .analytics
      case "settings": tab = .settings
      default: return
      }
      // 初回の onAppear がチュートリアルを判定する前に遷移先を確定する。
      MainTabView.open(tab)

    case "shortcut-success":
      // 注: 現在はx-successコールバックを使用していないため、このケースは呼ばれない
      // ショートカット成功時はアプリに戻らず、解析データ画面に留まるようにするため
      print("✅ ショートカット実行成功")
      DispatchQueue.main.async {
        AppSettings.shared.isShortcutInstalled = true
      }

    case "shortcut-error":
      print("❌ ショートカットが存在しないか、エラー発生")
      DispatchQueue.main.async {
        AppSettings.shared.isShortcutInstalled = false
        // エラー通知を送信
        NotificationCenter.default.post(
          name: NSNotification.Name("ShortcutNotFound"), object: nil)
      }

    case "setup-complete":
      print("✅ ショートカットセットアップ完了")
      DispatchQueue.main.async {
        AppSettings.shared.isShortcutInstalled = true
        // セットアップ完了通知を送信
        NotificationCenter.default.post(
          name: NSNotification.Name("ShortcutSetupComplete"), object: nil)
      }

    default:
      break
    }
  }
}

final class MochiLogSceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?

  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    guard let windowScene = scene as? UIWindowScene else { return }
    #if DEBUG && targetEnvironment(simulator)
      // Screenshot automation must be dark even if Xcode supplies a light trait override.
      if ProcessInfo.processInfo.environment["MOCHI_STORE_SCREENSHOTS"] == "1" {
        // Export the same sample records for the companion's isolated screenshot fixture.
        do {
          let encoder = JSONEncoder()
          encoder.dateEncodingStrategy = .iso8601
          let records = SampleDataProvider.generateSampleRecords().map {
            WatchBatteryRecord(from: $0, analysisDataSource: AppSettings.shared.analysisDataSource.rawValue)
          }
          let destination = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[
            0
          ]
          .appendingPathComponent("store-screenshot-records.json")
          try encoder.encode(records).write(to: destination, options: .atomic)
        } catch { print("Screenshot fixture export failed: \(error)") }
      }
    #endif
    open(connectionOptions.urlContexts)
    // An older UIKit session calls us directly; SwiftUI sessions forward callbacks
    // through their own delegate and already own their window. Never create both.
    window = SceneWindowHost.restoreUIKitWindow(
      in: windowScene, delegate: self, content: { MochiLogWindowContent() })
    if #available(iOS 17, *) {
      MacTransferManager.appendDebugEvent(
        "Scene lifecycle: connected, windowOwner=\(window == nil ? "SwiftUI" : "UIKit"), configuration=\(session.configuration.name ?? "unnamed")"
      )
    }
    #if DEBUG
      if #available(iOS 27, *) { MacTransferManager.shared.debugReceiveIfRequested() }
    #endif
  }

  func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    open(contexts)
  }

  func sceneDidBecomeActive(_ scene: UIScene) {
    SharedImportQueue.shared.resumeIfPaused()
    RawLogArchiveStore.shared.scheduleMaintenance()
    // バックグラウンド中に CloudKit が受信した変更をUIキャッシュへ確実に反映する
    ICloudSyncManager.shared.refreshDataStoreIfNeeded()
    CloudLogSharingState.shared.refresh()
    Task { await DeviceCatalogUpdater.shared.checkIfDue() }
    if #available(iOS 27, *) { MacTransferManager.shared.start() }
    if #available(iOS 17, *) {
      LocalDiagnosticsManager.shared.checkInstalledPairingFile()
      LiveBatteryManager.shared.updateActivity()
      LocalDiagnosticsManager.shared.updateActivity()
      #if DEBUG
        #if targetEnvironment(simulator)
          LocalDiagnosticsManager.shared.debugSimulatorFixtureIfRequested()
        #endif
        LocalDiagnosticsManager.shared.debugProbeIfRequested()
        if #available(iOS 27, *) { LocalDevicePairing.shared.debugProbeIfRequested() }
      #endif
    }
    guard let root = SharedLogInbox.root else { return }
    do {
      let files = try SharedLogInbox.pendingFiles(at: root)
      if !files.isEmpty {
        ErrorLogStore.shared.saveLog(
          message: "[Share extension receipt] \(files.count) file(s)", rawText: nil)
      }
      for file in files {
        SharedImportQueue.shared.enqueue(file, presentsResults: true, passiveInbox: true)
      }
    } catch {
      ErrorLogStore.shared.saveLog(
        message: "Shared import inbox: \(error.localizedDescription)", rawText: nil)
    }
  }

  func sceneDidEnterBackground(_ scene: UIScene) {
    guard
      !UIApplication.shared.connectedScenes.contains(where: {
        $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive
      })
    else { return }
    if #available(iOS 27, *) { MacTransferManager.shared.stopForBackground() }
    if #available(iOS 17, *) {
      LiveBatteryManager.shared.stop()
      LocalDiagnosticsManager.shared.suspendForBackground()
    }
  }

  private func open(_ contexts: Set<UIOpenURLContext>) {
    MochiLogApp.route(contexts.map(\.url).sorted { $0.absoluteString < $1.absoluteString })
  }
}

/// Shared content for SwiftUI windows and restored UIKit windows.
struct MochiLogWindowContent: View {
  @ViewBuilder
  var body: some View {
    #if DEBUG && targetEnvironment(simulator)
      Group {
        if ProcessInfo.processInfo.environment["MOCHI_LAYOUT_TEST"] == "1" {
          LayoutValidationHost()
        } else {
          MochiLogRootView()
        }
      }
      .preferredColorScheme(
        ProcessInfo.processInfo.environment["MOCHI_STORE_SCREENSHOTS"] == "1" ? .dark : nil)
    #else
      MochiLogRootView()
    #endif
  }
}

/// アプリのルートビュー。iCloud設定に応じてDataStoreを動的に切り替える責務を持つ。
struct MochiLogRootView: View {
  /// マルチウィンドウ構成でも複数 ModelContainer が並立しないようアプリ単位で共有する
  fileprivate static let sharedStore: DataStore = makeInitialStore()

  @ObservedObject private var languageSettings = LanguageSettings.shared
  private let appSettings = AppSettings.shared
  @ObservedObject private var dataStore: DataStore
  @State private var viewID = UUID()
  @State private var isReloading = false
  @State private var reloadTask: Task<Void, Never>?

  init() {
    _dataStore = ObservedObject(wrappedValue: Self.sharedStore)
  }

  private static func makeInitialStore() -> DataStore {
    // ModelContainer 生成時の初期 setup / import 通知を取りこぼさないよう先に監視を開始する
    let syncManager = ICloudSyncManager.shared
    let iCloudEnabled = AppDistribution.supportsICloudSync && AppSettings.shared.iCloudSyncEnabled
    let store: DataStore
    #if DEBUG
      if ProcessInfo.processInfo.environment["MOCHI_DUPLICATE_REVIEW_TEST"] == "1",
        #available(iOS 17, *)
      {
        let testStore = SwiftDataStore(inMemory: true)
        let date = Date(timeIntervalSince1970: 1_780_000_000)
        let first = BatteryRecord(
          id: UUID(uuidString: "10000000-0000-0000-0000-000000000001")!,
          logDate: date, deviceName: "iPhone 17", deviceModelCode: "iPhone18,3",
          cycleCount: 42, designCapacity: 3692, nominalCapacity: 3600, rawCapacity: 3550)
        let duplicate = BatteryRecord(
          id: UUID(uuidString: "20000000-0000-0000-0000-000000000002")!,
          logDate: date, deviceName: "iPhone 17", deviceModelCode: "iPhone18,3",
          cycleCount: 42, designCapacity: 3692, nominalCapacity: 3600, rawCapacity: 3550)
        let otherDevice = BatteryRecord(
          id: UUID(uuidString: "30000000-0000-0000-0000-000000000003")!,
          logDate: date, deviceName: "iPhone 17", deviceModelCode: "iPhone18,3",
          cycleCount: 42, designCapacity: 3692, nominalCapacity: 3600, rawCapacity: 3550)
        otherDevice.physicalDeviceID = UUID(uuidString: "40000000-0000-0000-0000-000000000004")!
        for record in [first, duplicate, otherDevice] { testStore.insert(record) }
        testStore.save()
        store = testStore
      } else {
        store = DataStore.create(iCloudEnabled: iCloudEnabled)
      }
    #else
      store = DataStore.create(iCloudEnabled: iCloudEnabled)
    #endif
    // CloudKitのインポートイベント完了時に自動refreshできるよう登録
    syncManager.register(dataStore: store)
    return store
  }

  var body: some View {
    ZStack {
      // メインコンテンツ（iPad のフレームレート低下を防ぐため常時 .blur(radius: 0) は付けない）
      MainTabView()
        .environmentObject(dataStore)
        .environment(\.locale, L10n.locale)
        .id("\(viewID)-\(languageSettings.selection.rawValue)")
        .allowsHitTesting(!isReloading)  // リロード中は操作無効（全画面オーバーレイで覆う）
        .task {
          // アプリ起動時にマイグレーションを実行
          dataStore.runMigrations()
          RawLogArchiveStore.shared.scheduleMaintenance()
          await RawLogArchiveReanalyzer.runIfNeeded(in: dataStore)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
          // 初回ロック解除前のバックグラウンド起動で保存できなかった場合も再試行する。
          if WidgetSnapshotWriter.needsInitialSync { dataStore.syncWidgetSnapshot() }
          Task { await RawLogArchiveReanalyzer.runIfNeeded(in: dataStore) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
          WidgetSnapshotWriter.flushForBackground()
        }
        .onReceive(
          NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)
        ) { _ in
          if WidgetSnapshotWriter.needsInitialSync { dataStore.syncWidgetSnapshot() }
        }
        .onReceive(NotificationCenter.default.publisher(for: LogSourceIdentityStore.changed)) { _ in
          dataStore.refreshRecords()
        }
        .onReceive(dataStore.$recordsDescending) { records in
          if #available(iOS 17, *) {
            MacTransferManager.shared.observeSavedRecords(records)
          }
        }
        .onReceive(
          dataStore.$recordsDescending.combineLatest(
            appSettings.$showingSampleData.removeDuplicates(),
            appSettings.$analysisDataSource.removeDuplicates()
          )
        ) { records, sampleMode, dataSource in
          let watchRecords = sampleMode ? SampleDataProvider.generateSampleRecords() : records
          WatchConnectivityManager.shared.sendRecordsToWatch(
            watchRecords,
            isSampleMode: sampleMode,
            analysisDataSource: dataSource.rawValue
          )
        }

      // ローディングオーバーレイ
      // 再読込時のみ出る。
      if isReloading {
        ZStack {
          // 背景が消えても違和感がないように、ベースカラーを敷く
          Color(uiColor: .systemGroupedBackground)
            .ignoresSafeArea()

          // すりガラス効果
          Rectangle()
            .fill(.ultraThinMaterial)
            .ignoresSafeArea()

          VStack(spacing: 24) {
            ProgressView()
              .controlSize(.large)
              .scaleEffect(1.2)

            Text(L10n.string("applying_settings", table: "Settings"))
              .font(.headline)
              .foregroundStyle(.secondary)
          }
        }
        .transition(.opacity.animation(.easeInOut(duration: 0.5)))
      }
    }
    // 起動時の初期値も受け取り、設定の代入が完了してから同期する。
    .onReceive(
      appSettings.$analysisDataSource.removeDuplicates()
        .combineLatest(
          appSettings.$accentColor.removeDuplicates(),
          languageSettings.$selection.removeDuplicates()
        )
        .receive(on: RunLoop.main)
    ) { _ in
      dataStore.syncWidgetSnapshot()
    }
    .onReceive(languageSettings.$selection.removeDuplicates().dropFirst()) { _ in
      // @Published emits before didSet persists the new preference.
      Task { @MainActor in
        WatchConnectivityManager.shared.resendLatestSnapshot()
      }
    }
    .onReceive(appSettings.$iCloudSyncEnabled.removeDuplicates().dropFirst()) { _ in
      print("iCloud設定変更検知 - RootView再構築開始")
      // タブインデックスを保存してリロード後に復元
      let currentTabIndex = appSettings.selectedTabIndex
      withAnimation(.easeInOut(duration: 0.2)) {
        isReloading = true
      }
      reloadDataStore(delay: 0.1, preserveTabIndex: currentTabIndex)
    }
  }

  private func reloadDataStore(delay: Double = 0.1, preserveTabIndex: Int? = nil) {
    // 連続トグル時の多段タイマー競合を防ぐため、既存タスクをキャンセルして単一 Task で直列化する
    reloadTask?.cancel()
    reloadTask = Task { @MainActor in
      let initialDelayNs = UInt64(max(0, (delay + 0.2) * 1_000_000_000))
      try? await Task.sleep(nanoseconds: initialDelayNs)
      guard !Task.isCancelled else { return }

      let isEnabled = AppDistribution.supportsICloudSync && appSettings.iCloudSyncEnabled
      print("DataStore再構成開始: iCloud \(isEnabled ? "有効" : "無効")")

      // iOS 17+ ではアプリ再起動なしで ModelContainer を新しい CloudKit 設定へ切り替える
      // 画面階層（viewID）は破棄しないため、設定画面に留まったままシームレスに反映される
      if #available(iOS 17, *) {
        let reconfigured = dataStore.reconfigure(iCloudEnabled: isEnabled)
        print("DataStore再構成完了: success=\(reconfigured), iCloud=\(dataStore.isICloudEnabled)")
      } else {
        dataStore.refreshRecords()
      }

      // タブインデックスを復元
      if let tabIndex = preserveTabIndex {
        appSettings.selectedTabIndex = tabIndex
      }

      // 完了したら、文字が読める程度の時間を確保してから消す
      try? await Task.sleep(nanoseconds: 500_000_000)
      guard !Task.isCancelled else { return }
      withAnimation(.easeInOut(duration: 0.4)) {
        self.isReloading = false
      }
    }
  }
}
