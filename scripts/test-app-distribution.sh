#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
folder="$(mktemp -d "${TMPDIR:-/tmp}/mochilog-distribution.XXXXXX")"
trap 'rm -rf "$folder"' EXIT

cat > "$folder/main.swift" <<'SWIFT'
import Foundation

typealias Channel = AppDistribution.Channel
let officialID = "net.ryuya-dev.MochiLog"
precondition(AppDistribution.officialBundleIdentifier == officialID)
let identifiers: [String?] = [officialID, "net.example.MochiLog", nil, ""]
let overrides: [String?] = [nil, "official", "sideload", "unknown"]
var count = 0
for id in identifiers {
  for unsigned in [false, true] {
    for simulator in [false, true] {
      for override in overrides {
        let expected: Channel
        switch (simulator, override) {
        case (true, "official"): expected = .official
        case (true, "sideload"): expected = .sideload
        case (true, _): expected = unsigned ? .sideload : .official
        case (false, _): expected = !unsigned && id == officialID ? .official : .sideload
        }
        let actual = AppDistribution.resolve(
          isUnsignedBuild: unsigned, bundleIdentifier: id, isSimulator: simulator,
          testOverride: override)
        precondition(actual == expected,
          "id=\(String(describing: id)), unsigned=\(unsigned), simulator=\(simulator), override=\(String(describing: override))")
        count += 1
      }
    }
  }
}

// 公式 ID の macOS テストバンドルでコンパイル条件と実行時プロパティも検証する。
precondition(Bundle.main.bundleIdentifier == officialID)
#if MOCHILOG_UNSIGNED_BUILD
  let expected: Channel = .sideload
#else
  let expected: Channel = .official
#endif
precondition(AppDistribution.channel == expected)
precondition(AppDistribution.isSideloaded == (expected == .sideload))
precondition(AppDistribution.supportsICloudSync == (expected == .official))
precondition(AppDistribution.supportsInAppPurchases == (expected == .official))
precondition(AppDistribution.supportReportValue == (expected == .official ? "official" : "unsigned-sideload"))
print("PASS: \(count) distribution cases and \(expected) runtime policy")
SWIFT

contents="$folder/Distribution.app/Contents"
mkdir -p "$contents/MacOS"
plutil -create xml1 "$contents/Info.plist"
plutil -insert CFBundleIdentifier -string net.ryuya-dev.MochiLog "$contents/Info.plist"
plutil -insert CFBundleExecutable -string Distribution "$contents/Info.plist"
binary="$contents/MacOS/Distribution"
sources=(MochiLog/Services/AppDistribution.swift "$folder/main.swift")
swiftc -warnings-as-errors -D DEBUG "${sources[@]}" -o "$binary"
MOCHI_TEST_DISTRIBUTION=sideload "$binary"
swiftc -warnings-as-errors -D MOCHILOG_UNSIGNED_BUILD "${sources[@]}" -o "$binary"
MOCHI_TEST_DISTRIBUTION=official "$binary"

ruby -ryaml <<'RUBY'
workflow = YAML.load_file(".github/workflows/ios.yml")
jobs = workflow.fetch("jobs")
unsigned = jobs.fetch("build-unsigned").fetch("steps")
archive = unsigned.map { |step| step["run"] }.compact.find { |run| run.include?("xcodebuild archive") }
flag = "SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) MOCHILOG_UNSIGNED_BUILD'"
abort "Missing unsigned archive flag" unless archive && archive.include?(flag)
abort "Unsigned flag in signed job" if jobs.fetch("build-signed").to_s.include?("MOCHILOG_UNSIGNED_BUILD")
inputs = (workflow["on"] || workflow[true]).fetch("workflow_dispatch").fetch("inputs")
abort "Publishing must be opt-in" unless inputs.fetch("publish_github_release").fetch("default") == false
abort "Prerelease must be default" unless inputs.fetch("github_release_prerelease").fetch("default") == true
puts "PASS: ios.yml syntax, unsigned-only flag and release defaults"
RUBY
