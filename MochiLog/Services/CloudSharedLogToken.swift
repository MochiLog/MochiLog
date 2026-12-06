import CryptoKit
import Foundation

/// Versioned origin token. No component is ever used as an unchecked path.
nonisolated struct CloudSharedLogToken {
  let scope: String
  let origin: UUID
  let base: String
  var value: String { "Shared::\(scope)::\(origin.uuidString)::\(base)" }
  /// Account scope is deliberately excluded from support logs.
  static func debugLabel(_ text: String) -> String {
    if let token = parse(text) { return "Shared[origin=\(token.origin.uuidString)]::\(token.base)" }
    if text.hasPrefix("Shared::") { return "Shared[invalid token]" }
    return String(
      String.UnicodeScalarView(
        text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(800)))
  }
  static func validScope(_ text: String) -> Bool {
    text.utf8.count == 64
      && text.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
  }
  static func parse(_ text: String) -> Self? {
    let parts = text.components(separatedBy: "::")
    guard (5...6).contains(parts.count), parts[0] == "Shared",
      validScope(parts[1]), let origin = UUID(uuidString: parts[2])
    else { return nil }
    let base = parts.dropFirst(3).joined(separator: "::")
    guard validBase(base) else { return nil }
    return Self(scope: parts[1], origin: origin, base: base)
  }
  static func validBase(_ text: String) -> Bool {
    let parts = text.components(separatedBy: "::")
    return isValidBaseParts(parts, rawText: text)
  }

  private static func isValidBaseParts(_ parts: [String], rawText: String) -> Bool {
    guard (2...3).contains(parts.count), parts[0] == "Host" || parts[0] == "Watch",
      let name = parts.last, name.hasPrefix("Analytics-"), name.hasSuffix(".ips.ca.synced"),
      !name.contains("/"), !name.contains("\\"), !name.contains(".."),
      !name.localizedCaseInsensitiveContains("session"),
      !rawText.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
      rawText.utf8.count <= 800
    else { return false }
    if parts.count == 3 {
      guard parts[0] == "Watch", parts[1].hasPrefix("ProxiedDevice-") else { return false }
      let hexPart = parts[1].utf8.dropFirst("ProxiedDevice-".utf8.count)
      return !hexPart.isEmpty
        && hexPart.allSatisfy {
          ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 70) || ($0 >= 97 && $0 <= 102)
        }
    }
    return true
  }

  static func measurementOrigin(base: String, origin: UUID) -> UUID? {
    let parts = base.components(separatedBy: "::")
    guard isValidBaseParts(parts, rawText: base) else { return nil }
    if parts[0] == "Host" { return origin }
    guard parts.count == 3 else { return nil }
    let hash = SHA256.hash(data: Data("\(origin.uuidString)|\(parts[1])".utf8))
    var b = Array(hash.prefix(16)); b[6] = (b[6] & 15) | 80; b[8] = (b[8] & 63) | 128
    return UUID(
      uuid: (
        b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
        b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]
      ))
  }

  /// 論理レコードの一致判定用キー（文字列補間を避けるための値型）
  private struct LogicalRecordKey: Hashable {
    let id: UUID
    let origin: UUID
    let timestamp: TimeInterval
  }

  /// Coalesce one logical content-derived record without deleting cloud objects.
  /// Metadata may be localized differently on independently importing devices.
  static func coalesced<T>(
    _ rows: [T], id: (T) -> UUID, origin: (T) -> UUID?,
    date: (T) -> Date
  ) -> [T] {
    var seen = Set<LogicalRecordKey>()
    return rows.filter { row in
      let recordID = id(row)
      guard recordID.uuid.6 >> 4 == 5, let source = origin(row) else { return true }
      let key = LogicalRecordKey(
        id: recordID, origin: source, timestamp: date(row).timeIntervalSince1970)
      return seen.insert(key).inserted
    }
  }

  /// Every replica retains the same oldest creation timestamp. Only strictly
  /// newer copies may be removed; ties are retained so no replica can delete
  /// a different "last copy". The source/date must match as well as the v5 ID.
  static func redundantCopies<T>(
    _ rows: [T], id: (T) -> UUID, origin: (T) -> UUID?,
    date: (T) -> Date, createdAt: (T) -> Date
  ) -> [T] {
    redundantCopies(rows, optionalID: { id($0) }, origin: origin, date: date, createdAt: createdAt)
  }

  /// `recordID` が nil の旧レコードに対してランダム UUID を生成せずに重複コピーを検出するオーバーロード
  static func redundantCopies<T>(
    _ rows: [T], optionalID: (T) -> UUID?, origin: (T) -> UUID?,
    date: (T) -> Date, createdAt: (T) -> Date
  ) -> [T] {
    var oldest: [LogicalRecordKey: Date] = [:]
    var hasDuplicates = false
    for row in rows {
      guard let recordID = optionalID(row), recordID.uuid.6 >> 4 == 5, let source = origin(row)
      else { continue }
      let key = LogicalRecordKey(
        id: recordID, origin: source, timestamp: date(row).timeIntervalSince1970)
      let created = createdAt(row)
      if let existing = oldest[key] {
        hasDuplicates = true
        if created < existing { oldest[key] = created }
      } else {
        oldest[key] = created
      }
    }
    guard hasDuplicates else { return [] }
    return rows.filter { row in
      guard let recordID = optionalID(row), recordID.uuid.6 >> 4 == 5, let source = origin(row)
      else { return false }
      let key = LogicalRecordKey(
        id: recordID, origin: source, timestamp: date(row).timeIntervalSince1970)
      guard let first = oldest[key] else { return false }
      return createdAt(row) > first
    }
  }
  static func recordID(origin: UUID, digest: String) -> UUID {
    let hash = SHA256.hash(
      data: Data("mochilog.pc-record.v1|\(origin.uuidString)|\(digest.lowercased())".utf8))
    var b = Array(hash.prefix(16)); b[6] = (b[6] & 15) | 80; b[8] = (b[8] & 63) | 128
    return UUID(
      uuid: (
        b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
        b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]
      ))
  }
}
