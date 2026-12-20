import Combine
import Foundation
#if canImport(UIKit)
  import UIKit
#endif

/// 自動修復の受信中・取り込み中のスリープ防止（画面自動ロック抑止）を一元管理する
@MainActor
enum AutoRepairIdleTimerGuard {
  private static var transferActive = false
  private static var importActive = false

  static func setTransferActive(_ active: Bool) {
    guard transferActive != active else { return }
    transferActive = active
    apply()
  }

  static func setImportActive(_ active: Bool) {
    guard importActive != active else { return }
    importActive = active
    apply()
  }

  private static func apply() {
    #if canImport(UIKit)
      UIApplication.shared.isIdleTimerDisabled = transferActive || importActive
    #endif
  }
}

/// ホーム画面で取り込めるようになるまで受信したファイルを保持する。
@MainActor
final class SharedImportQueue: ObservableObject {
  /// バッチ取り込み・自動修復のリアルタイム進捗
  struct ImportProgress: Equatable {
    var completed: Int
    var total: Int
    var isAutomaticRepair: Bool
  }

  static let shared = SharedImportQueue()
  @Published private(set) var revision = 0
  @Published var results: [FileImportResult] = []
  @Published private(set) var activeImportProgress: ImportProgress?
  private var pending: [URL] = []
  private var paused = false
  private var known: Set<URL> = []
  private var scopes: [URL: [URL]] = [:]
  private var sourceDeviceIDs: [URL: UUID] = [:]
  private var recentlyCompleted: [URL: Date] = [:]
  private var externalTab: (index: Int, openedAt: Date)?
  private var pendingAutomaticRepair = false
  private(set) var isConsuming = false
  private(set) var shouldPresentResults = false
  private(set) var shouldOpenDetail = false
  private let now: () -> Date

  /// サンドボックス内で不変な Inbox / MacTransferInbox の解決済みパスプレフィックス
  private static let cachedInboxPrefixes: (inbox: String, macInbox: String)? = {
    guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    else { return nil }
    let resolvedDocs = documents.standardizedFileURL.resolvingSymlinksInPath()
    return (
      inbox: resolvedDocs.appendingPathComponent("Inbox", isDirectory: true).path + "/",
      macInbox: resolvedDocs.appendingPathComponent("MacTransferInbox", isDirectory: true).path + "/"
    )
  }()

  init(now: @escaping () -> Date = Date.init) { self.now = now }

  func preserveExternalTab(_ index: Int) {
    externalTab = index == 0 ? nil : (index, now())
  }

  private func notifyPendingImports(passiveInbox: Bool = false) {
    // 起動直後に共有受信箱の読み込みが完了しても、外部から指定されたタブを優先する。
    defer { revision += 1 }
    let selected = AppSettings.shared.selectedTabIndex
    if passiveInbox, let externalTab, selected == externalTab.index,
      (0..<2).contains(now().timeIntervalSince(externalTab.openedAt))
    {
      return
    }
    externalTab = nil
    if selected != 0 { AppSettings.shared.selectedTabIndex = 0 }
  }

  private func pruneRecentlyCompleted() {
    guard !recentlyCompleted.isEmpty else { return }
    let current = now()
    recentlyCompleted = recentlyCompleted.filter { current.timeIntervalSince($0.value) < 2 }
  }

  func enqueue(
    _ url: URL, accessRoots: [URL] = [], presentsResults: Bool = true, opensDetail: Bool = false,
    physicalDeviceID: UUID? = nil, passiveInbox: Bool = false
  ) {
    pruneRecentlyCompleted()
    guard recentlyCompleted[url] == nil else { return }
    guard url.isFileURL, known.insert(url).inserted else { return }
    scopes[url] = ([url] + accessRoots).filter { $0.startAccessingSecurityScopedResource() }
    sourceDeviceIDs[url] = physicalDeviceID
    shouldPresentResults = shouldPresentResults || presentsResults
    shouldOpenDetail = shouldOpenDetail || opensDetail
    pending.append(url)
    notifyPendingImports(passiveInbox: passiveInbox)
  }

  /// 完了した Mac 転送をまとめて取り込み、結果を一つのシートに表示する。
  func enqueueBatch(
    _ items: [(url: URL, physicalDeviceID: UUID?)],
    isAutomaticRepair: Bool = false
  ) {
    guard !items.isEmpty else { return }
    pruneRecentlyCompleted()
    var added = false
    for item in items {
      guard item.url.isFileURL, recentlyCompleted[item.url] == nil,
        known.insert(item.url).inserted
      else { continue }
      scopes[item.url] = [item.url].filter { $0.startAccessingSecurityScopedResource() }
      sourceDeviceIDs[item.url] = item.physicalDeviceID
      pending.append(item.url)
      added = true
    }
    guard added else { return }
    if isAutomaticRepair {
      pendingAutomaticRepair = true
      let completed = activeImportProgress?.completed ?? 0
      let total = max(activeImportProgress?.total ?? 0, completed + pending.count)
      activeImportProgress = ImportProgress(
        completed: completed, total: total, isAutomaticRepair: true)
      AutoRepairIdleTimerGuard.setImportActive(true)
    }
    shouldPresentResults = true
    notifyPendingImports()
  }

