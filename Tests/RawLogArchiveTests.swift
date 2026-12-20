import CryptoKit
import Foundation
import ZIPFoundation

// macOS 上でも本体の保存待ち・全削除・再解析を一時領域で実行する。
extension RawLogArchiveStore {
  static let shared = RawLogArchiveStore(parent: RawLogArchiveTests.root)
}

@MainActor
final class RawArchiveBackgroundTask {
  let expired = false
  init(onExpiration: @escaping () -> Void = {}) {}
  func end() {}
}

struct FileImportResult {}

extension DeviceLibrary {
  static func getIdentifierForDeviceName(_ name: String) -> String? { nil }
}

extension DeviceProfileStoreStub {
  func capacityResolver() -> @Sendable (String?, String?, String) -> Int? {
    { _, _, name in DeviceLibrary.getCapacity(for: name) }
  }
}

extension AppSettings {
  var rawLogArchiveEnabled: Bool { true }
  var rawLogArchiveRetentionMonths: Int { 0 }
  var rawLogArchiveLimitMB: Int { 0 }
  var selectedTabIndex: Int {
    get { 0 }
    set {}
  }
  private static var repairVersion = 0
  var lastCompletedRawArchiveRepairVersion: Int {
    get { Self.repairVersion }
    set { Self.repairVersion = newValue }
  }
}

@main
struct RawLogArchiveTests {
  static let root = URL(fileURLWithPath: CommandLine.arguments[1])
  static let device = UUID(uuidString: "12345678-0000-4000-8000-000000000001")!
  static let date = Calendar(identifier: .gregorian).date(
    from: DateComponents(year: 2025, month: 1, day: 5))!
  static let files = FileManager.default

  static func check(_ condition: @autoclosure () throws -> Bool, line: UInt = #line) rethrows {
    if try !condition() { fatalError("検証失敗 \(line)") }
  }

  static func fails(_ operation: () throws -> Void) {
    do {
      try operation()
      fatalError("エラーにならなかった")
    } catch {}
  }

  static func bytes(_ number: Int) -> Data {
    var result = Data([0, 0xff, UInt8(number)])
    for i in 0..<2000 { result.append(contentsOf: "測定\(i)-\(i*i)\r\n".utf8) }
    return result
  }

  @discardableResult
  static func add(
    _ engine: RawLogArchiveEngine, _ n: Int, data: Data? = nil,
    origin: UUID? = device, name: String = "iPhone Duo"
  ) throws -> RawLogArchiveEntry {
    try engine.archive(
      rawData: data ?? bytes(n), filename: "same.ips",
      logDate: date.addingTimeInterval(Double(n * 86400)),
      deviceName: name, deviceModelCode: origin == nil ? nil : "iPhone19,4",
      physicalDeviceID: origin,
      recordID: origin, source: "manual")
  }

  static func killAt(_ point: String, deleting: String = "") throws {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = [root.path, point, deleting]
    try child.run()
    child.waitUntilExit()
    check(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL)
  }

