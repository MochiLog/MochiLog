#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

# 実装とテストを結合し、アプリや端末なしで実行する。
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/mochilog-chart.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
cat MochiLog/Utilities/ChartAnalyticsEnhancements.swift > "$test_dir/main.swift"
cat >> "$test_dir/main.swift" <<'SWIFT'

typealias Analytics = ChartAnalyticsEnhancements
func check(_ condition: @autoclosure () -> Bool, _ message: String, line: UInt = #line) {
  guard condition() else { fatalError("行 \(line) で失敗: \(message)") }
}

check(HealthChartXAxisMode.allCases == [.date, .cycles], "横軸の順序")
check(Analytics.normalizeOSVersion(nil) == nil, "欠損")
check(Analytics.normalizeOSVersion("") == nil, "空文字")
check(Analytics.normalizeOSVersion(" \t\n ") == nil, "空白のみ")
check(Analytics.normalizeOSVersion(" (24C50)") == nil, "ビルド番号のみ")
check(Analytics.normalizeOSVersion(" iOS 27.2 (24C50)\n") == "iOS 27.2", "ビルド番号")
check(Analytics.normalizeOSVersion("\niPadOS 27.2  ") == "iPadOS 27.2", "前後の空白")
check(Analytics.shortOSLabel(from: "iOS 27.2") == "27.2", "電話の短縮表示")
check(Analytics.shortOSLabel(from: "iPadOS 27.2") == "27.2", "タブレットの短縮表示")
check(Analytics.shortOSLabel(from: "watchOS 11.2") == "w11.2", "時計の短縮表示")
check(Analytics.shortOSLabel(from: "iPhOnE oS 26.4.2") == "26.4.2", "電話の大文字小文字")
check(Analytics.shortOSLabel(from: "WATCH OS 26.6.1") == "w26.6.1", "時計の大文字小文字")
check(Analytics.shortOSLabel(from: "IPAD OS 26.5") == "26.5", "タブレットの大文字小文字")
check(Analytics.shortOSLabel(from: "macOS 26.5") == "m26.5", "マックの短縮表示")
check(Analytics.shortOSLabel(from: "visionOS 26.4") == "v26.4", "ビジョンの短縮表示")
check(Analytics.shortOSLabel(from: "OtherOS 26.5") == "OtherOS 26.5", "その他の接頭辞は保持")
for (alias, canonical) in [
  ("iPhone OS", "iOS"), ("iPad OS", "iPadOS"), ("Watch OS", "watchOS"),
  ("Mac OS", "macOS"), ("Vision OS", "visionOS"),
] {
  for prefix in [alias.uppercased(), canonical.lowercased()] {
    check(Analytics.normalizeOSVersion(" \(prefix)  26.4.2 (23E261)") == "\(canonical) 26.4.2",
      "接頭辞の統一")
  }
}

let origin = Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 1))!
func day(_ offset: Int) -> Date { origin.addingTimeInterval(Double(offset) * 86400) }
typealias Log = (date: Date, deviceName: String, osVersion: String?)
let ipsHistory: [Log] = [
  (day(-1), "iPhone", "iPhone OS 26.4.1"), (day(-1), "Watch", "Watch OS 26.6"),
  (day(-1), "iPad", "iPad OS 26.4"),
  (day(0), "iPhone", "iPhone OS 26.4.2 (23E261)"),
  (day(5), "iPhone", "iPhone OS 26.4.2 (23E262)"),
  (day(10), "Watch", "Watch OS 26.6.1 (23U95)"),
  (day(15), "iPad", "iPad OS 26.5 (23F77)"),
]
let ipsUpdates = Analytics.osUpdateMarkers(from: ipsHistory, startDay: day(0), endDay: day(19))
check(ipsUpdates.map(\.shortLabel) == ["26.4.2", "w26.6.1", "26.5"], "実ログの短縮表示")
check(ipsUpdates.map(\.date) == [0, 10, 15].map(day), "ビルド番号だけの変更は除外")
let aliases: [Log] = [
  (day(0), "A", "iPhone OS 26.4.2 (23E261)"), (day(1), "A", "iOS 26.4.2"),
]
check(Analytics.osUpdateMarkers(from: aliases, startDay: day(0), endDay: day(2)).isEmpty,
  "表記揺れは更新ではない")

let tied: [Log] = [
  (day(-1), "A", "iOS 26.1"), (day(-1), "B", "iPadOS 26.1"),
  (day(0), "A", "iOS 26.10"), (day(0), "B", "iPadOS 26.2"),
  (day(0), "A", "iPhone OS 26.9"), (day(5), "A", "iOS 26.11"),
]
let tiedUpdates = Analytics.osUpdateMarkers(from: tied, startDay: day(0), endDay: day(6))
check(tiedUpdates == Analytics.osUpdateMarkers(from: tied.reversed(), startDay: day(0), endDay: day(6))
  && tiedUpdates.count == 2 && tiedUpdates.last?.previousVersion == "iOS 26.10",
  "同時刻でも端末・版の順序を固定し、数値順で最新版を採用")

