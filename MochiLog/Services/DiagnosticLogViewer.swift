import Foundation

/// Read-only categorization of local and received archives. Never rewrites the
/// append-only exchange stream, and retains unsupported future formats as general.
nonisolated enum DiagnosticLogViewer {
  private static let categorySet = Set(DiagnosticLogArchive.categories)

  static func days(in directory: URL) -> [String] {
    let files =
      (try? FileManager.default.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
    return files.filter { $0.pathExtension == "log" }.map {
      $0.deletingPathExtension().lastPathComponent
    }
    .filter { DiagnosticLogArchive.isValidDay($0) }
    .sorted(by: >)
  }

  static func categories(in text: String) -> [String] {
    var result = Set<String>()
    visit(text) { category, _, _ in result.insert(category) }
    return DiagnosticLogArchive.categories.filter { result.contains($0) }
  }

  static func text(_ text: String, category: String?) -> String {
    guard let category, categorySet.contains(category) else { return text }
    var result: [String] = []
    var lastHeader: String?
    visit(text) { actual, header, line in
      guard actual == category else { return }
      if lastHeader != header { result.append(header); lastHeader = header }
      result.append(line)
    }
    return result.joined(separator: "\n")
  }

  /// カテゴリ一覧とフィルタ済み本文を1パスで同時に構築する
  static func inspect(_ text: String, category: String?) -> (categories: [String], text: String) {
    let filterCategory = category.flatMap { categorySet.contains($0) ? $0 : nil }
    var foundCategories = Set<String>()
    var filteredLines: [String] = []
    var lastHeader: String?
    visit(text) { actual, header, line in
      foundCategories.insert(actual)
      guard let filterCategory, actual == filterCategory else { return }
      if lastHeader != header { filteredLines.append(header); lastHeader = header }
      filteredLines.append(line)
    }
    let orderedCategories = DiagnosticLogArchive.categories.filter { foundCategories.contains($0) }
    let resolvedText = filterCategory == nil ? text : filteredLines.joined(separator: "\n")
    return (orderedCategories, resolvedText)
  }

  /// Bound both the row count and text layout cost, including very long lines.
  /// Every character remains available across pages; the full copy/export stream
  /// is unchanged. This function is called only by the background loader.
  static func pages(_ text: String, maxLines: Int = 120, maxBytes: Int = 48 * 1024) -> [String] {
    precondition(maxLines > 0 && maxBytes >= 4)
    guard !text.isEmpty else { return [] }

    func splitPages(_ buffer: UnsafeBufferPointer<UInt8>) -> [String] {
      let count = buffer.count
      var result: [String] = []
      var pageStart = 0
      var pageEnd = 0
      var lines = 0
      var start = 0
      var end = 0

      @inline(__always)
      func flushPage() {
        if pageEnd > pageStart {
          result.append(String(decoding: buffer[pageStart..<pageEnd], as: UTF8.self))
        }
        pageStart = start
        pageEnd = start
        lines = 0
      }

      while end < count {
        let byte = buffer[end]
        let width = byte < 0x80 ? 1 : byte < 0xE0 ? 2 : byte < 0xF0 ? 3 : 4
        if end - start + width > maxBytes {
          if end > start {
            if (pageEnd - pageStart) + (end - start) > maxBytes || lines >= maxLines {
              flushPage()
            }
            pageEnd = end
          }
          start = end
        }
        end += width
        if byte == 10 || end == count {
          let size = end - start
          if (pageEnd - pageStart) + size > maxBytes || lines >= maxLines {
            flushPage()
          }
          pageEnd = end
          if byte == 10 { lines += 1 }
          start = end
        }
      }
      flushPage()
      return result
    }

    if let pages = text.utf8.withContiguousStorageIfAvailable(splitPages) {
      return pages
    }
    let utf8 = Array(text.utf8)
    return utf8.withUnsafeBufferPointer(splitPages)
  }

  private static func visit(_ text: String, consume: (String, String, String) -> Void) {
    var header =
      "# {\"type\":\"mochilog-diagnostic-log\",\"formatVersion\":1,\"appVersion\":\"unknown\",\"build\":\"unknown\"}"
    var fixedCategory: String?
    var supported = true
    withoutActuallyEscaping(consume) { escapingConsume in
      text.enumerateLines { line, _ in
        guard !line.isEmpty else { return }
        if line.hasPrefix("# "),
          let metadata = try? JSONSerialization.jsonObject(with: Data(line.utf8.dropFirst(2)))
            as? [String: Any],
          metadata["type"] as? String == "mochilog-diagnostic-log",
          let version = metadata["formatVersion"] as? Int
        {
          header = line
          supported = version == 1 || version == 2
          let category = metadata["category"] as? String
          fixedCategory = category.flatMap { categorySet.contains($0) ? $0 : nil }
          return
        }
        let category =
          supported ? (fixedCategory ?? DiagnosticLogArchive.category(for: line)) : "general"
        escapingConsume(category, header, line)
      }
    }
  }
}
