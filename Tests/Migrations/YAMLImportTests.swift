import XCTest

@testable import MochiLog

@MainActor
final class YAMLImportTests: XCTestCase {
  private final class TestStore: DataStore {
    private var stored: [BatteryRecord]

    init(_ records: [BatteryRecord]) {
      stored = records
      super.init()
    }

    override func refreshRecords() { updateCachedRecords(stored) }
    override func insert(_ record: BatteryRecord) { stored.append(record) }
    override func saveChanges() throws { refreshRecords() }
  }

  private func record(id: UUID? = nil, cycles: Int = 100, soc: Int? = nil) -> BatteryRecord {
    BatteryRecord(
      logDate: Date(timeIntervalSince1970: 1_780_000_000),
      deviceName: "iPhone 17", physicalDeviceID: id, cycleCount: cycles,
      designCapacity: 3692, nominalCapacity: 3490, rawCapacity: 3440, maxSoC: soc)
  }

  private func importRecords(_ records: [BatteryRecord], into store: TestStore) async throws
    -> DataImportService.ImportResult
  {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try DataExportService.exportToYAML(records: records)
      .write(to: url, atomically: true, encoding: .utf8)
    return try await DataImportService.importFromYAML(
      url: url, dataStore: store, allowDuplicates: false)
  }

  func testLegacyAndIdentifiedRecordsMatchInBothDirections() async throws {
    let identified = record(id: UUID())
    let legacy = record()
    for (existing, incoming) in [(legacy, identified), (identified, legacy)] {
      let store = TestStore([existing])
      let result = try await importRecords([incoming], into: store)
      XCTAssertEqual(result.skippedDuplicates, 1)
      XCTAssertEqual(result.importedRecords, 0)
      XCTAssertEqual(store.count, 1)
    }
  }

  func testDistinctPhysicalDevicesAreKeptAndInvalidRowsAreSkipped() async throws {
    let other = UUID()
    let store = TestStore([record(id: UUID()), record()])
    let result = try await importRecords(
      [record(id: other), record(id: other, cycles: -1), record(id: other, soc: 101)],
      into: store)
    XCTAssertEqual(result.importedRecords, 1)
    XCTAssertEqual(result.errors.count, 2)
    XCTAssertEqual(store.count, 3)
  }

  func testOversizedBackupIsRejectedBeforeDecoding() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data().write(to: url)
    let writer = try FileHandle(forWritingTo: url)
    try writer.truncate(atOffset: 50 * 1024 * 1024 + 1)
    try writer.close()
    do {
      _ = try await DataImportService.importFromYAML(
        url: url, dataStore: TestStore([]), allowDuplicates: false)
      XCTFail("Oversized backup accepted")
    } catch let error as CocoaError {
      XCTAssertEqual(error.code, .fileReadTooLarge)
    }
  }
}