let phone: [Log] = [
  (day(-1), "A", "iOS 18.6"), (day(1), "A", "iPhone OS 26.0 (23A1)"),
]
let tablet: [Log] = [(day(-1), "B", "iPadOS 26.0"), (day(2), "B", "iPadOS 26.1")]
let watch: [Log] = [(day(-1), "Watch", "watchOS 11"), (day(3), "Watch", "watchOS 26.0")]
func versions(_ logs: [Log]) -> [String] {
  Analytics.osUpdateMarkers(from: logs, startDay: day(0), endDay: day(29)).map(\.osVersion)
}
check(versions(phone + tablet + watch) == ["iOS 26.0"], "近接するメジャー更新を優先")
check(versions(tablet + watch) == ["iPadOS 26.1"], "時計よりタブレットを優先")
check(versions(phone + [watch[0], (day(1).addingTimeInterval(3600), "Watch", "Watch OS 26.0")])
  == ["iOS 26.0"], "同日の時計更新で電話のメジャー更新を失わない")
check(versions(phone + [(day(2), "A", "iOS 26.1")]) == ["iOS 26.1"], "単一端末は最新優先")
check(Analytics.osUpdateMarkers(from: phone + watch, startDay: day(0), endDay: day(4),
  badgesOverlap: { _, _ in true }).map(\.osVersion) == ["iOS 26.0"], "狭幅でも優先順位を維持")

let rollback: Log = (day(6), "A", "iOS 18.6")
check(versions(phone + [rollback, (day(12), "A", "iOS 26.0")]) == ["iOS 26.0"],
  "単発の旧版からの復帰は重複表示しない")
check(versions(phone + [rollback, (day(7), "A", "iOS 18.6"), (day(12), "A", "iOS 26.0")])
  == ["iOS 26.0", "iOS 26.0"], "旧版が続いた後の再更新を表示")
check(versions(phone + [rollback, (day(12), "A", "iOS 26.0 (23A9)")])
  == ["iOS 26.0", "iOS 26.0"], "ベータから旧版を経て別ビルドで再更新")
check(versions([phone[0], (day(1), "A", "iOS 26.0 beta"), rollback, (day(12), "A", "iOS 26.0")])
  == ["iOS 26.0 beta", "iOS 26.0"], "ベータ表記がある場合の正式版への再更新")

let history: [Log] = [
  (day(100), "A", "iOS 28"), (day(0), "A", "iOS 18.0 (1)"),
  (day(-20), "A", "iOS 16"), (day(-10), "A", "iOS 17 (1)"),
  (day(4), "B", "watchOS 10"), (day(10), "A", nil),
  (day(16), "A", "iOS 18.0 (2)"), (day(25), "B", "watchOS 11.2"),
  (day(40), "A", "iOS 17"), (day(50), "A", "iOS 26"),
  (day(70), "A", " "), (day(100).addingTimeInterval(-1), "A", "iOS 27"),
]
let updates = Analytics.osUpdateMarkers(from: history, startDay: day(0), endDay: day(99))
check(updates.map(\.shortLabel) == ["18.0", "w11.2", "26", "27"], "初回、重複、期間、昇順")
check(updates.map(\.deviceName) == ["A", "B", "A", "A"], "端末別の検出")
check(updates.map(\.previousVersion) == ["iOS 17", "watchOS 10", "iOS 18.0", "iOS 26"],
  "単発の古い記録で直前の有効値を汚染しない")
let confirmed = Analytics.osUpdateMarkers(
  from: history + [(day(41), "A", "iOS 17")], startDay: day(0), endDay: day(99))
check(confirmed.map(\.previousVersion) == ["iOS 17", "watchOS 10", "iOS 17", "iOS 26"],
  "旧版への復帰が確認できた場合の直前の有効値")
check(Set(updates.map(\.id)).count == updates.count, "識別子の一意性")
check(Analytics.osUpdateMarkers(from: history, startDay: day(99), endDay: day(99))
  .map(\.osVersion) == ["iOS 27"], "終了日の深夜まで含める")
