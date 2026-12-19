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

  func testDuoCellsRoundTripAndLegacyYAML() async throws {
    let duo = BatteryRecord(
      logDate: Date(timeIntervalSince1970: 1_797_638_400), deviceName: "iPhone Duo",
      deviceModelCode: "iPhone19,4", cycleCount: 22, designCapacity: 4883,
      nominalCapacity: 4986, rawCapacity: 5031, lowRateCapacity: 5111,
      batteryCells: [
        BatteryCellMeasurement(
          packID: 0, cycleCount: 23, nominalCapacity: 1953, rawCapacity: 1969,
          lowRateCapacity: 2002, settingsDisplayPercent: 103, deflator: 99.2,
          avgTemp: 29, maxTemp: 49.7, minTemp: 17.4, maxVoltage: 4517, minVoltage: 3453,
          minSoC: 4, maxSoC: 50, firstUseDate: Date(timeIntervalSince1970: 1_795_651_200)),
        BatteryCellMeasurement(
          packID: 1, cycleCount: 22, designCapacity: 2962, nominalCapacity: 3033,
          rawCapacity: 3062, lowRateCapacity: 3109, settingsDisplayPercent: 104),
      ])
    let store = TestStore([])
    let result = try await importRecords([duo, record()], into: store)
    XCTAssertEqual(result.importedRecords, 2)
    XCTAssertTrue(result.errors.isEmpty)
    let restored = try XCTUnwrap(store.recordsDescending.first { $0.deviceName == "iPhone Duo" })
    XCTAssertEqual(restored.batteryCells, duo.batteryCells)
    XCTAssertEqual(restored.batteryCellsJSON, duo.batteryCellsJSON)
    XCTAssertEqual(restored.nominalCapacity, 4986)
    let legacy = try XCTUnwrap(store.recordsDescending.first { $0.deviceName == "iPhone 17" })
    XCTAssertTrue(legacy.batteryCells.isEmpty)
    XCTAssertNil(legacy.batteryCellsJSON)
    let yaml = try DataExportService.exportToYAML(records: [legacy])
    XCTAssertFalse(yaml.split(separator: "\n").contains { !$0.hasPrefix("#") && $0.contains("batteryCells:") })
    XCTAssertNil(DataExportService.ExportRecord(from: legacy).batteryCells)
  }

  func testInvalidCellMeasurementsDoNotCorruptTotals() async throws {
    let source = record()
    source.batteryCells = [
      BatteryCellMeasurement(
        packID: 0, cycleCount: 100, designCapacity: -1, nominalCapacity: 1490, rawCapacity: 1440,
        lowRateCapacity: -2, avgTemp: 27, minSoC: -1, maxSoC: 101),
      BatteryCellMeasurement(packID: 1, cycleCount: 100, nominalCapacity: 2000, rawCapacity: 2000),
    ]
    let store = TestStore([])
    _ = try await importRecords([source], into: store)
    let cell = try XCTUnwrap(store.recordsDescending.first?.batteryCells.first)
    XCTAssertNil(cell.designCapacity)
    XCTAssertNil(cell.lowRateCapacity)
    XCTAssertNil(cell.minSoC)
    XCTAssertNil(cell.maxSoC)
    XCTAssertEqual(cell.avgTemp, 27)

    source.batteryCells[0] = BatteryCellMeasurement(
      packID: 0, cycleCount: -1, nominalCapacity: 0, rawCapacity: 0)
    let invalidStore = TestStore([])
    _ = try await importRecords([source], into: invalidStore)
    let restored = try XCTUnwrap(invalidStore.recordsDescending.first)
    XCTAssertTrue(restored.batteryCells.isEmpty)
    XCTAssertEqual(restored.nominalCapacity, source.nominalCapacity)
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
