import Foundation

nonisolated struct ErrorLogEntry: Codable, Identifiable, Hashable, Sendable {
  let id: String  // filename / uuid
  let timestamp: Date
  let message: String
  let rawTextPreview: String?
}

nonisolated final class ErrorLogStore: Sendable {
  static let shared = ErrorLogStore()

  private let folderURL: URL
  private var fileManager: FileManager { .default }
  private let lock = NSLock()

  private init() {
    let fileManager = FileManager.default
    let appSupport: URL
    do {
      appSupport = try fileManager.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    } catch {
      // Fallback to temp
      appSupport = fileManager.temporaryDirectory
    }
    let base = appSupport.appendingPathComponent("MochiLog", isDirectory: true)
    folderURL = base.appendingPathComponent("ErrorLogs", isDirectory: true)
    try? fileManager.createDirectory(at: folderURL, withIntermediateDirectories: true)
  }

  func listLogs() -> [ErrorLogEntry] {
    lock.lock()
    defer { lock.unlock() }
    guard
      let files = try? fileManager.contentsOfDirectory(
        at: folderURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
    else { return [] }
    let decoder = JSONDecoder()
    var results: [ErrorLogEntry] = []
    for url in files where url.pathExtension == "json" {
      if let data = try? Data(contentsOf: url),
        let decoded = try? decoder.decode(ErrorLogEntry.self, from: data),
        decoded.id == url.lastPathComponent
      {
        results.append(decoded)
      }
    }
    // sort by timestamp desc
    return results.sorted { $0.timestamp > $1.timestamp }
  }

  func readLog(id: String) -> ErrorLogEntry? {
    lock.lock()
    defer { lock.unlock() }
    guard let url = logURL(id: id), let data = try? Data(contentsOf: url),
      let decoded = try? JSONDecoder().decode(ErrorLogEntry.self, from: data),
      decoded.id == id
    else { return nil }
    return decoded
  }

  /// 保持件数・保持期間の上限（長期利用での無制限肥大化を防ぐ）
  private static let maxLogCount = 200
  private static let maxRawBytes = 5 * 1024 * 1024
  private static let maxRetentionSeconds: TimeInterval = 30 * 86_400

  func saveLog(message: String, rawText: String?) {
    lock.lock()
    defer { lock.unlock() }
    let id = "log_\(UUID().uuidString).json"
    let entry = ErrorLogEntry(
      id: id, timestamp: Date(), message: message, rawTextPreview: rawText?.prefix(500).description)
    let url = folderURL.appendingPathComponent(id)
    if let data = try? JSONEncoder().encode(entry) {
      try? data.write(to: url, options: [.atomic])
    }
    // also optionally save raw text as a .txt alongside for inspection
    if let raw = rawText {
      let rawURL = url.deletingPathExtension().appendingPathExtension("txt")
      let preview = String(decoding: raw.utf8.prefix(Self.maxRawBytes - 2), as: UTF8.self)
      try? preview.write(to: rawURL, atomically: true, encoding: .utf8)
    }
    pruneOldLogs()
  }

  /// 上限件数・保持日数を超えた古いエラーログ（.json / .txt ペア）を自動削除する
  private func pruneOldLogs() {
    guard
      let files = try? fileManager.contentsOfDirectory(
        at: folderURL,
        includingPropertiesForKeys: [.contentModificationDateKey],
        options: [.skipsHiddenFiles]
      )
    else { return }
    let jsonFiles = files.filter { $0.pathExtension == "json" }
    guard jsonFiles.count > Self.maxLogCount
      || jsonFiles.contains(where: { url in
        let date =
          (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
          ?? .distantPast
        return Date().timeIntervalSince(date) > Self.maxRetentionSeconds
      })
    else { return }

    let now = Date()
    let sorted = jsonFiles.sorted { lhs, rhs in
      let lDate =
        (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        ?? .distantPast
      let rDate =
        (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        ?? .distantPast
      return lDate > rDate
    }
    for (index, url) in sorted.enumerated() {
      let modified =
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        ?? .distantPast
      if index >= Self.maxLogCount || now.timeIntervalSince(modified) > Self.maxRetentionSeconds {
        deleteLogFiles(id: url.lastPathComponent)
      }
    }
  }

  func deleteLog(id: String) {
    lock.lock()
    defer { lock.unlock() }
    deleteLogFiles(id: id)
  }

  private func deleteLogFiles(id: String) {
    guard let url = logURL(id: id) else { return }
    try? fileManager.removeItem(at: url)
    try? fileManager.removeItem(at: url.deletingPathExtension().appendingPathExtension("txt"))
  }

  private func logURL(id: String, extension suffix: String = "json") -> URL? {
    guard id.hasSuffix(".json"), id.hasPrefix("log_"),
      !id.contains("/"), !id.contains("\\"), !id.contains("\0")
    else { return nil }
    return folderURL.appendingPathComponent(id).deletingPathExtension().appendingPathExtension(suffix)
  }

  func readRawText(id: String) -> String? {
    lock.lock()
    defer { lock.unlock() }
    guard let rawURL = logURL(id: id, extension: "txt") else { return nil }
    guard let reader = try? FileHandle(forReadingFrom: rawURL) else { return nil }
    defer { try? reader.close() }
    guard let bytes = try? reader.read(upToCount: Self.maxRawBytes) else { return nil }
    return String(decoding: bytes, as: UTF8.self)
  }

  func rawFileURL(id: String) -> URL? {
    lock.lock()
    defer { lock.unlock() }
    guard let rawURL = logURL(id: id, extension: "txt") else { return nil }
    return fileManager.fileExists(atPath: rawURL.path) ? rawURL : nil
  }

  func clearAll() {
    lock.lock()
    defer { lock.unlock() }
    guard
      let files = try? fileManager.contentsOfDirectory(
        at: folderURL, includingPropertiesForKeys: nil, options: [])
    else { return }
    for url in files { try? fileManager.removeItem(at: url) }
  }
}