  @MainActor
  static func checkRepair(_ engine: RawLogArchiveEngine) throws {
    let text = """
      {"timestamp":"2026-12-03 09:00:00.00 +0900","os_version":"iPhone OS 27.0","bug_type":"211"}
      {"_marker":"<metadata>","startTimestamp":"2026-12-02T00:00:00Z","deviceCapacity":256,"dramSize":8}
      {"name":"BatteryConfigValueHistogramFinal_V2","message":{"BatteryPackID":0,"Count":1,"last_value_CycleCount":23,"last_value_NominalChargeCapacity":1953,"last_value_AppleRawMaxCapacity":1969,"last_value_DOFU":1764201600,"last_value_UpdateTime":1796224455,"last_value_DailyMaxSoc":85,"last_value_DailyMinSoc":12}}
      {"name":"BatteryConfigValueHistogramFinal_V2","message":{"BatteryPackID":1,"Count":1,"last_value_CycleCount":22,"last_value_NominalChargeCapacity":3033,"last_value_AppleRawMaxCapacity":3062,"last_value_UpdateTime":1796224455,"last_value_DailyMaxSoc":85,"last_value_DailyMinSoc":12}}
      """
    let original = Data(text.utf8)
    let logDate = LogDateParser.parse("2026-12-03 09:00:00.00 +0900")!
    let old = BatteryRecord(
      logDate: logDate, deviceName: "iPhone Duo", physicalDeviceID: device,
      cycleCount: 23, designCapacity: 4883, nominalCapacity: 1953, rawCapacity: 1969, avgTemp: 25)
    let other = BatteryRecord(
      logDate: logDate, deviceName: "iPhone Duo", physicalDeviceID: UUID(),
      cycleCount: 23, designCapacity: 4883, nominalCapacity: 1953, rawCapacity: 1969)
    let entry = try engine.archive(
      rawData: original, filename: "t.ips", logDate: logDate,
      deviceName: old.deviceName, deviceModelCode: "iPhone19,4", physicalDeviceID: device,
      recordID: old.id, source: "manual")
    let data = try engine.readRawData(for: entry.id)
    var result = LogParser.parse(
      text: String(decoding: data, as: UTF8.self),
      enableValidation: false, saveErrorLog: false
    ) { _, _ in 4883 }
    check(result.deviceModelCode == nil && result.batteryCells.count == 2)
    let store = DataStore([old, other])
    store.failSave = true
    fails { _ = try RawLogArchiveReanalyzer.repair(entry, result: result, in: store) }
    check(store.persisted.count == 2 && store.persisted.first?.nominalCapacity == 1953)
    store.failSave = false
    try check(try RawLogArchiveReanalyzer.repair(entry, result: result, in: store))
    let fixed = store.persisted.first { $0.id == old.id }!
    check(store.persisted.count == 2 && fixed.batteryCells.count == 2 && other.batteryCells.isEmpty)
    check(
      fixed.nominalCapacity == 4986 && fixed.rawCapacity == 5031
        && fixed.deviceModelCode == "iPhone19,4")
    check(fixed.firstUseDate == Date(timeIntervalSince1970: 1_764_201_600) && fixed.avgTemp == 25)
    result.ram = "8 GB"
    result.lowRateCapacity = 4950
    result.avgTemp = 22
    result.maxTemp = 33
    result.minTemp = 18
    result.minVoltage = 3.3
    result.maxVoltage = 4.4
    result.dailyMinSoC = 12
    result.dailyMaxSoC = 85
    try check(try RawLogArchiveReanalyzer.repair(entry, result: result, in: store))
    let full = store.persisted.first { $0.id == old.id }!
    check(full.ram == "8 GB" && full.lowRateCapacity == 4950 && full.avgTemp == 25)
    check(
      full.minTemp == 18 && full.maxTemp == 33 && full.minVoltage == 3.3 && full.maxVoltage == 4.4)
    check(full.minSoC == 12 && full.maxSoC == 85)
    try check(try !RawLogArchiveReanalyzer.repair(entry, result: result, in: store))
    store.delete(full)
    try store.saveChanges()
    try check(try !RawLogArchiveReanalyzer.repair(entry, result: result, in: store))
    check(store.persisted == [other])
    print("PASS: 端末識別子欠落、片セル差し替え、保存失敗、欠損補完、再実行、削除済み記録の除外")
  }

  @MainActor
  static func checkConcurrentDeletion(_ engine: RawLogArchiveEngine) async throws {
    let first = try add(engine, 1, data: Data("first".utf8))
    let removed = try add(engine, 2, data: Data("removed".utf8))
    let next = try add(engine, 32, data: Data("next".utf8))
    let last = try add(engine, 62, data: Data("last".utf8))
    try engine.compactEligibleBuckets(forceAllMultiEntry: true)
    var progress: [Int] = []
    let report = try await RawLogArchiveReanalyzer.run(in: DataStore([])) { done, total in
      check(total == 4)
      progress.append(done)
      // 一覧の取得直後にパックの一部、次のバケットを読む直前にその全件を削除する。
      if done == 0 { try! engine.deleteEntries(ids: [removed.id]) }
      if done == 2 { try! engine.deleteEntries(ids: [next.id]) }
    }
    check(progress == [0, 1, 2, 3, 4])
    check(report.completed == 2 && report.skipped == 2 && report.failed == 2)
    let ids: Set<String> = [first.id, removed.id, next.id, last.id]
    fails { try engine.forEachEntryByBucket(ids: ids) { _, _ in } }
    fails { _ = try engine.exportToZIP(entryIDs: ids, to: root.appendingPathComponent("missing.zip")) }
    var visited: [String] = []
    try engine.forEachEntryByBucket(ids: ids, allowMissing: true) { entry, _ in
      visited.append(entry.id)
    }
    check(visited == [first.id, last.id])
    try engine.deleteAll()
    print("PASS: 再解析中の削除、進捗の完了、通常読み出しと書き出しの欠損検出")
  }