  /// 取り込み・自動修復バッチの進捗を更新する
  func updateProgress(completed: Int, total: Int) {
    guard total > 0 else { return }
    let repair = pendingAutomaticRepair || (activeImportProgress?.isAutomaticRepair ?? false)
    guard repair || total >= 2 else { return }
    activeImportProgress = ImportProgress(
      completed: min(completed, total),
      total: total,
      isAutomaticRepair: repair
    )
    if repair {
      AutoRepairIdleTimerGuard.setImportActive(true)
    }
  }

  var isAutomaticRepairActive: Bool {
    pendingAutomaticRepair || (activeImportProgress?.isAutomaticRepair ?? false)
  }

  func begin() -> Bool {
    guard !paused, !isConsuming, !pending.isEmpty else { return false }
    isConsuming = true
    return true
  }

  func takeNext() -> [URL] {
    let result = pending
    pending.removeAll()
    return result
  }

  func physicalDeviceID(for url: URL) -> UUID? { sourceDeviceIDs[url] }

  /// 期限切れでは未処理のファイルとアクセス権を維持し、前面復帰時に再開する。
  func pause(remaining: ArraySlice<URL>) {
    pending.insert(contentsOf: remaining, at: 0)
    paused = true
  }

  func resumeIfPaused() {
    guard paused else { return }
    paused = false
    revision += 1
  }

  func finish() {
    isConsuming = false
    if paused {
      AutoRepairIdleTimerGuard.setImportActive(false)
      return
    }
    shouldPresentResults = false
    shouldOpenDetail = false
    pendingAutomaticRepair = false
    activeImportProgress = nil
    AutoRepairIdleTimerGuard.setImportActive(false)
  }

  func acknowledge(_ url: URL, saved: Bool = false) {
    if let root = SharedLogInbox.root {
      try? SharedLogInbox.acknowledge(url, saved: saved, at: root)
    }
    if saved, let prefixes = Self.cachedInboxPrefixes {
      let path = url.standardizedFileURL.resolvingSymlinksInPath().path
      if path.hasPrefix(prefixes.inbox) || path.hasPrefix(prefixes.macInbox) {
        try? FileManager.default.removeItem(at: url)
      }
    }
    // ZIP インポートで展開された一時ファイルは消費完了後に必ず掃除し、空の展開フォルダも削除する
    let fm = FileManager.default
    let zipRoot =
      fm.temporaryDirectory.appendingPathComponent("MochiLogZipImports", isDirectory: true)
      .standardizedFileURL.resolvingSymlinksInPath().path + "/"
    let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
    if resolved.path.hasPrefix(zipRoot) {
      try? fm.removeItem(at: resolved)
      var parent = resolved.deletingLastPathComponent()
      while parent.path.hasPrefix(zipRoot) {
        let remaining = (try? fm.contentsOfDirectory(atPath: parent.path)) ?? []
        guard remaining.isEmpty else { break }
        try? fm.removeItem(at: parent)
        parent = parent.deletingLastPathComponent()
      }
    }
    releaseForRetry(url)
  }

  /// 原本の移動・削除なしで、次回の再試行に備えて受信状態だけを解放する。
  func releaseForRetry(_ url: URL) {
    for scope in scopes.removeValue(forKey: url) ?? [] {
      scope.stopAccessingSecurityScopedResource()
    }
    sourceDeviceIDs.removeValue(forKey: url)
    known.remove(url)
    recentlyCompleted[url] = now()
    // 失敗・要確認の入力と提供元の原本は再試行用に残す。
  }
}

enum LogTextReader {
  nonisolated static func read(_ url: URL) throws -> String {
    try readOriginal(url).text
  }

  nonisolated static func readOriginal(_ url: URL) throws -> (text: String, bytes: Data) {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    var coordinationError: NSError?
    var result: Result<(String, Data), Error> = .failure(CocoaError(.fileReadUnknown))
    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) {
      readable in
      result = Result {
        let data = try Data(contentsOf: readable)
        return (try decode(data), data)
      }
    }
    if let coordinationError { throw coordinationError }
    return try result.get()
  }

  nonisolated static func decode(_ data: Data) throws -> String {
    let encodings: [String.Encoding] = [.utf8, .utf16, .shiftJIS, .isoLatin1]
    for encoding in encodings {
      // BOM がない場合は旧形式のバイト列を UTF-16 と誤認しないようにする。
      if encoding == .utf16 && !data.starts(with: [0xFF, 0xFE])
        && !data.starts(with: [0xFE, 0xFF])
      {
        continue
      }
      if let text = String(data: data, encoding: encoding) { return text }
    }
    throw CocoaError(.fileReadInapplicableStringEncoding)
  }
}
