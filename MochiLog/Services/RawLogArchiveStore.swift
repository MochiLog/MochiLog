import Compression
import CryptoKit
import Foundation
import ZIPFoundation

nonisolated struct RawLogArchiveEntry: Codable, Identifiable, Sendable, Equatable {
  enum Storage: String, Codable, Sendable { case staging, pack }
  var id: String { sha256 }
  let sha256: String
  let filename: String
  let source: String
  let logDate: Date
  let logDay: String
  var deviceName: String
  var deviceModelCode: String?
  var physicalDeviceID: UUID?
  var recordID: UUID?
  let rawBytes: Int
  var compressedBytes: Int
  var bucketKey: String
  var storage: Storage = .staging
  var generation: UUID?

  /// 機種情報のないログも同じ項目を持つよう、未確定値は明示的に null として記録する。
  func encode(to encoder: Encoder) throws {
    var fields = encoder.container(keyedBy: CodingKeys.self)
    try fields.encode(sha256, forKey: .sha256)
    try fields.encode(filename, forKey: .filename)
    try fields.encode(source, forKey: .source)
    try fields.encode(logDate, forKey: .logDate)
    try fields.encode(logDay, forKey: .logDay)
    try fields.encode(deviceName, forKey: .deviceName)
    try fields.encode(deviceModelCode, forKey: .deviceModelCode)
    try fields.encode(physicalDeviceID, forKey: .physicalDeviceID)
    try fields.encode(recordID, forKey: .recordID)
    try fields.encode(rawBytes, forKey: .rawBytes)
    try fields.encode(compressedBytes, forKey: .compressedBytes)
    try fields.encode(bucketKey, forKey: .bucketKey)
    try fields.encode(storage, forKey: .storage)
    try fields.encodeIfPresent(generation, forKey: .generation)
  }
}

nonisolated struct RawLogArchiveSummary: Sendable {
  var count = 0
  var compressedBytes = 0
  var rawBytes = 0
  var stagedCount = 0
  var reductionPercent: Double {
    rawBytes == 0 ? 0 : 100 * (1 - Double(compressedBytes) / Double(rawBytes))
  }
}

private nonisolated enum ArchiveFailure: Error {
  case invalidSize, corrupt, compression, missing
}

/// 出力は直接ファイルに流し、展開時も要求された長さ以上のメモリを確保しない。
private nonisolated final class ArchiveStream {
  private var stream: compression_stream
  private var ended = false

  init(_ operation: compression_stream_operation) throws {
    let pointer = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
    defer { pointer.deallocate() }
    guard compression_stream_init(pointer, operation, COMPRESSION_LZMA) == COMPRESSION_STATUS_OK
    else { throw ArchiveFailure.compression }
    stream = pointer.move()
  }

  deinit { compression_stream_destroy(&stream) }

  func write(
    _ data: Data, to file: FileHandle, finish: Bool = false,
    cancelled: () -> Bool = { false }
  ) throws {
    var output = Data(count: 64 * 1024)
    // 終端処理では入力長がゼロでも有効なポインタを渡す。
    let source = data.isEmpty ? Data([0]) : data
    try source.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
      guard let base = input.bindMemory(to: UInt8.self).baseAddress else {
        throw ArchiveFailure.compression
      }
      stream.src_ptr = base
      stream.src_size = data.count
      repeat {
        if cancelled() { throw CancellationError() }
        let written = try output.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
          guard let base = buffer.bindMemory(to: UInt8.self).baseAddress else {
            throw ArchiveFailure.compression
          }
          stream.dst_ptr = base
          stream.dst_size = buffer.count
          let status = compression_stream_process(
            &stream,
            finish ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
          guard status != COMPRESSION_STATUS_ERROR else { throw ArchiveFailure.compression }
          ended = status == COMPRESSION_STATUS_END
          return buffer.count - stream.dst_size
        }
        if written > 0 { try file.write(contentsOf: output.prefix(written)) }
      } while stream.src_size > 0 || (finish && !ended)
    }
  }

  static func decode(_ url: URL, _ body: (ArchiveStream) throws -> Void) throws {
    let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
    guard !bytes.isEmpty else { throw ArchiveFailure.corrupt }
    try bytes.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
      let reader = try ArchiveStream(COMPRESSION_STREAM_DECODE)
      guard let base = input.bindMemory(to: UInt8.self).baseAddress else {
        throw ArchiveFailure.compression
      }
      reader.stream.src_ptr = base
      reader.stream.src_size = input.count
      try body(reader)
      guard try reader.read(1, allowEnd: true).isEmpty, reader.ended, reader.stream.src_size == 0
      else { throw ArchiveFailure.corrupt }
    }
  }

  func read(_ count: Int, allowEnd: Bool = false, cancelled: () -> Bool = { false }) throws -> Data
  {
    var result = Data(count: count)
    var offset = 0
    try result.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
      while !ended && offset < count {
        if cancelled() { throw CancellationError() }
        let size = min(count - offset, 65536)
        guard let base = buffer.bindMemory(to: UInt8.self).baseAddress else {
          throw ArchiveFailure.compression
        }
        stream.dst_ptr = base.advanced(by: offset)
        stream.dst_size = size
        let before = stream.src_size
        let status = compression_stream_process(
          &stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
        ended = status == COMPRESSION_STATUS_END
        guard status != COMPRESSION_STATUS_ERROR,
          ended || before != stream.src_size || stream.dst_size != size
        else { throw ArchiveFailure.corrupt }
        offset += size - stream.dst_size
      }
    }
    guard offset == count || allowEnd else { throw ArchiveFailure.corrupt }
    return result.prefix(offset)
  }

  func integer<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
    try read(MemoryLayout<T>.size).withUnsafeBytes { T(littleEndian: $0.loadUnaligned(as: T.self)) }
  }
}

