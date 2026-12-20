#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

# 実装とテストを同じスクリプトにまとめ、アプリや端末なしで実行する。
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
check(Analytics.shortOSLabel(from: "macOS 26.5") == "macOS 26.5", "その他の接頭辞は保持")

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
check(updates.map(\.previousVersion) == ["iOS 17", "watchOS 10", "iOS 17", "iOS 26"], "直前の有効値")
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
TZ=Asia/Tokyo swift "$test_dir/main.swift"
