#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

test_dir="$(mktemp -d "${TMPDIR:-/tmp}/mochilog-widget.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT

# 実ユーザーのコンテナを参照せず、一時ディレクトリ内だけで検証する。
cat > "$test_dir/main.swift" <<'SWIFT'
import Foundation

typealias Snapshot = WidgetBatterySnapshot
func check(_ condition: @autoclosure () -> Bool, _ message: String, line: UInt = #line) {
  guard condition() else { fatalError("行 \(line) で失敗: \(message)") }
}

let defaultGroup = "group.net.ryuya-dev.MochiLog"
let expectedGroup = CommandLine.arguments[2]
check(Snapshot.appGroupIdentifier == expectedGroup && SharedLogInbox.groupIdentifier == expectedGroup,
  "本体・ウィジェット・共有受信箱が同じグループを参照")
check(AppGroupConfiguration.resolve(nil) == defaultGroup
  && AppGroupConfiguration.resolve("") == defaultGroup
  && AppGroupConfiguration.resolve("  ") == defaultGroup, "未設定時の既定値")
let canonicalName = "iPhone SE (第3世代)"
check(DeviceNameLocalizer.localizedName(for: canonicalName, language: "ja") == canonicalName,
  "日本語の正規名")
check(DeviceNameLocalizer.localizedName(for: canonicalName, language: "en") == "iPhone SE (3rd generation)"
  && DeviceNameLocalizer.localizedName(for: canonicalName, language: "fr") == "iPhone SE (3e génération)",
  "明示した表示言語で世代を翻訳")
check(DeviceNameLocalizer.localizedName(for: canonicalName, language: nil)
  == DeviceNameLocalizer.localizedName(for: canonicalName, language: L10n.language),
  "言語省略時は本体の設定を使用")
check(DeviceNameLocalizer.localizedName(for: "iPhone Air MagSafeバッテリー", language: "en")
  == "iPhone Air MagSafe Battery", "バッテリーの表示名")

let now = Date(timeIntervalSince1970: 1_780_000_000.125)
func entry(_ name: String, _ day: Int) -> Snapshot.Entry {
  (name, "Model\(day)", "OS \(day)", now.addingTimeInterval(Double(day) * 86400), day,
   1000, 1000 - day * 10, 700 + day * 5, 100 - Double(day), 70 + Double(day) / 2, 100 - day)
}

func build(_ records: [Snapshot.Entry], limit: Int = 14) -> Snapshot {
  Snapshot.build(
    from: records, analysisDataSource: "actual", accentColor: "blue", appLanguage: "ja",
    updatedAt: now, maxTrendPoints: limit)
}

func displayOS(_ os: String?, name: String = "iPhone", model: String? = nil) -> String? {
  var record = entry(name, 0)
  record.osVersion = os
  record.modelCode = model
  let device = build([record]).devices[0]
  check(device.osVersion == os, "保存する原文は変更しない")
  return device.displayOSVersion
}
let phoneOS = "iPhone OS 27.2.1 (24B156)"
check(displayOS(phoneOS, model: "iPhone16,1") == "iOS 27.2.1", "電話の実ログ")
check(displayOS(phoneOS, name: "端末", model: "iPad14,3") == "iPadOS 27.2.1", "型番から判定")
check(displayOS(phoneOS, name: "iPad Air") == "iPadOS 27.2.1", "端末名から判定")
check(displayOS("iPad OS 26.5 (23F77)") == "iPadOS 26.5", "タブレットの実ログ")
check(displayOS("Watch OS 26.6.1 (23U95)") == "watchOS 26.6.1", "時計の実ログ")
check(displayOS("iOS 18.5") == "iOS 18.5", "既存の表記を維持")
check(displayOS(" watchOS 11.5 (22T572) ") == "watchOS 11.5", "空白とビルド番号を除去")
check(displayOS(nil) == nil && displayOS(" (24B156)") == nil, "バージョンが欠損")
check(displayOS("iPhone OS ") == nil && displayOS("iPad OS  (24B156)") == nil
  && displayOS("Watch OS ") == nil, "番号のないシステム名は表示しない")