/// ファイル操作を直列化し、圧縮中も索引を参照できるように索引のロックを分ける。
nonisolated final class RawLogArchiveEngine: @unchecked Sendable {
  #if RAW_LOG_ARCHIVE_TEST
    var checkpoint: ((String) -> Void)?
  #endif
  static let maxBytes = 20 * 1024 * 1024
  private static let magic = Data("MLOGPK01".utf8)
  private let root: URL
  private let files = FileManager.default
  private var indexURL: URL { root.appendingPathComponent("index.json") }
  private var staging: URL { root.appendingPathComponent("staging") }
  private var packs: URL { root.appendingPathComponent("packs") }
  private let state = NSLock()
  private let operations = NSLock()
  private typealias Index = [String: RawLogArchiveEntry]
  private var index: Index = [:]

  init(root: URL) throws {
    self.root = root
    for directory in [root, staging, packs] {
      try files.createDirectory(
        at: directory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      try protect(directory, directory: true)
    }
    if files.fileExists(atPath: indexURL.path) {
      let data = try Data(contentsOf: indexURL)
      do {
        index = try JSONDecoder().decode(Index.self, from: data)
      } catch is DecodingError {
        throw ArchiveFailure.corrupt
      }
      for (id, entry) in index {
        guard id == entry.sha256, id.utf8.count == 64, id.allSatisfy(\.isHexDigit),
          (1...Self.maxBytes).contains(entry.rawBytes), entry.compressedBytes >= 0,
          !entry.bucketKey.isEmpty, !entry.bucketKey.contains("/"),
          (entry.storage == .pack) == (entry.generation != nil)
        else { throw ArchiveFailure.corrupt }
      }
      // 削除用パックの置換後、索引確定前に終了した場合は旧世代を復元する。
      for entry in Dictionary(grouping: index.values, by: \.bucketKey).values {
        guard let packed = entry.first(where: { $0.storage == .pack }),
          let generation = packed.generation
        else { continue }
        let backup = rollbackURL(packed.bucketKey, generation)
        if files.fileExists(atPath: backup.path) {
          try restore(backup, at: packURL(packed.bucketKey))
        }
      }
    } else {
      try commit([:])
    }
  }

  private func protect(_ url: URL, directory: Bool = false) throws {
    var attributes: [FileAttributeKey: Any] = [.posixPermissions: directory ? 0o700 : 0o600]
    #if os(iOS)
      attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
    #endif
    try files.setAttributes(attributes, ofItemAtPath: url.path)
    var target = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try target.setResourceValues(values)
  }

  private func fileURL(_ entry: RawLogArchiveEntry) -> URL {
    entry.storage == .pack
      ? packURL(entry.bucketKey)
      : staging.appendingPathComponent(entry.id + ".mlog.lzma")
  }

  private func packURL(_ key: String) -> URL { packs.appendingPathComponent(key + ".mlogpack") }
  private func rollbackURL(_ key: String, _ generation: UUID) -> URL {
    packURL(key).appendingPathExtension("rollback." + generation.uuidString)
  }

  private func temporary(_ url: URL) -> URL {
    url.appendingPathExtension("tmp." + UUID().uuidString)
  }

  private func write(_ url: URL, body: (FileHandle) throws -> Void) throws {
    guard files.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
    else { throw CocoaError(.fileWriteUnknown) }
    try protect(url)
    let handle = try FileHandle(forWritingTo: url)
    do {
      try body(handle)
      try handle.close()
    } catch {
      try? handle.close()
      throw error
    }
  }

  private func install(_ temporary: URL, at destination: URL) throws {
    if files.fileExists(atPath: destination.path) {
      _ = try files.replaceItemAt(
        destination, withItemAt: temporary, options: .usingNewMetadataOnly)
    } else {
      try files.moveItem(at: temporary, to: destination)
    }
  }

  private func restore(_ backup: URL, at target: URL) throws {
    // リンク作成直後の中断では両方が同じ実体を指す。置換は EINVAL となるためリンクだけを外す。
    if files.fileExists(atPath: target.path),
      let original = try files.attributesOfItem(atPath: backup.path)[.systemFileNumber]
        as? NSNumber,
      let current = try files.attributesOfItem(atPath: target.path)[.systemFileNumber] as? NSNumber,
      original == current
    {
      try files.removeItem(at: backup)
    } else {
      try install(backup, at: target)
    }
  }

  private func commit(_ next: Index) throws {
    let tmp = temporary(indexURL)
    defer { try? files.removeItem(at: tmp) }
    try write(tmp) { try $0.write(contentsOf: JSONEncoder().encode(next)) }
    try install(tmp, at: indexURL)
    index = next
  }

  private static func safeName(_ input: String) -> String {
    let unsafe = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
    let name = input.components(separatedBy: unsafe).joined(separator: "_")
      .trimmingCharacters(
        in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
    return name.isEmpty ? "Unknown" : name
  }

  private static func bucketName(_ name: String) -> String {
    var result = ""
    var remaining = 128
    for scalar in safeName(name).lowercased().unicodeScalars {
      guard scalar.utf8.count <= remaining else { break }
      remaining -= scalar.utf8.count
      result.unicodeScalars.append(scalar)
    }
    return result
  }

  private static func bucket(_ name: String, _ device: UUID?, _ day: String) -> String {
    let key =
      device.map { String($0.uuidString.prefix(8)) }
      ?? bucketName(name)
    return key + "_" + day.prefix(7)
  }

  private static func hash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  func contains(_ digest: String) -> Bool { state.withLock { index[digest] != nil } }

  var entries: [RawLogArchiveEntry] { state.withLock { Array(index.values) } }

  @discardableResult
  func archive(
    rawData: Data, filename: String, logDate: Date, deviceName: String,
    deviceModelCode: String?, physicalDeviceID: UUID?, recordID: UUID?, source: String
  ) throws -> RawLogArchiveEntry {
    guard (1...Self.maxBytes).contains(rawData.count) else { throw ArchiveFailure.invalidSize }
    let id = Self.hash(rawData)
    return try operations.withLock {
      try Task.checkCancellation()
      var next = state.withLock { index }
      if var entry = next[id] {
        if entry.deviceName == "Unknown" { entry.deviceName = deviceName }
        entry.deviceModelCode = entry.deviceModelCode ?? deviceModelCode
        entry.physicalDeviceID = entry.physicalDeviceID ?? physicalDeviceID
        entry.recordID = entry.recordID ?? recordID
        if entry.storage == .staging {
          entry.bucketKey = Self.bucket(entry.deviceName, entry.physicalDeviceID, entry.logDay)
        }
        if entry != next[id] {
          next[id] = entry
          try state.withLock { try commit(next) }
        }
        return entry
      }
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = .current
      let date = calendar.dateComponents([.year, .month, .day], from: logDate)
      guard let year = date.year, let month = date.month, let dayOfMonth = date.day else {
        throw ArchiveFailure.corrupt
      }
      let day = String(format: "%04d-%02d-%02d", year, month, dayOfMonth)
      var entry = RawLogArchiveEntry(
        sha256: id, filename: filename, source: source,
        logDate: logDate, logDay: day, deviceName: deviceName, deviceModelCode: deviceModelCode,
        physicalDeviceID: physicalDeviceID, recordID: recordID, rawBytes: rawData.count,
        compressedBytes: 0, bucketKey: Self.bucket(deviceName, physicalDeviceID, day))
      let target = fileURL(entry)
      let tmp = temporary(target)
      defer { try? files.removeItem(at: tmp) }
      try write(tmp) {
        #if RAW_LOG_ARCHIVE_TEST
          checkpoint?("compress")
        #endif
        try ArchiveStream(COMPRESSION_STREAM_ENCODE).write(
          rawData, to: $0, finish: true, cancelled: { Task.isCancelled })
      }
      entry.compressedBytes = try size(tmp)
      try install(tmp, at: target)
      next[id] = entry
      try state.withLock { try commit(next) }
      return entry
    }
  }

  private func size(_ url: URL) throws -> Int {
    guard let count = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, count > 0
    else { throw ArchiveFailure.corrupt }
    return count
  }

  private func unpack(
    _ url: URL, expected: [RawLogArchiveEntry], cancelled: () -> Bool,
    handler: (RawLogArchiveEntry, Data) throws -> Void
  ) throws {
    var remaining = Dictionary(uniqueKeysWithValues: expected.map { ($0.id, $0) })
    try ArchiveStream.decode(url) { reader in
      guard try reader.read(8) == Self.magic,
        try reader.integer(UInt32.self) == expected.count
      else { throw ArchiveFailure.corrupt }
      for _ in expected {
        guard try reader.integer(UInt16.self) == 64,
          let id = String(data: try reader.read(64), encoding: .utf8),
          let entry = remaining.removeValue(forKey: id),
          try reader.integer(UInt32.self) == entry.rawBytes
        else { throw ArchiveFailure.corrupt }
        let data = try reader.read(entry.rawBytes, cancelled: cancelled)
        guard Self.hash(data) == id else { throw ArchiveFailure.corrupt }
        try handler(entry, data)
      }
    }
  }

  private func visit(
    _ bucket: [RawLogArchiveEntry], ids: Set<String>?, cancelled: () -> Bool,
    handler: (RawLogArchiveEntry, Data) throws -> Void
  ) throws {
    let packed = bucket.filter { $0.storage == .pack }
    func selected(_ entry: RawLogArchiveEntry) -> Bool { ids?.contains(entry.id) ?? true }
    if let first = packed.first(where: selected) {
      try unpack(fileURL(first), expected: packed, cancelled: cancelled) { entry, bytes in
        if selected(entry) { try handler(entry, bytes) }
      }
    }
    for entry in bucket where entry.storage == .staging && selected(entry) {
      try ArchiveStream.decode(fileURL(entry)) { reader in
        let bytes = try reader.read(entry.rawBytes, cancelled: cancelled)
        guard Self.hash(bytes) == entry.id else { throw ArchiveFailure.corrupt }
        try handler(entry, bytes)
      }
    }
  }

  func forEachEntryByBucket(
    ids: Set<String>? = nil, allowMissing: Bool = false, shouldCancel: () -> Bool = { false },
    handler: (RawLogArchiveEntry, Data) throws -> Void
  ) throws {
    try operations.withLock {
      let all = entries
      if !allowMissing, let ids, !ids.isSubset(of: all.map(\.id)) { throw ArchiveFailure.missing }
      let groups = Dictionary(grouping: all, by: \.bucketKey)
      for key in groups.keys.sorted() {
        try visit(groups[key]!, ids: ids, cancelled: shouldCancel, handler: handler)
      }
    }
  }

  func readRawData(for entryID: String) throws -> Data {
    var result: Data?
    try forEachEntryByBucket(ids: [entryID]) { _, data in result = data }
    guard let result else { throw ArchiveFailure.missing }
    return result
  }

  func eligibleBuckets(forceAllMultiEntry: Bool = false) -> [String] {
    let calendar = Calendar(identifier: .gregorian)
    let month = calendar.dateInterval(of: .month, for: Date())!.start
    return Dictionary(grouping: entries, by: \.bucketKey).compactMap { key, bucket in
      let staged = bucket.filter { $0.storage == .staging }
      guard !staged.isEmpty else { return nil }
      return
        (forceAllMultiEntry
        ? bucket.count >= 2
        : staged.count >= 3 || staged.contains { $0.logDate < month }) ? key : nil
    }.sorted()
  }

  func compactEligibleBuckets(
    forceAllMultiEntry: Bool = false, shouldCancel: () -> Bool = { false }
  ) throws {
    for key in eligibleBuckets(forceAllMultiEntry: forceAllMultiEntry) {
      if shouldCancel() { return }
      do { try compact(key, shouldCancel: shouldCancel) } catch is CancellationError { return }
    }
  }

  func compact(_ key: String, shouldCancel: () -> Bool) throws {
    try operations.withLock {
      let bucket = entries.filter { $0.bucketKey == key }
      guard bucket.contains(where: { $0.storage == .staging }) else { return }
      try rebuild(key, bucket: bucket, deleting: [], cancelled: shouldCancel)
    }
  }

  private func rebuild(
    _ key: String, bucket: [RawLogArchiveEntry], deleting: Set<String>,
    cancelled: () -> Bool
  ) throws {
    let target = packURL(key)
    let tmp = temporary(target)
    defer { try? files.removeItem(at: tmp) }
    let kept = bucket.filter { !deleting.contains($0.id) }
    let generation = UUID()
    var length = 0
    if !kept.isEmpty {
      try write(tmp) { file in
        let encoder = try ArchiveStream(COMPRESSION_STREAM_ENCODE)
        var header = Self.magic
        withUnsafeBytes(of: UInt32(kept.count).littleEndian) { header.append(contentsOf: $0) }
        try encoder.write(header, to: file)
        try visit(bucket, ids: Set(kept.map(\.id)), cancelled: cancelled) { entry, bytes in
          var prefix = Data()
          withUnsafeBytes(of: UInt16(64).littleEndian) { prefix.append(contentsOf: $0) }
          prefix.append(contentsOf: entry.id.utf8)
          withUnsafeBytes(of: UInt32(bytes.count).littleEndian) { prefix.append(contentsOf: $0) }
          try encoder.write(prefix, to: file)
          try encoder.write(bytes, to: file, cancelled: cancelled)
        }
        try encoder.write(Data(), to: file, finish: true, cancelled: cancelled)
      }
      try unpack(tmp, expected: kept, cancelled: cancelled) { _, _ in }
      length = try size(tmp)
    }

    try state.withLock {
      if cancelled() { throw CancellationError() }
      // 確定する前に索引のバケットとの一致を確認する。
      guard bucket.allSatisfy({ index[$0.id]?.bucketKey == key }) else { throw CancellationError() }
      var next = index
      for entry in bucket where deleting.contains(entry.id) { next.removeValue(forKey: entry.id) }
      let total = kept.reduce(0) { $0 + $1.rawBytes }
      var assigned = 0
      for entry in kept {
        // 個別表示用にパック実サイズを原本の長さで按分する。
        let share =
          entry.id == kept.last?.id
          ? length - assigned
          : Int(Double(length) * Double(entry.rawBytes) / Double(total))
        assigned += share
        next[entry.id]?.compressedBytes = share
        next[entry.id]?.storage = .pack
        next[entry.id]?.generation = generation
      }
      // 同じパスの置換前に旧世代をハードリンクで保持し、索引の世代で復旧先を決める。
      var backup: URL?
      if !kept.isEmpty {
        if let old = bucket.compactMap(\.generation).first {
          let link = rollbackURL(key, old)
          if files.fileExists(atPath: link.path) { try files.removeItem(at: link) }
          try files.linkItem(at: target, to: link)
          backup = link
          #if RAW_LOG_ARCHIVE_TEST
            checkpoint?("link")
          #endif
        }
        do { try install(tmp, at: target) } catch {
          if let backup { try restore(backup, at: target) }
          throw error
        }
        #if RAW_LOG_ARCHIVE_TEST
          checkpoint?("pack")
        #endif
      }
      do { try commit(next) } catch {
        if let backup { try restore(backup, at: target) }
        throw error
      }
      #if RAW_LOG_ARCHIVE_TEST
        checkpoint?("index")
      #endif
      if let backup { try? removeIfPresent(backup) }
      if kept.isEmpty { try removeIfPresent(target) }
      for entry in bucket where entry.storage == .staging {
        try removeIfPresent(fileURL(entry))
      }
    }
  }

  private func removeIfPresent(_ url: URL) throws {
    if files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
  }

  func deleteEntries(ids: Set<String>, shouldCancel: () -> Bool = { false }) throws {
    try operations.withLock {
      try deleteEntriesLocked(ids: ids, shouldCancel: shouldCancel)
    }
  }

  /// 呼び出し元で operations を取得し、容量確認と削除の間の書き込みを防ぐ。
  private func deleteEntriesLocked(ids: Set<String>, shouldCancel: () -> Bool) throws {
    let all = entries
    let singles = all.filter { $0.storage == .staging && ids.contains($0.id) }
    if !singles.isEmpty {
      try state.withLock {
        if shouldCancel() { throw CancellationError() }
        var next = index
        for entry in singles { next.removeValue(forKey: entry.id) }
        try commit(next)
        for entry in singles { try removeIfPresent(fileURL(entry)) }
      }
    }
    let packed = all.filter { $0.storage == .pack }
    for (key, bucket) in Dictionary(grouping: packed, by: \.bucketKey)
    where bucket.contains(where: { ids.contains($0.id) }) {
      try rebuild(key, bucket: bucket, deleting: ids, cancelled: shouldCancel)
    }
  }

  func deleteEntries(forDeviceName name: String, shouldCancel: () -> Bool = { false }) throws {
    try deleteEntries(
      ids: Set(entries.filter { $0.deviceName == name }.map(\.id)), shouldCancel: shouldCancel)
  }

  func deleteAll() throws {
    try operations.withLock {
      try state.withLock {
        let urls = Set(index.values.map(fileURL))
        try commit([:])
        for url in urls where files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
      }
    }
    try cleanupOrphansAndTempFiles()
  }

  func prune(
    retentionMonths: Int, limitMB: Int, now: Date = Date(),
    shouldCancel: () -> Bool = { false }
  ) throws {
    guard retentionMonths > 0 || limitMB > 0 else { return }
    let cutoff = retentionMonths > 0
      ? Calendar(identifier: .gregorian).date(byAdding: .month, value: -retentionMonths, to: now)
      : nil
    let limit = min(max(0, limitMB), Int.max / 1_048_576) * 1_048_576
    try operations.withLock {
      var snapshot = entries
      var measuredBytes: Int?
      // 各回で少なくとも 1 件減るため、開始時の件数を上限にして新しい原本の一括削除を避ける。
      for _ in snapshot.indices {
        let ids = try pruningCandidates(
          snapshot, cutoff: cutoff, limit: limit, measuredBytes: measuredBytes,
          shouldCancel: shouldCancel)
        guard !ids.isEmpty else { return }
        try deleteEntriesLocked(ids: ids, shouldCancel: shouldCancel)
        guard limit > 0 else { return }
        if shouldCancel() { throw CancellationError() }
        // 共有辞書で再圧縮したパックの実サイズは、削除前の按分値からは決まらない。
        let summary = storageSummary()
        guard summary.count > 0, summary.compressedBytes > limit else { return }
        measuredBytes = summary.compressedBytes
        snapshot = entries
      }
    }
  }

  private func pruningCandidates(
    _ snapshot: [RawLogArchiveEntry], cutoff: Date?, limit: Int, measuredBytes: Int?,
    shouldCancel: () -> Bool
  ) throws -> Set<String> {
    var idsToDelete = Set<String>()
    var candidates: [Int] = []
    var remaining = measuredBytes ?? 0
    for (offset, entry) in snapshot.enumerated() {
      if shouldCancel() { throw CancellationError() }
      if let cutoff, entry.logDate < cutoff {
        idsToDelete.insert(entry.id)
      } else if limit > 0 {
        if measuredBytes == nil {
          let (total, overflow) = remaining.addingReportingOverflow(entry.compressedBytes)
          guard !overflow else { throw ArchiveFailure.corrupt }
          remaining = total
        }
        candidates.append(offset)
      }
    }
    if remaining > limit {
      // 日時の符号を考慮して昇順の整数キーに変換し、固定 8 回の基数ソートで古い順に並べる。
      let keys = snapshot.map { entry -> UInt64 in
        let bits = entry.logDate.timeIntervalSinceReferenceDate.bitPattern
        let sign = UInt64(1) << 63
        return bits & sign == 0 ? bits ^ sign : ~bits
      }
      for shift in stride(from: 0, to: 64, by: 8) {
        if shouldCancel() { throw CancellationError() }
        var bins = Array(repeating: [Int](), count: 256)
        for offset in candidates {
          bins[Int((keys[offset] >> shift) & 255)].append(offset)
        }
        candidates = bins.flatMap { $0 }
      }
      for offset in candidates {
        if remaining <= limit { break }
        let entry = snapshot[offset]
        remaining -= entry.compressedBytes
        idsToDelete.insert(entry.id)
      }
    }
    return idsToDelete
  }

  func storageSummary() -> RawLogArchiveSummary {
    state.withLock {
      var summary = RawLogArchiveSummary()
      var seen = Set<URL>()
      for entry in index.values {
        summary.count += 1
        summary.rawBytes += entry.rawBytes
        if entry.storage == .staging { summary.stagedCount += 1 }
        let url = fileURL(entry)
        if seen.insert(url).inserted { summary.compressedBytes += (try? size(url)) ?? 0 }
      }
      return summary
    }
  }

  func cleanupOrphansAndTempFiles(shouldCancel: () -> Bool = { false }) throws {
    try operations.withLock {
      for folder in [root, staging, packs] {
        let urls = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        for url in urls {
          if shouldCancel() { throw CancellationError() }
          let name = url.lastPathComponent
          try state.withLock {
            if folder == staging && name.hasSuffix(".mlog.lzma") {
              let id = String(name.dropLast(".mlog.lzma".count))
              if index[id]?.storage == .staging { return }
            } else if folder == packs && name.hasSuffix(".mlogpack") {
              if index.values.contains(where: {
                $0.storage == .pack && fileURL($0).lastPathComponent == name
              }) {
                return
              }
            } else if !name.contains(".tmp.") && !name.contains(".rollback.")
              && !name.hasSuffix(".tmp")
            {
              return
            }
            if files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
          }
        }
      }
    }
  }

  func exportToZIP(
    entryIDs: Set<String>? = nil, to destinationURL: URL,
    shouldCancel: () -> Bool = { false }
  ) throws -> Int {
    let tmp = temporary(destinationURL)
    defer { try? files.removeItem(at: tmp) }
    var names = Set<String>()
    do {
      let zip = try Archive(url: tmp, accessMode: .create)
      try protect(tmp)
      try forEachEntryByBucket(ids: entryIDs, shouldCancel: shouldCancel) { entry, data in
        let folder = Self.safeName(entry.deviceName)
        let name = Self.safeName(entry.filename)
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var path = folder + "/" + name
        var number = 1
        while !names.insert(path.lowercased()).inserted {
          number += 1
          path = folder + "/" + stem + "-\(number)" + (ext.isEmpty ? "" : "." + ext)
        }
        try zip.addEntry(
          with: path, type: .file, uncompressedSize: Int64(data.count),
          compressionMethod: .deflate, bufferSize: 65536
        ) { position, size in
          if shouldCancel() { throw CancellationError() }
          return data.subdata(in: Int(position)..<min(data.count, Int(position) + size))
        }
      }
    }
    try install(tmp, at: destinationURL)
    return names.count
  }
}

/// 索引の初期化と破損時の再作成を排他し、保管場所を専用ディレクトリに限定する。
nonisolated final class RawLogArchiveStorage: @unchecked Sendable {
  private let parent: URL?
  private let lock = NSLock()
  private var opened: RawLogArchiveEngine?

  init(parent: URL? = nil) { self.parent = parent }

  private func directory() throws -> URL {
    let base = try parent ?? FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    return base.appendingPathComponent("RawLogArchive", isDirectory: true)
  }

  private func open() throws -> RawLogArchiveEngine {
    if let opened { return opened }
    let result = try RawLogArchiveEngine(root: directory())
    opened = result
    return result
  }

  func engine() throws -> RawLogArchiveEngine { try lock.withLock { try open() } }

  func deleteAll() throws {
    let engine = try lock.withLock { () throws -> RawLogArchiveEngine? in
      do {
        return try open()
      } catch ArchiveFailure.corrupt {
        // 明示的な全削除に限り破損した索引を破棄する。権限・入出力エラーは伝播する。
        try Task.checkCancellation()
        opened = nil
        try FileManager.default.removeItem(at: directory())
        _ = try open()
        return nil
      }
    }
    try engine?.deleteAll()
  }
}

#if canImport(UIKit)
  import UIKit

  /// 期限切れと通常終了のどちらでもバックグラウンド時間を一度だけ返す。
  @MainActor
  final class RawArchiveBackgroundTask {
    private var identifier = UIBackgroundTaskIdentifier.invalid
    private(set) var expired = false

    init(onExpiration: @escaping () -> Void = {}) {
      identifier = UIApplication.shared.beginBackgroundTask(withName: "RawLogArchive") {
        [weak self] in
        self?.expired = true
        onExpiration()
        self?.end()
      }
    }

    func end() {
      guard identifier != .invalid else { return }
      UIApplication.shared.endBackgroundTask(identifier)
      identifier = .invalid
    }
  }
#endif

#if canImport(UIKit) || RAW_LOG_ARCHIVE_TEST
  @MainActor
  final class RawLogArchiveStore {
    #if !RAW_LOG_ARCHIVE_TEST
      static let shared = RawLogArchiveStore()
    #endif
    static let changed = Notification.Name("RawLogArchiveChanged")
    private let storage: RawLogArchiveStorage
    private var tail: Task<Void, Never>?
    private var maintenance: Task<Void, Never>?
    private var requested = false
    private var policyTask: Task<Void, Never>?

    init(parent: URL? = nil) {
      storage = RawLogArchiveStorage(parent: parent)
    }

    /// 前回書き出し中に終了した場合の一時ファイルは起動時にだけ削除する。
    func cleanInterruptedExports() {
      let files = FileManager.default
      let urls =
        (try? files.contentsOfDirectory(
          at: files.temporaryDirectory,
          includingPropertiesForKeys: nil)) ?? []
      let prefix = "MochiLog-Analytics-"
      for url in urls where url.lastPathComponent.hasPrefix(prefix) {
        let name = String(url.lastPathComponent.dropFirst(prefix.count))
        let parts = name.components(separatedBy: ".zip")
        guard parts.count == 2, UUID(uuidString: parts[0]) != nil,
          parts[1].isEmpty || parts[1].hasPrefix(".tmp.")
        else { continue }
        try? files.removeItem(at: url)
      }
    }

    func engine() throws -> RawLogArchiveEngine { try storage.engine() }

    /// レコード自体を渡さず、受け付け時点の値だけを保存処理に引き渡す。
    func enqueueArchive(
      rawData: Data, filename: String, record: BatteryRecord, source: String,
      physicalDeviceID: UUID? = nil
    ) -> Task<Void, Error>? {
      guard AppSettings.shared.rawLogArchiveEnabled,
        (1...RawLogArchiveEngine.maxBytes).contains(rawData.count)
      else { return nil }
      let date = record.logDate
      let name = record.deviceName
      let model = record.deviceModelCode ?? DeviceLibrary.getIdentifierForDeviceName(name)
      let deviceID = record.physicalDeviceID ?? physicalDeviceID
      let recordID = record.id
      let write = submit { storage in
        _ = try storage.engine().archive(
          rawData: rawData, filename: filename, logDate: date, deviceName: name,
          deviceModelCode: model, physicalDeviceID: deviceID, recordID: recordID, source: source)
      }
      return Task {
        try await write.value
        if !SharedImportQueue.shared.isConsuming { scheduleMaintenance() }
      }
    }

    /// 削除や書き出しが先に受け付けた保存を追い越さないよう、前の処理の終了を待つ。
    private func submit<T: Sendable>(
      _ action: @escaping @Sendable (RawLogArchiveStorage) throws -> T
    ) -> Task<T, Error> {
      let previous = tail
      let worker = Task.detached(priority: .utility) { [storage] in
        await previous?.value
        try Task.checkCancellation()
        let result = try action(storage)
        try Task.checkCancellation()
        return result
      }
      let protection = RawArchiveBackgroundTask { worker.cancel() }
      tail = Task {
        _ = await worker.result
        protection.end()
      }
      return worker
    }

    private func execute<T: Sendable>(
      _ action: @escaping @Sendable (RawLogArchiveStorage) throws -> T
    ) async throws -> T {
      try Task.checkCancellation()
      let worker = submit(action)
      return try await withTaskCancellationHandler {
        try await worker.value
      } onCancel: {
        worker.cancel()
      }
    }

    func perform<T: Sendable>(_ action: @escaping @Sendable (RawLogArchiveEngine) throws -> T)
      async throws -> T
    {
      try await execute { try action($0.engine()) }
    }

    func optimize(force: Bool) async throws {
      let keys = try await perform { $0.eligibleBuckets(forceAllMultiEntry: force) }
      for key in keys {
        try Task.checkCancellation()
        try await perform { try $0.compact(key, shouldCancel: { Task.isCancelled }) }
      }
    }

    private func prune() async throws {
      let months = AppSettings.shared.rawLogArchiveRetentionMonths
      let limit = AppSettings.shared.rawLogArchiveLimitMB
      guard months > 0 || limit > 0 else { return }
      try await perform {
        try $0.prune(retentionMonths: months, limitMB: limit, shouldCancel: { Task.isCancelled })
      }
    }

    func applyRetentionPolicyInBackground() {
      policyTask?.cancel()
      maintenance?.cancel()
      policyTask = Task {
        do { try await prune() } catch is CancellationError { return } catch { reportFailure() }
        notify()
      }
    }

    func scheduleMaintenance() {
      requested = true
      guard maintenance == nil else { return }
      maintenance = Task {
        defer {
          maintenance = nil
          if requested && !Task.isCancelled { scheduleMaintenance() }
        }
        while requested && !Task.isCancelled {
          requested = false
          do {
            try await perform {
              try $0.cleanupOrphansAndTempFiles(shouldCancel: { Task.isCancelled })
            }
            try await optimize(force: false)
            try await prune()
          } catch is CancellationError { return } catch { reportFailure() }
          notify()
        }
      }
    }

    func deleteEntries(ids: Set<String>) async throws {
      try await perform { try $0.deleteEntries(ids: ids, shouldCancel: { Task.isCancelled }) }
      notify()
    }

    func deleteEntries(forDeviceName name: String) async throws {
      try await perform {
        try $0.deleteEntries(forDeviceName: name, shouldCancel: { Task.isCancelled })
      }
      notify()
    }

    func deleteAll() async throws {
      try await execute { try $0.deleteAll() }
      notify()
    }

    private func notify() { NotificationCenter.default.post(name: Self.changed, object: nil) }

    func reportFailure() {
      NotificationCenter.default.post(
        name: Notification.Name("ShowImportError"), object: nil,
        userInfo: ["errorMessage": L10n.string("raw_archive_error", table: "Settings")])
    }
  }
#endif