let dense: [Log] = [
  (day(-1), "A", "1"), (day(-1), "B", "1"), (day(1), "A", "2"),
  (day(20), "A", "3"), (day(22), "A", "4"), (day(34), "B", "2"),
  (day(47), "A", "5"), (day(60), "A", "6"), (day(70), "B", "3"),
  (day(90), "A", "7"),
]
func markerDays(_ limit: Int) -> [Date] {
  Analytics.osUpdateMarkers(from: dense, startDay: day(0), endDay: day(99), maxMarkers: limit)
    .map(\.date)
}
check(markerDays(10) == [1, 22, 34, 47, 70, 90].map(day), "端末内と端末間の近接除外と12%の境界")
check(markerDays(3) == [47, 70, 90].map(day), "最新優先の上限")
check(markerDays(0).isEmpty, "上限ゼロ")

typealias Reading = (date: Date, deviceName: String, cycleCount: Int, healthPercent: Double)
let readings: [Reading] = [
  (day(4), "A", 20, 92), (day(3), "A", 20, 94), (day(1), "A", 0, 100),
  (day(2), "A", 10, 99), (day(5), "A", -1, 50), (day(6), "B", 20, 85),
  (day(7), "A", 20, .nan), (day(8), "A", 30, .infinity),
]
let points = Analytics.cycleComparisonPoints(from: readings)
check(points.map(\.cycleCount) == [0, 10, 20, 20], "欠損と異常値の除外、昇順")
check(points.map(\.healthPercent) == [100, 99, 92, 85], "端末ごとに最新の有効値を採用")
check(points[2].logDate == day(4) && points[3].deviceName == "B", "日付と端末")
check(Set(points.map(\.id)).count == points.count, "点の識別子の一意性")
let replacement: [Reading] = [
  (day(0), "A", 10, 98), (day(1), "A", 799, 77), (day(2), "A", 800, 76),
  (day(3), "A", 10, 100), (day(4), "A", 11, 99),
  (day(4).addingTimeInterval(60), "A", 11, 98),
  (day(4).addingTimeInterval(60), "A", 11, 97), (day(5), "B", 810, 80),
]
let replaced = Analytics.cycleComparisonPoints(from: replacement)
check(replaced.map(\.cycleCount) == [10, 11, 810] && replaced.map(\.healthPercent) == [100, 98, 80],
  "交換後の電池だけを採用し、別端末のデータは維持")
check(replaced[1].logDate == day(4).addingTimeInterval(60)
  && replaced == Analytics.cycleComparisonPoints(from: replacement.reversed()),
  "同日同サイクルは最新時刻を優先し、同時刻も決定論的に選択")
func cycles(_ counts: [Int]) -> [Int] {
  Analytics.cycleComparisonPoints(from: counts.enumerated().map { (day($0.offset), "A", $0.element, 90) })
    .map(\.cycleCount)
}
check(cycles([790, 800, 10, 801]) == [790, 800, 801], "一時的な低下は交換扱いしない")
check(cycles([790, 800, 10, 799]) == [790, 799, 800], "元の値の近くまで戻れば交換扱いしない")
check(cycles([790, 800, 10]) == [790, 800], "末尾の単発の急落は次の測定まで保留")
check(cycles([50, 31, 32]) == [31, 32, 50], "二十未満の低下")
check(cycles([100, 70, 71]) == [70, 71], "三割低下の境界")
check(cycles([100, 71, 72]) == [71, 72, 100], "三割未満の低下")
check(cycles([49, 10, 11]) == [10, 11, 49], "最大値が五十未満")
check(cycles([800, 10, 11, 100, 1, 2]) == [1, 2], "複数回の交換でも最新世代を採用")
let many: [Reading] = (0...200).reversed().map { (day($0), "A", $0 * 10, 90) }
let sampled = Analytics.cycleComparisonPoints(from: many + [(day(1), "B", 1, 99)], maxPointsPerDevice: 5)
check(sampled.map(\.cycleCount) == [0, 500, 1000, 1500, 2000, 1], "端末ごとの均等間引きと両端保持")
check(Analytics.cycleComparisonPoints(from: many).count == 120, "既定の上限")
check(Analytics.cycleComparisonPoints(from: many, maxPointsPerDevice: 1).first?.cycleCount == 2000,
  "一点だけなら末尾")
check(Analytics.cycleComparisonPoints(from: many, maxPointsPerDevice: 0).isEmpty, "上限ゼロ")
check(Analytics.cycleXDomain(for: []) == 0...50, "空の横軸")
check(Analytics.cycleXDomain(for: points) == 0...50, "小さい横軸")
let domain = Analytics.cycleXDomain(for: sampled)
check(domain.lowerBound == 0 && domain.upperBound > 2000 && domain.upperBound <= 2200, "大きい横軸の余白")
print("グラフの分析ロジックのテストにすべて合格しました。")
SWIFT
cat Tests/ChartAnalyticsEnhancementsTests.swift >> "$test_dir/main.swift"
TZ=Asia/Tokyo swift "$test_dir/main.swift"
bash scripts/test-charts.sh