let records = [entry("B", 2), entry("C", 4), entry("C", 1), entry("A", 2),
               entry("C", 3), entry("C", 2)]
let snapshot = build(records, limit: 3)
check(snapshot.devices.map(\.id) == ["C", "A", "B"], "日付降順、同日なら名前順")
check(snapshot.updatedAt == now && snapshot.analysisDataSource == "actual"
  && snapshot.accentColor == "blue" && snapshot.appLanguage == "ja", "設定と更新日時")
let device = snapshot.devices[0]
check(device.modelCode == "Model4" && device.osVersion == "OS 4" && device.cycleCount == 4
  && device.settingsDisplayPercent == 96 && device.designCapacity == 1000, "最新記録")
check(device.displayedHealthPercent(for: "nominal") == 96
  && device.displayedHealthPercent(for: "actual") == 72, "最大容量の切り替え")
check(device.displayedCapacity(for: "nominal") == 960
  && device.displayedCapacity(for: "actual") == 720, "容量の切り替え")
check(device.previousDisplayedHealthPercent(for: "nominal") == 97
  && device.previousDisplayedHealthPercent(for: "actual") == 71.5, "前回値")
check(device.healthDeltaPercent(for: "nominal") == -1
  && device.healthDeltaPercent(for: "actual") == 0.5, "前回との差")
check(snapshot.devices[1].healthDeltaPercent(for: "actual") == nil, "初回の差分なし")
check(device.recentPoints(for: "nominal").map(\.healthPercent) == [98, 97, 96], "公称の推移")
check(device.recentPoints(for: "actual").map(\.healthPercent) == [71, 71.5, 72], "実測の推移")
for points in [device.recentNominalPoints, device.recentActualPoints] {
  check(points.map(\.logDate) == (2...4).map { entry("C", $0).logDate }, "最新3件を日付昇順に保持")
  check(points.map(\.cycleCount) == [2, 3, 4], "サイクル数の対応")
}
let longHistory = (0..<20).map { entry("A", $0) }
check(build(longHistory, limit: 50).devices[0].recentActualPoints.count == 14, "上限14件")
let noTrend = build(records, limit: -1).devices[0]
check(noTrend.recentNominalPoints.isEmpty && noTrend.previousNominalHealthPercent == 97,
  "推移なしでも前回値を保持")
check(build([]).devices.isEmpty, "全削除後の空のスナップショット")

// 日付が等しいとき、各優先項目が後続の項目より優先されることを確認する。
var fewerCycles = entry(canonicalName, 0)
var smallerNominal = fewerCycles
smallerNominal.cycleCount = 1
smallerNominal.nominalCapacity = 800
var smallerRaw = smallerNominal
smallerRaw.nominalCapacity = 900
smallerRaw.rawCapacity = 500
var winner = smallerRaw
winner.rawCapacity = 600
let ties = [fewerCycles, smallerNominal, smallerRaw, winner]
let ordered = build(ties)
check(ordered == build(ties.reversed()), "同日時の入力順に依存しない")
check(ordered.devices[0].id == canonicalName && ordered.devices[0].cycleCount == 1
  && ordered.devices[0].nominalCapacity == 900 && ordered.devices[0].rawCapacity == 600,
  "正規名の維持とサイクル数、公称容量、実測容量の降順")

winner.nominalHealthPercent = .nan
winner.actualHealthPercent = .infinity
smallerRaw.nominalHealthPercent = -.infinity
smallerRaw.actualHealthPercent = .nan
let sanitized = build([winner, smallerRaw, fewerCycles])
let clean = sanitized.devices[0]
check(clean.nominalHealthPercent == 0 && clean.actualHealthPercent == 0
  && clean.previousNominalHealthPercent == 0 && clean.previousActualHealthPercent == 0,
  "最新値と前回値の非有限値を除去")
check(clean.recentNominalPoints.map(\.healthPercent) == [100, 0, 0]
  && clean.recentActualPoints.map(\.healthPercent) == [70, 0, 0], "推移の非有限値を除去")
