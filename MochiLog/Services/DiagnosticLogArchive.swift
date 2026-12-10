import Foundation

/// Versioned feature files plus an append-only stream for older diagnostic peers.
/// Keep this Foundation-only format aligned with the desktop implementations.
enum DiagnosticLogArchive {
  static let formatVersion = 2
  nonisolated static let categories = [
    "background", "local-collection", "pc-transfer", "live-battery", "cloud-sync", "pairing",
    "general",
  ]
  private static let lock = NSLock()
  /// プロセス中に 0o600 パーミッションを確認済みのファイルパス（lock 内でのみアクセス）
  private static var ensuredPermissionPaths: Set<String> = []

  /// YYYY-MM-DD 形式の高速 ASCII 検証（正規表現コンパイルを回避）
  nonisolated static func isValidDay(_ value: String) -> Bool {
    let utf8 = value.utf8
    guard utf8.count == 10 else { return false }
    let index = utf8.startIndex
    @inline(__always)
    func isDigit(_ offset: Int) -> Bool {
      let b = utf8[utf8.index(index, offsetBy: offset)]
      return b >= 48 && b <= 57
    }
    return isDigit(0) && isDigit(1) && isDigit(2) && isDigit(3)
      && utf8[utf8.index(index, offsetBy: 4)] == 45
      && isDigit(5) && isDigit(6)
      && utf8[utf8.index(index, offsetBy: 7)] == 45
      && isDigit(8) && isDigit(9)
  }

  nonisolated static func category(for message: String) -> String {
    @inline(__always)
    func has(_ needle: String) -> Bool {
      message.range(of: needle, options: .caseInsensitive) != nil
    }
    if has("local scheduler:") || has("background") || has("os wake") {
      return "background"
    }
    if has("live battery") || has("current battery") || has("battery snapshot") {
      return "live-battery"
    }
    if has("pairing") || has("usb trust") || message.contains("ペアリング") {
      return "pairing"
    }
    if has("cloud sharing") || has("cloudkit") || has("icloud") {
      return "cloud-sync"
    }
    if has("local diagnostics") || has("local collection") {
      return "local-collection"
    }
    if has("connection:") || has("transfer") || has("preflight:")
      || has("bonjour") || has("collection") || message.contains("受信")
    {
      return "pc-transfer"
    }
    return "general"
  }

  private static func safe(_ value: String) -> String {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(min(value.utf8.count, 64))
    for b in value.utf8 {
      let allowed =
        (b >= 97 && b <= 122) || (b >= 65 && b <= 90) || (b >= 48 && b <= 57) || b == 46 || b == 45
      if allowed {
        bytes.append(b)
        if bytes.count == 64 { break }
      }
    }
    return bytes.isEmpty ? "unknown" : String(decoding: bytes, as: UTF8.self)
  }

  @discardableResult static func append(
    _ event: String, root: URL,
    appVersion: String, build: String, legacy: Bool = false
  ) -> Bool {
    let day = String(event.prefix(10))
    guard isValidDay(day) else {
      return false
    }
    lock.lock(); defer { lock.unlock() }
    let category = category(for: event)
    let version = legacy ? 1 : formatVersion
    let identity = legacy ? "legacy" : safe(appVersion) + "-" + safe(build)
    let folder = root.appendingPathComponent(day, isDirectory: true)
    let file = folder.appendingPathComponent("\(category)-v\(version)-\(identity).log")
    let aggregate = root.appendingPathComponent("\(day).log")
    let marker = folder.appendingPathComponent(".compat-v\(version)-\(identity)")
    let fm = FileManager.default

    func makeHeaderData(for headerCategory: String) throws -> Data {
      let metadata: [String: Any] = [
        "type": "mochilog-diagnostic-log", "formatVersion": version,
        "category": headerCategory, "appVersion": legacy ? "unknown" : appVersion,
        "build": legacy ? "unknown" : build, "recordLayout": "timestamp | message",
        "createdAt": String(event.prefix(while: { $0 != " " })),
        "timeZone": TimeZone.autoupdatingCurrent.identifier,
      ]
      let json = try JSONSerialization.data(withJSONObject: metadata, options: .sortedKeys)
      var result = Data()
      result.reserveCapacity(json.count + 3)
      result.append(contentsOf: "# ".utf8)
      result.append(json)
      result.append(10)
      return result
    }

    do {
      if !fm.fileExists(atPath: folder.path) {
        try fm.createDirectory(
          at: folder, withIntermediateDirectories: true,
          attributes: [.posixPermissions: 0o700])
      }
      var body = Data()
      body.reserveCapacity(event.utf8.count + 1)
      body.append(contentsOf: event.utf8)
      body.append(10)

      // ファイル新規作成時のみヘッダ JSON を生成し、通常追記時のシリアライズを回避する
      try appendBytes(body, to: file, makeInitialHeader: { try makeHeaderData(for: category) })
      // 既存チャンクのオフセットを維持するため、互換ストリームは追記専用とする
      if !fm.fileExists(atPath: marker.path) {
        let combinedHeader = try makeHeaderData(for: "combined")
        try appendBytes(combinedHeader, to: aggregate)
        try combinedHeader.write(to: marker, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marker.path)
      }
      try appendBytes(body, to: aggregate)
      return true
    } catch { return false }  // 診断ログの失敗で収集や転送を中断しない
  }

  private static func appendBytes(
    _ bytes: Data, to url: URL, makeInitialHeader: (() throws -> Data)? = nil
  ) throws {
    let fm = FileManager.default
    let path = url.path
    if !fm.fileExists(atPath: path) {
      let header = try makeInitialHeader?() ?? Data()
      var initial = Data()
      initial.reserveCapacity(header.count + bytes.count)
      initial.append(header)
      initial.append(bytes)
      try initial.write(to: url, options: .atomic)
      try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
      ensuredPermissionPaths.insert(path)
      return
    }
    if !ensuredPermissionPaths.contains(path) {
      try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
      ensuredPermissionPaths.insert(path)
    }
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: bytes)
  }

  /// Only a validated date may select a folder for pruning or user deletion.
  static func removeDay(_ day: String, root: URL) {
    guard isValidDay(day) else {
      return
    }
    lock.lock()
    defer { lock.unlock() }
    let dayPrefix = root.appendingPathComponent(day, isDirectory: true).path
    let logPath = root.appendingPathComponent("\(day).log").path
    ensuredPermissionPaths.remove(logPath)
    ensuredPermissionPaths = ensuredPermissionPaths.filter { !$0.hasPrefix(dayPrefix) }
    try? FileManager.default.removeItem(at: root.appendingPathComponent("\(day).log"))
    try? FileManager.default.removeItem(at: root.appendingPathComponent(day, isDirectory: true))
  }
}
