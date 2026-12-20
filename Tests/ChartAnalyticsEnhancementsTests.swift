// 既存のグラフ検証と同じ日付・判定関数を使う。
func checkBatteryHistory() {
  let sameDay: [Reading] = [
    (day(0), "A", 790, 78), (day(1), "A", 800, 77),
    (day(2), "A", 10, 100), (day(2).addingTimeInterval(60), "A", 11, 99),
  ]
  check(Analytics.cycleComparisonPoints(from: sameDay).map(\.cycleCount) == [790, 800],
    "同日内の連続した急落で交換を確定しない")
  check(cycles([790, 800, 10, 11, 12, 799, 801]) == [790, 799, 800, 801],
    "数日後に回復しても異常な低値だけを除く")
  check(cycles([790, 800, 10, 11, 801, 1, 2]) == [1, 2],
    "回復後の本当の交換は確定する")
  let midnight: [Reading] = [
    (day(0), "A", 800, 77), (day(2).addingTimeInterval(-60), "A", 10, 100),
    (day(2), "A", 11, 99),
  ]
  check(Analytics.cycleComparisonPoints(from: midnight).map(\.cycleCount) == [10, 11],
    "経過時間ではなく日付の境界で判断する")
}

func checkPhysicalDevices() {
  let first = UUID().uuidString
  let second = UUID().uuidString
  let model = "iPhone 15"
  typealias DeviceLog = (date: Date, deviceName: String, timelineKey: String, osVersion: String?)
  let logs: [DeviceLog] = [
    (day(0), model, first, "iOS 18.5"), (day(1), model, second, "iOS 26.0"),
    (day(2), model, first, "iOS 18.5"), (day(2), model, second, "iOS 26.0"),
    (day(3), model, first, "iOS 18.6"), (day(9), model, second, "iOS 26.1"),
  ]
  let markers = Analytics.osUpdateMarkers(from: logs, startDay: day(0), endDay: day(10))
  check(markers.map(\.previousVersion) == ["iOS 18.5", "iOS 26.0"]
    && markers.map(\.osVersion) == ["iOS 18.6", "iOS 26.1"]
    && markers.allSatisfy { $0.deviceName == model }, "同機種の個体をまたぐ更新を作らない")
  let simultaneous = [first, second].map { key in
    Analytics.osUpdateMarkers(
      from: [(day(0), model, key, "iOS 18.5"), (day(1), model, key, "iOS 18.6")],
      startDay: day(0), endDay: day(2))[0]
  }
  check(simultaneous[0].id != simultaneous[1].id, "同一日時・同一機種でもマーカー ID を分ける")
  let measurements: [Analytics.CycleReading] = [
    (day(0), model, first, 10, 98), (day(1), model, first, 800, 79),
    (day(2), model, second, 10, 100), (day(3), model, second, 11, 99),
  ]
  let points = Analytics.cycleComparisonPoints(from: measurements)
  check(points.filter { $0.timelineKey == first }.map(\.cycleCount) == [10, 800]
    && points.filter { $0.timelineKey == second }.map(\.cycleCount) == [10, 11]
    && Set(points.map(\.id)).count == 4, "別個体の低値でリセットせず同一サイクルも残す")
  check(Analytics.cycleComparisonPoints(from: measurements, maxPointsPerDevice: 1).count == 2,
    "間引きの上限も個体ごとに適用する")
}

func checkUpdateSelection() {
  check(Analytics.normalizeOSVersion("Mac OS X 15.5 (24F74)") == "macOS 15.5", "旧名称の正規化")
  let restored: [Log] = [
    (day(0), "A", "iOS 26.0 (23A5260n)"), (day(1), "A", "iOS 18.5"),
    (day(2), "A", "iOS 18.6"),
  ]
  let update = Analytics.osUpdateMarkers(from: restored, startDay: day(0), endDay: day(5))
  check(update.count == 1 && update[0].previousVersion == "iOS 18.5"
    && update[0].osVersion == "iOS 18.6", "巻き戻し直後の小更新を拾う")
  for version in ["iOS 26", "iOS 26.0", "iOS 26.0.0"] {
    let major: [Log] = [(day(-1), "A", "iOS 18.5"), (day(1), "A", version)]
    check(versions(major + tablet) == [version], "メジャー更新の優先度を統一する")
    check(versions(major + [(day(-1), "B", "iPadOS 26.0"), (day(2), "A", "iOS 26.1")])
      == ["iOS 26.1"], "他機種の履歴があっても同機種内は最新優先")
  }
  let cluster: [Log] = [
    (day(0), "A", "iOS 18.5"), (day(0), "B", "iPadOS 26.1"),
    (day(1), "B", "iPadOS 26.2"), (day(4), "A", "iOS 26.0"),
    (day(7), "B", "iPadOS 26.3"),
  ]
  check(versions(cluster) == ["iPadOS 26.2", "iOS 26.0"], "優先版の選択でクラスタを連鎖させない")
}

checkBatteryHistory()
checkPhysicalDevices()
checkUpdateSelection()
print("PASS: 交換判定、個体別の履歴、巻き戻し、メジャー更新とバッジの優先順位")
