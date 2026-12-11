import Foundation

struct ErrorLogEntry: Codable, Identifiable, Hashable {
  let id: String  // filename / uuid
  let timestamp: Date
  let message: String
  let rawTextPreview: String?
}

final class ErrorLogStore {
  static let shared = ErrorLogStore()

  private let folderURL: URL
  private let fileManager = FileManager.default

  private init() {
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
    guard
      let files = try? fileManager.contentsOfDirectory(
        at: folderURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
    else { return [] }
    let decoder = JSONDecoder()
    var results: [ErrorLogEntry] = []
    for url in files where url.pathExtension == "json" {
      if let data = try? Data(contentsOf: url),
        let decoded = try? decoder.decode(ErrorLogEntry.self, from: data)
      {
        results.append(decoded)
      }
    }
    // sort by timestamp desc
    return results.sorted { $0.timestamp > $1.timestamp }
  }

  func readLog(id: String) -> ErrorLogEntry? {
    let url = folderURL.appendingPathComponent(id)
    guard let data = try? Data(contentsOf: url),
      let decoded = try? JSONDecoder().decode(ErrorLogEntry.self, from: data)
    else { return nil }
    return decoded
  }

  /// 保持件数・保持期間の上限（長期利用での無制限肥大化を防ぐ）
  private static let maxLogCount = 200
  private static let maxRetentionSeconds: TimeInterval = 30 * 86_400

  func saveLog(message: String, rawText: String?) {
    let id = "log_\(UUID().uuidString).json"
    let entry = ErrorLogEntry(
      id: id, timestamp: Date(), message: message, rawTextPreview: rawText?.prefix(500).description)
    let url = folderURL.appendingPathComponent(id)
    if let data = try? JSONEncoder().encode(entry) {
      try? data.write(to: url, options: [.atomic])
    }
    // also optionally save raw text as a .txt alongside for inspection
    if let raw = rawText {
      let rawURL = folderURL.appendingPathComponent(
        id.replacingOccurrences(of: ".json", with: ".txt"))
      try? raw.write(to: rawURL, atomically: true, encoding: .utf8)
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
        deleteLog(id: url.lastPathComponent)
      }
    }
  }

  func deleteLog(id: String) {
    let url = folderURL.appendingPathComponent(id)
    try? fileManager.removeItem(at: url)
    // also delete txt file
    let rawURL = folderURL.appendingPathComponent(
      id.replacingOccurrences(of: ".json", with: ".txt"))
    try? fileManager.removeItem(at: rawURL)
  }

  func readRawText(id: String) -> String? {
    let rawURL = folderURL.appendingPathComponent(
      id.replacingOccurrences(of: ".json", with: ".txt"))
    return try? String(contentsOf: rawURL, encoding: .utf8)
  }

  func rawFileURL(id: String) -> URL? {
    let rawURL = folderURL.appendingPathComponent(
      id.replacingOccurrences(of: ".json", with: ".txt"))
    return fileManager.fileExists(atPath: rawURL.path) ? rawURL : nil
  }

  func clearAll() {
    guard
      let files = try? fileManager.contentsOfDirectory(
        at: folderURL, includingPropertiesForKeys: nil, options: [])
    else { return }
    for url in files { try? fileManager.removeItem(at: url) }
  }
}
