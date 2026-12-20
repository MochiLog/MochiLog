// Run with scripts/test-shared-import.sh. Uses the production queue and text reader.
import Foundation

struct FileImportResult {}

@MainActor
final class AppSettings {
  static let shared = AppSettings()
  var selectedTabIndex = 2
}

@main
struct SharedImportQueueTests {
  @MainActor
  static func main() throws {
    var now = Date(timeIntervalSince1970: 1_000)
    let queue = SharedImportQueue(now: { now })
    let first = URL(fileURLWithPath: "/tmp/first.ips")
    let second = URL(fileURLWithPath: "/tmp/second.ips")
    let third = URL(fileURLWithPath: "/tmp/third.ips")
    for tab in [1, 2] {
      let imports = SharedImportQueue(now: { now })
      AppSettings.shared.selectedTabIndex = tab
      imports.preserveExternalTab(tab)
      imports.enqueue(first, passiveInbox: true)
      assert(AppSettings.shared.selectedTabIndex == tab, "受動的な受信箱回収は外部遷移を優先する")
      imports.enqueueBatch([(second, nil)])
      assert(AppSettings.shared.selectedTabIndex == 0, "Mac 転送では直後でもホームに戻る")
      assert(imports.revision == 2 && imports.begin() && imports.takeNext() == [first, second])
      imports.acknowledge(first)
      imports.acknowledge(second)
      imports.finish()
      AppSettings.shared.selectedTabIndex = tab
      imports.preserveExternalTab(tab)
      imports.enqueue(third)
      assert(AppSettings.shared.selectedTabIndex == 0, "明示的に開いたファイルは抑制しない")
      imports.acknowledge(third)
      AppSettings.shared.selectedTabIndex = tab
      imports.preserveExternalTab(tab)
      now = now.addingTimeInterval(2)
      imports.enqueue(first, passiveInbox: true)
      assert(AppSettings.shared.selectedTabIndex == 0, "2 秒後は受信箱回収でもホームに戻る")
      imports.acknowledge(first)
    }
    AppSettings.shared.selectedTabIndex = 2
    assert(!queue.begin())
    queue.enqueue(URL(string: "https://example.com/log.ips")!)
    assert(!queue.begin(), "Non-file URLs must be ignored")
    queue.enqueue(first)
    queue.enqueue(second)
    queue.enqueue(first)
    assert(AppSettings.shared.selectedTabIndex == 0)
    assert(queue.begin(), "Cold-launch URLs must survive until a consumer mounts")
    assert(!queue.begin(), "Two HomeViews must not consume the same batch")
    assert(queue.takeNext() == [first, second], "Deduplication must preserve order")
    queue.enqueue(third)
    assert(queue.takeNext() == [third], "Late arrivals must not replace active results")
    queue.acknowledge(first)
    queue.enqueue(first)
    assert(queue.takeNext().isEmpty, "Immediate duplicate scene delivery must be suppressed")
    now = now.addingTimeInterval(3)
    queue.enqueue(first)
    assert(queue.takeNext() == [first], "Explicit retry must be possible after completion")
    queue.acknowledge(first)
    queue.acknowledge(second)
    queue.acknowledge(third)
    queue.finish()
    assert(!queue.begin())
    assert(!queue.shouldPresentResults)
    now = now.addingTimeInterval(3)
    queue.enqueue(second, presentsResults: false)
    assert(!queue.shouldPresentResults, "Silent share preference must be retained")
    queue.enqueue(third)
    assert(queue.shouldPresentResults, "Picker input must make a mixed batch visible")
    assert(queue.begin())
    assert(queue.takeNext() == [second, third])
    queue.acknowledge(second)
    queue.acknowledge(third)
    queue.finish()

    now = now.addingTimeInterval(3)
    queue.enqueue(first, presentsResults: false, opensDetail: true)
    assert(
      queue.shouldOpenDetail && !queue.shouldPresentResults,
      "Direct single-file import must request detail without the batch sheet")
    assert(queue.begin())
    assert(queue.takeNext() == [first])
    queue.enqueue(second, presentsResults: true)
    assert(
      queue.shouldPresentResults,
      "Extension input must retain the batch sheet even during a direct import")
    assert(queue.takeNext() == [second])
    queue.acknowledge(first)
    queue.acknowledge(second)
    queue.finish()
    assert(
      !queue.shouldOpenDetail && !queue.shouldPresentResults,
      "Presentation preferences must not leak into the next import")

    // 自動修復バッチの進捗トラッキングと完了時のリセットを検証する
    now = now.addingTimeInterval(3)
    queue.enqueueBatch(
      [(url: first, physicalDeviceID: nil), (url: second, physicalDeviceID: nil)],
      isAutomaticRepair: true
    )
    assert(queue.isAutomaticRepairActive, "自動修復バッチ登録直後から修復中フラグが有効であること")
    assert(
      queue.activeImportProgress == SharedImportQueue.ImportProgress(
        completed: 0, total: 2, isAutomaticRepair: true),
      "受信から取り込みへの切替時に 0/N 進捗が即時公開されること")
    assert(queue.begin())
    assert(queue.takeNext() == [first, second])
    queue.updateProgress(completed: 1, total: 2)
    assert(
      queue.activeImportProgress == SharedImportQueue.ImportProgress(
        completed: 1, total: 2, isAutomaticRepair: true))
    queue.acknowledge(first)
    queue.acknowledge(second)
    queue.finish()
    assert(!queue.isAutomaticRepairActive && queue.activeImportProgress == nil, "完了時に進捗状態がクリアされること")

    now = now.addingTimeInterval(3)
    queue.enqueueBatch([(first, UUID()), (second, UUID())])
    assert(queue.begin())
    let interrupted = queue.takeNext()
    queue.pause(remaining: interrupted[...])
    queue.finish()
    assert(!queue.begin())
    queue.resumeIfPaused()
    assert(queue.begin() && queue.takeNext() == interrupted)
    // 先頭だけ確定後に 2 件目の保管が中断された場合は、その原本と個体 ID を残す。
    let pendingDevice = queue.physicalDeviceID(for: second)
    queue.acknowledge(first)
    queue.pause(remaining: interrupted[1...])
    queue.finish()
    assert(!queue.begin())
    queue.resumeIfPaused()
    assert(queue.begin() && queue.takeNext() == [second])
    assert(pendingDevice != nil && queue.physicalDeviceID(for: second) == pendingDevice)
    queue.releaseForRetry(second)
    queue.finish()

    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let text = "バッテリーのログ\n{\"cycleCount\":42}"
    for (index, encoding) in [String.Encoding.utf8, .utf16, .shiftJIS].enumerated() {
      let url = directory.appendingPathComponent("\(index).ips")
      try text.data(using: encoding)!.write(to: url)
      let original = try LogTextReader.readOriginal(url)
      assert(original.bytes == text.data(using: encoding)! && original.text == text)
      let actual = try LogTextReader.read(url)
      assert(actual == text, "Encoding \(encoding) must round-trip")
      assert(FileManager.default.fileExists(atPath: url.path), "Reading must not delete input")
    }
    let empty = directory.appendingPathComponent("empty.ips")
    try Data().write(to: empty)
    let emptyText = try LogTextReader.read(empty)
    assert(emptyText.isEmpty)
    do {
      _ = try LogTextReader.read(directory.appendingPathComponent("missing.ips"))
      fatalError("Missing input must throw")
    } catch {}
    let dateStrings = [
      "2026-09-01T12:00:00+0900", "2026-09-01T12:00:00+09:00",
      "2026-09-01T03:00:00Z", "2026-09-01T03:00:00.000Z",
      "2026-09-01 12:00:00.00 +0900", "2026-09-01 12:00:00 +0900",
    ]
    let expected = LogDateParser.parse(dateStrings[0])!
    for value in dateStrings {
      assert(LogDateParser.parse(value) == expected, "Timestamp must parse: \(value)")
    }
    assert(LogDateParser.parse("not a date") == nil)
    print(
      "PASS: queue delivery, exclusive consumer, late arrivals, retries, encodings, missing/empty files"
    )
  }
}