  static func checkRecompression(_ engine: RawLogArchiveEngine, random: Data) throws {
    let limit = 1_048_576
    // 長く圧縮しやすい原本に大きな按分値を持たせ、削除後の実サイズとの差を作る。
    let oldest = try add(engine, 0, data: Data(repeating: 0, count: limit * 2))
    try add(engine, 1, data: random)
    let newest = try add(engine, 2, data: Data(random.reversed()))
    try engine.compactEligibleBuckets(forceAllMultiEntry: true)
    let estimate = engine.entries.first { $0.id == oldest.id }!.compressedBytes
    let before = engine.storageSummary().compressedBytes
    check(before > limit && before - estimate <= limit)
    var commits = 0
    engine.checkpoint = { if $0 == "index" { commits += 1 } }
    try engine.prune(retentionMonths: 0, limitMB: 1)
    engine.checkpoint = nil
    check(commits == 2 && engine.storageSummary().compressedBytes <= limit)
    check(engine.entries.map(\.id) == [newest.id])
    try check(try engine.readRawData(for: newest.id) == Data(random.reversed()))
    try engine.deleteAll()
    print("PASS: 按分値で不足する場合だけ再圧縮後に追加削除し、最新の原本を保持")
  }

  @MainActor
  static func checkRecovery() async throws {
    let directory = root.appendingPathComponent("RawLogArchive")
    let index = directory.appendingPathComponent("index.json")
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    let sibling = root.appendingPathComponent("preserve.txt")
    try Data([1]).write(to: sibling)
    let orphan = directory.appendingPathComponent("orphan")
    try Data([2]).write(to: orphan)
    try Data("{broken".utf8).write(to: index)
    let store = RawLogArchiveStore.shared
    fails { _ = try store.engine() }
    check(files.fileExists(atPath: orphan.path))
    try await store.deleteAll()
    check(!files.fileExists(atPath: orphan.path) && files.fileExists(atPath: sibling.path))
    try check(try RawLogArchiveEngine(root: directory).entries.isEmpty)
    let record = BatteryRecord(
      logDate: date, deviceName: "iPhone Duo", cycleCount: 1, designCapacity: 4883,
      nominalCapacity: 4883, rawCapacity: 4883)
    let original = Data("invalid analytics".utf8)
    let first = store.enqueueArchive(
      rawData: original, filename: "first.ips", record: record, source: "manual")
    let second = store.enqueueArchive(
      rawData: original, filename: "second.ips", record: record, source: "manual")
    let entries = try await store.perform { $0.entries }
    try await first?.value
    try await second?.value
    check(entries.count == 1 && entries.first?.filename == "first.ips")
    let dataStore = DataStore([record])
    let report = try await RawLogArchiveReanalyzer.run(in: dataStore)
    check(report.failed == 1 && report.completed == 1)
    dataStore.failSave = true
    await RawLogArchiveReanalyzer.runIfNeeded(in: dataStore)
    check(AppSettings.shared.lastCompletedRawArchiveRepairVersion == 0)
    dataStore.failSave = false
    await RawLogArchiveReanalyzer.runIfNeeded(in: dataStore)
    check(AppSettings.shared.lastCompletedRawArchiveRepairVersion
      == RawLogArchiveReanalyzer.currentRepairVersion)
    let pending = store.enqueueArchive(
      rawData: bytes(9), filename: "pending.ips", record: record, source: "manual")
    try await store.deleteAll()
    try await pending?.value
    try check(try store.engine().entries.isEmpty)
    try await checkConcurrentDeletion(store.engine())
    print("PASS: 索引破損からの全削除と再作成、原本保存の順序、解析不能ログの試行済み記録")
  }