let encoded = try JSONEncoder().encode(sanitized)
let decoded = try JSONDecoder().decode(Snapshot.self, from: encoded)
check(decoded == sanitized, "非有限値を含む元データを保存可能")

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
final class TestFileManager: FileManager {
  var groupURL: URL?
  override func containerURL(forSecurityApplicationGroupIdentifier identifier: String) -> URL? {
    check(identifier == expectedGroup, "共有グループ識別子")
    return groupURL
  }
}
let manager = TestFileManager()
check(Snapshot.defaultDirectoryURL(fileManager: manager) ==
  manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first, "共有権限なしの保存先")
manager.groupURL = directory.deletingLastPathComponent().deletingLastPathComponent()
check(Snapshot.defaultDirectoryURL(fileManager: manager) == directory, "共有コンテナを優先")
let file = directory.appendingPathComponent(Snapshot.filename)
check(Snapshot.load(from: directory) == nil && Snapshot.load(from: nil) == nil, "保存前")
try Snapshot.save(snapshot, to: directory)
check(Snapshot.load(from: directory) == snapshot, "保存と読み込み")
var json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
for version in [0, Snapshot.currentSchemaVersion + 1] {
  json["schemaVersion"] = version
  try JSONSerialization.data(withJSONObject: json).write(to: file)
  check(Snapshot.load(from: directory) == nil, "未対応スキーマ")
}
try Data("{".utf8).write(to: file)
check(Snapshot.load(from: directory) == nil, "破損したファイル")
let custom = Snapshot.makeSample(now: now, appLanguage: "ko", accentColor: "purple")
check(custom.appLanguage == "ko" && custom.accentColor == "purple", "ギャラリーの表示設定")
let sample = Snapshot.makeSample(now: now)
check(sample.appLanguage == "system" && sample.accentColor == "green", "サンプルの既定値")
check(sample.updatedAt == now && sample.devices.map(\.deviceName) ==
  ["iPhone 15 Pro", "iPhone 14", "Apple Watch Series 9"], "サンプル端末")
for device in sample.devices {
  for source in ["nominal", "actual"] {
    let points = device.recentPoints(for: source)
    check(points.count == 14 && points.last?.logDate == device.logDate
      && points.last?.healthPercent == device.displayedHealthPercent(for: source)
      && points.dropLast().last?.healthPercent == device.previousDisplayedHealthPercent(for: source),
      "サンプルの最新値と前回値")
  }
}
try Snapshot.save(sample, to: directory)
check(Snapshot.load(from: directory) == sample, "破損後の再保存")
print("PASS: ウィジェットの集計、保存、読み込み、言語、サンプル、共有グループ \(expectedGroup)")
SWIFT

# 一時バンドルで再署名後の設定も実際に Bundle.main から読み込む。
contents="$test_dir/WidgetTest.app/Contents"
mkdir -p "$contents/MacOS"
plist="$contents/Info.plist"
binary="$contents/MacOS/WidgetTest"
plutil -create xml1 "$plist"
plutil -insert CFBundleExecutable -string WidgetTest "$plist"
xcrun swiftc -warnings-as-errors Shared/AppGroupConfiguration.swift Shared/LanguageResolution.swift \
  Shared/DeviceNameLocalizer.swift Shared/WidgetBatterySnapshot.swift Shared/SharedLogInbox.swift \
  "$test_dir/main.swift" -o "$binary"
"$binary" "$test_dir/default/Library/Application Support" "group.net.ryuya-dev.MochiLog"
plutil -insert MochiLogAppGroupIdentifier -string group.example.resigned "$plist"
"$binary" "$test_dir/resigned/Library/Application Support" "group.example.resigned"
plutil -insert ALTAppGroups -json '["group.example.alt"]' "$plist"
"$binary" "$test_dir/alt/Library/Application Support" "group.example.alt"

xcrun swiftc -warnings-as-errors -parse-as-library Shared/AppGroupConfiguration.swift \
  Shared/LanguageResolution.swift Shared/DeviceNameLocalizer.swift \
  MochiLog/Services/WidgetSnapshotWriteQueue.swift Tests/WidgetSnapshotTests.swift \
  -o "$test_dir/widget-tests"
"$test_dir/widget-tests"
