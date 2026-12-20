import Foundation

@main
struct WidgetSnapshotTests {
  @MainActor
  static func main() async throws {
    let original = "group.net.ryuya-dev.MochiLog"
    for path in ["Info.plist", "MochiLogWidget/Info.plist", "MochiLogShareExtension/Info.plist"] {
      let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
      let info = try PropertyListSerialization.propertyList(from: bytes, format: nil) as! [String: Any]
      precondition(info["ALTAppGroups"] as? [String] == [original])
      precondition(info["MochiLogAppGroupIdentifier"] as? String == original)
    }
    let groups = [" ", " group.a ", "group.a", "group.b", ""]
    var visited: [String] = []
    func resolve(_ accessible: Set<String>, configured: String = "group.c") -> String {
      visited = []
      return AppGroupConfiguration.resolve(altAppGroups: groups, configuredIdentifier: configured) {
        visited.append($0)
        return accessible.contains($0)
      }
    }
    precondition(resolve(["group.b", "group.c"]) == "group.b" && visited == ["group.a", "group.b"])
    precondition(resolve(["group.c", original]) == "group.c")
    precondition(resolve([original], configured: " group.b ") == original)
    precondition(visited == ["group.a", "group.b", original])
    precondition(resolve([]) == "group.a" && visited == ["group.a", "group.b", "group.c", original])
    precondition(AppGroupConfiguration.resolve(altAppGroups: [""], configuredIdentifier: nil,
      canAccess: { _ in false }) == original)
    precondition(AppGroupConfiguration.resolve(" group.c ") == "group.c")
    let fullWidth = "iPhone SE (第３世代)"
    precondition(DeviceNameLocalizer.localizedName(for: fullWidth, language: "en") == fullWidth)
    func widgetLanguage(_ selection: String?) -> String {
      L10n.resolveWidgetLanguage(selection, sharedSelection: "ja", preferredLanguages: ["fr-FR"])
    }
    precondition(widgetLanguage(nil) == "ja" && widgetLanguage(" ") == "ja")
    precondition(widgetLanguage("system") == "fr" && widgetLanguage("de") == "de")

    // 最初の保存を止めたまま別の要求を重ね、複数のフラッシュで同じ保存を待つ。
    let queue = WidgetSnapshotWriteQueue()
    var writes: [Int] = []
    var resume: CheckedContinuation<Void, Never>?
    queue.schedule { writes.append(0) }
    queue.schedule {
      await withCheckedContinuation { resume = $0 }
      writes.append(1)
    }
    let first = Task { await queue.flush() }
    let deadline = ContinuousClock.now + .seconds(5)
    while resume == nil {
      precondition(ContinuousClock.now < deadline, "フラッシュで保存が始まらない")
      await Task.yield()
    }
    queue.schedule { writes.append(2) }
    let second = Task { await queue.flush() }
    queue.schedule { writes.append(3) }
    resume?.resume()
    await first.value
    precondition(writes == [1, 3])
    await second.value
    await queue.flush()
    try await Task.sleep(for: .milliseconds(300))
    precondition(writes == [1, 3])
    print("PASS: 再署名後の共有領域、全角数字、保存待機中の更新と重複フラッシュ")
  }
}