  @MainActor
  static func main() async throws {
    var engine = try RawLogArchiveEngine(root: root)
    if CommandLine.arguments.count > 2 {
      engine.checkpoint = { if $0 == CommandLine.arguments[2] { kill(getpid(), SIGKILL) } }
      let deleting = CommandLine.arguments[3]
      if deleting.isEmpty {
        try engine.compactEligibleBuckets()
      } else {
        try engine.deleteEntries(ids: [deleting])
      }
      return
    }
    fails { try add(engine, 0, data: Data()) }
    fails { try add(engine, 0, data: Data(count: RawLogArchiveEngine.maxBytes + 1)) }
    let one = try add(engine, 0, origin: nil)
    check(one.id == SHA256.hash(data: bytes(0)).map { String(format: "%02x", $0) }.joined())
    try check(try engine.readRawData(for: one.id) == bytes(0))
    let indexURL = root.appendingPathComponent("index.json")
    let data = try Data(contentsOf: indexURL)
    let json = try JSONSerialization.jsonObject(with: data) as! [String: [String: Any]]
    check(json[one.id]?["deviceModelCode"] is NSNull)
    for url in [root, indexURL, root.appendingPathComponent("staging/" + one.id + ".mlog.lzma")] {
      let attributes = try files.attributesOfItem(atPath: url.path)
      check(attributes[.posixPermissions] as? Int == (url == root ? 0o700 : 0o600))
      try check(
        try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }
    let updated = try add(engine, 0)
    check(
      engine.entries.count == 1 && updated.physicalDeviceID == device && updated.recordID == device)
    check(updated.deviceModelCode == "iPhone19,4" && updated.bucketKey == "12345678_2025-01")
    var checkedDuringCompression = false
    engine.checkpoint = { [engine] point in
      if point == "compress" { checkedDuringCompression = engine.contains(one.id) }
    }
    let two = try add(engine, 1)
    engine.checkpoint = nil
    check(checkedDuringCompression)
    let three = try add(engine, 2)
    let before = engine.storageSummary()
    check(before.stagedCount == 3 && before.reductionPercent > 0)
    let tmp = root.appendingPathComponent("packs/file.mlogpack.tmp.uuid")
    try Data([1]).write(to: tmp)
    let orphan = root.appendingPathComponent("staging/orphan.mlog.lzma")
    try Data([2]).write(to: orphan)
    var polls = 0
    try engine.compactEligibleBuckets {
      polls += 1
      return polls > 3
    }
    check(polls > 3)
    check(engine.storageSummary().stagedCount == 3)
    try killAt("pack")
    engine = try RawLogArchiveEngine(root: root)
    try engine.cleanupOrphansAndTempFiles()
    check(!files.fileExists(atPath: tmp.path) && !files.fileExists(atPath: orphan.path))
    check(engine.storageSummary().stagedCount == 3)
    try check(try engine.readRawData(for: two.id) == bytes(1))
    try killAt("index")
    engine = try RawLogArchiveEngine(root: root)
    try engine.cleanupOrphansAndTempFiles()
    try check(
      try files.contentsOfDirectory(atPath: root.appendingPathComponent("staging").path).isEmpty)
    check(engine.storageSummary().compressedBytes < before.compressedBytes)
    check(engine.storageSummary().stagedCount == 0)
    let four = try add(engine, 3)
    try killAt("link")
    engine = try RawLogArchiveEngine(root: root)
    try engine.cleanupOrphansAndTempFiles()
    try check(try engine.readRawData(for: three.id) == bytes(2))
    try killAt("pack")
    engine = try RawLogArchiveEngine(root: root)
    try engine.cleanupOrphansAndTempFiles()
    try engine.compactEligibleBuckets()
    try killAt("pack", deleting: two.id)
    engine = try RawLogArchiveEngine(root: root)
    try engine.cleanupOrphansAndTempFiles()
    for (i, entry) in [one, two, three, four].enumerated() {
      try check(try engine.readRawData(for: entry.id) == bytes(i))
    }
    let pack = root.appendingPathComponent("packs/12345678_2025-01.mlogpack")
    let good = try Data(contentsOf: pack)
    var bad = good
    bad[bad.count / 2] ^= 1
    try bad.write(to: pack)
    fails { _ = try engine.readRawData(for: one.id) }
    // 再解析で読み飛ばすのは索引から消えた ID だけで、壊れた原本は失敗させる。
    fails { try engine.forEachEntryByBucket(ids: [one.id], allowMissing: true) { _, _ in } }
    try good.write(to: pack)
    let zip = root.appendingPathComponent("test.zip")
    try check(try engine.exportToZIP(entryIDs: [one.id, two.id, three.id], to: zip) == 3)
    let archive = try Archive(url: zip, accessMode: .read)
    var extracted = Set<Data>()
    for path in ["same.ips", "same-2.ips", "same-3.ips"] {
      let entry = archive["iPhone Duo/" + path]!
      var data = Data()
      let crc = try archive.extract(entry) { data.append($0) }
      check(crc == entry.checksum)
      extracted.insert(data)
    }
    check(extracted == Set([bytes(0), bytes(1), bytes(2)]))
    let generation = engine.entries.first { $0.id == two.id }!.generation!
    let rollback = pack.appendingPathExtension("rollback." + generation.uuidString)
    try Data([1]).write(to: rollback)
    try engine.deleteEntries(ids: [two.id])
    check(!files.fileExists(atPath: rollback.path))
    fails { _ = try engine.readRawData(for: two.id) }
    try check(try Data(contentsOf: pack) != good)
    try check(try engine.readRawData(for: three.id) == bytes(2))
    try engine.prune(retentionMonths: 0, limitMB: 0)
    check(engine.entries.count == 3)
    let now = Calendar(identifier: .gregorian).date(
      byAdding: .month, value: 3, to: date.addingTimeInterval(86400))!
    try engine.prune(retentionMonths: 3, limitMB: 0, now: now)
    check(Set(engine.entries.map(\.id)) == [three.id, four.id])
    try add(engine, 32, name: "iPhone Duo")
    try add(engine, 5, origin: nil, name: "Watch/Series")
    try engine.compactEligibleBuckets()
    check(Set(engine.entries.map(\.bucketKey)).count == 3)
    let countBeforeCancellation = engine.entries.count
    fails { try engine.deleteEntries(forDeviceName: "iPhone Duo", shouldCancel: { true }) }
    check(engine.entries.count == countBeforeCancellation)
    try engine.deleteEntries(forDeviceName: "iPhone Duo")
    check(!files.fileExists(atPath: pack.path) && engine.entries.count == 1)
    try engine.deleteAll()
    let random = Data((0..<640000).map { _ in UInt8.random(in: 0...255) })
    let unicode = try add(engine, 4, origin: nil, name: String(repeating: "端", count: 50))
    check(unicode.bucketKey == String(repeating: "端", count: 42) + "_2025-01")
    try engine.deleteAll()
    try add(engine, 0, data: random)
    let latest = try add(engine, 1, data: Data(random.reversed()))
    try engine.compactEligibleBuckets(forceAllMultiEntry: true)
    check(engine.storageSummary().compressedBytes > 1_048_576)
    try engine.prune(retentionMonths: 0, limitMB: 1)
    check(engine.entries.map(\.id) == [latest.id])
    try check(try engine.readRawData(for: latest.id) == Data(random.reversed()))
    try add(engine, 0, data: random)
    try add(engine, -1, data: Data(random.map { $0 ^ 0x55 }))
    try engine.compactEligibleBuckets(forceAllMultiEntry: true)
    var replacements = 0
    engine.checkpoint = { if $0 == "pack" { replacements += 1 } }
    try engine.prune(retentionMonths: 0, limitMB: 1)
    engine.checkpoint = nil
    check(replacements == 1 && engine.entries.map(\.id) == [latest.id])
    check(engine.storageSummary().compressedBytes <= 1_048_576)
    try check(try engine.readRawData(for: latest.id) == Data(random.reversed()))
    print("PASS: 容量制限で古い原本を複数削除しても月別パックの置換は一度だけ")
    try engine.deleteAll()
    check(engine.storageSummary().count == 0)
    try checkRecompression(engine, random: random)
    let missing = try add(engine, 0)
    let stagingURL = root.appendingPathComponent("staging/\(missing.id).mlog.lzma")
    try files.removeItem(at: stagingURL)
    try engine.deleteEntries(ids: [missing.id])
    check(engine.entries.isEmpty)
    let current = Date()
    for n in 0..<3 {
      try engine.archive(
        rawData: Data([UInt8(n)]), filename: "../same.ips", logDate: current,
        deviceName: "../Watch", deviceModelCode: nil, physicalDeviceID: nil, recordID: nil,
        source: "manual")
      check(engine.eligibleBuckets().count == (n == 2 ? 1 : 0))
      check(engine.eligibleBuckets(forceAllMultiEntry: true).count == (n >= 1 ? 1 : 0))
    }
    try engine.compactEligibleBuckets()
    try check(try engine.exportToZIP(to: zip) == 3)
    let safe = try Archive(url: zip, accessMode: .read)
    check(safe.allSatisfy { !$0.path.contains("..") && !$0.path.hasPrefix("/") })
    try engine.deleteAll()
    try checkRepair(engine)
    try await checkRecovery()
    print("PASS: 原本照合、重複補完、月別圧縮、強制終了と復旧、破損検出、削除、剪定、ZIP")
  }
}
