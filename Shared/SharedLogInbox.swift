import Foundation

/// Copies belong to the app group, never to the source provider. A batch only
/// becomes visible to the app after every attachment has finished loading.
enum SharedLogInbox {
  static let groupIdentifier = AppGroupConfiguration.identifier
  /// App Group のルートURLはプロセス実行中不変のためキャッシュする
  static let root: URL? = FileManager.default.containerURL(
    forSecurityApplicationGroupIdentifier: groupIdentifier)?
    .appendingPathComponent("SharedLogInbox", isDirectory: true)

  static func begin(at root: URL) throws -> URL {
    let batch = root.appendingPathComponent("." + UUID().uuidString + ".pending", isDirectory: true)
    try FileManager.default.createDirectory(at: batch, withIntermediateDirectories: true)
    return batch
  }

  static let maximumFileBytes = 64 * 1024 * 1024
  static let maximumBatchBytes = 256 * 1024 * 1024

  @discardableResult
  static func copy(
    _ source: URL, index: Int, into batch: URL,
    remainingBytes: Int = maximumBatchBytes, checkCancellation: () throws -> Void = {}
  ) throws -> Int {
    try checkCancellation()
    let limit = min(maximumFileBytes, remainingBytes)
    if let size = try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > limit {
      throw CocoaError(.fileReadTooLarge)
    }
    let folder = batch.appendingPathComponent(String(index), isDirectory: true)
    // The parent is created only by begin(); a provider callback cannot recreate a canceled batch.
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    do {
      var coordinationError: NSError?
      var copyResult: Result<Int, Error> = .failure(CocoaError(.fileReadUnknown))
      NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError)
      { readable in
        copyResult = Result {
          try checkCancellation()
          let values = try readable.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
          ])
          guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw CocoaError(.fileReadUnsupportedScheme)
          }
          guard let size = values.fileSize, size <= limit else {
            throw CocoaError(.fileReadTooLarge)
          }
          let destination = folder.appendingPathComponent(source.lastPathComponent)
          try FileManager.default.copyItem(at: readable, to: destination)
          try checkCancellation()
          let actualSize = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize
          guard let actualSize, actualSize <= limit else { throw CocoaError(.fileReadTooLarge) }
          return actualSize
        }
      }
      if let coordinationError { throw coordinationError }
      return try copyResult.get()
    } catch {
      try? FileManager.default.removeItem(at: folder)
      throw error
    }
  }

  static func publish(_ batch: URL) throws {
    let name = String(batch.lastPathComponent.dropFirst()).replacingOccurrences(
      of: ".pending", with: ".ready")
    try FileManager.default.moveItem(
      at: batch, to: batch.deletingLastPathComponent().appendingPathComponent(name))
  }

  static func pendingFiles(at root: URL) throws -> [URL] {
    guard FileManager.default.fileExists(atPath: root.path) else { return [] }
    let batches = try FileManager.default.contentsOfDirectory(
      at: root, includingPropertiesForKeys: nil
    )
    .filter { $0.pathExtension == "ready" }
    var files: [URL] = []
    for batch in batches {
      guard
        let enumerator = FileManager.default.enumerator(
          at: batch,
          includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
          options: [.skipsHiddenFiles])
      else { continue }
      for case let file as URL in enumerator {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        if values.isRegularFile == true && values.isSymbolicLink != true { files.append(file) }
      }
    }
    return files.sorted { $0.path < $1.path }
  }

  static func acknowledge(_ file: URL, saved: Bool, at root: URL) throws {
    let itemFolder = file.deletingLastPathComponent()
    let batch = itemFolder.deletingLastPathComponent()
    guard
      batch.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path,
      batch.pathExtension == "ready"
    else { return }
    if saved {
      if FileManager.default.fileExists(atPath: file.path) {
        try FileManager.default.removeItem(at: file)
      }
      // .needsReview 時に Review/<batch>/<itemFolder>/<file> へ退避された原本も手動保存後に削除する
      let reviewBatch = root.appendingPathComponent("Review").appendingPathComponent(
        batch.lastPathComponent)
      let reviewItemFolder = reviewBatch.appendingPathComponent(itemFolder.lastPathComponent)
      let reviewFile = reviewItemFolder.appendingPathComponent(file.lastPathComponent)
      if FileManager.default.fileExists(atPath: reviewFile.path) {
        try FileManager.default.removeItem(at: reviewFile)
      }
      if FileManager.default.fileExists(atPath: reviewItemFolder.path),
        (try? FileManager.default.contentsOfDirectory(atPath: reviewItemFolder.path))?.isEmpty
          == true
      {
        try? FileManager.default.removeItem(at: reviewItemFolder)
      }
      if FileManager.default.fileExists(atPath: reviewBatch.path),
        (try? FileManager.default.contentsOfDirectory(atPath: reviewBatch.path))?.isEmpty == true
      {
        try? FileManager.default.removeItem(at: reviewBatch)
      }
    } else {
      let review = root.appendingPathComponent("Review").appendingPathComponent(
        batch.lastPathComponent
      )
      .appendingPathComponent(itemFolder.lastPathComponent)
      try FileManager.default.createDirectory(at: review, withIntermediateDirectories: true)
      if FileManager.default.fileExists(atPath: file.path) {
        try FileManager.default.moveItem(
          at: file, to: review.appendingPathComponent(file.lastPathComponent))
      }
    }
    if FileManager.default.fileExists(atPath: itemFolder.path),
      (try? FileManager.default.contentsOfDirectory(atPath: itemFolder.path))?.isEmpty == true
    {
      try? FileManager.default.removeItem(at: itemFolder)
    }
    if FileManager.default.fileExists(atPath: batch.path),
      (try? FileManager.default.contentsOfDirectory(atPath: batch.path))?.isEmpty == true
    {
      try? FileManager.default.removeItem(at: batch)
    }
  }

  /// 中断された古い .pending ディレクトリおよび保持期限を超えた Review 退避バッチを掃除する
  nonisolated static func cleanupStaleItems(
    at root: URL,
    now: Date = Date(),
    pendingMaxAge: TimeInterval = 3_600,
    reviewMaxAge: TimeInterval = 7 * 86_400
  ) {
    let fm = FileManager.default
    guard fm.fileExists(atPath: root.path) else { return }

    // 1. 共有拡張キャンセル・強制終了等で残留した古い .pending を削除
    if let topItems = try? fm.contentsOfDirectory(
      at: root, includingPropertiesForKeys: [.contentModificationDateKey], options: [])
    {
      for item in topItems where item.pathExtension == "pending" {
        let modified =
          (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
          ?? .distantPast
        if now.timeIntervalSince(modified) >= pendingMaxAge {
          try? fm.removeItem(at: item)
        }
      }
    }

    // 2. 手動確認されずに一定期間経過した Review/ 配下の古いバッチを削除
    let reviewRoot = root.appendingPathComponent("Review", isDirectory: true)
    if let reviewItems = try? fm.contentsOfDirectory(
      at: reviewRoot, includingPropertiesForKeys: [.contentModificationDateKey], options: [])
    {
      for item in reviewItems {
        let modified =
          (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
          ?? .distantPast
        if now.timeIntervalSince(modified) >= reviewMaxAge {
          try? fm.removeItem(at: item)
        }
      }
    }
  }
}
