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

ruby -ryaml - "$folder" <<'RUBY'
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
signed = jobs.fetch("build-signed").fetch("steps")
[signed, unsigned].each do |steps|
  resolver = steps.find { |step| step["name"] == "Resolve version and build number" }
  abort "Missing shared version resolver" unless resolver &&
    resolver.dig("env", "BUILD_NUMBER") == '${{ inputs.build_number }}' &&
    resolver["run"] == 'bash scripts/resolve-ios-version.sh >> "$GITHUB_ENV"'
  steps.each do |step|
    next unless step["run"]
    abort "Shell syntax: #{step["name"]}" unless system("bash", "-n", "-c", step["run"])
  end
end
abort "Signed build number" unless signed.any? { |step| step["run"].to_s.include?('BUILD_NUMBER="$RESOLVED_BUILD_NUMBER" fastlane build_appstore') }
abort "Unsigned build number" unless archive.include?('CURRENT_PROJECT_VERSION="$RESOLVED_BUILD_NUMBER"')
by_name = unsigned.to_h { |step| [step.fetch("name"), step] }
artifact = by_name.fetch("Upload Unsigned IPA Artifact").fetch("with")
prefix = 'build/MochiLog-${{ env.MARKETING_VERSION }}-unsigned'
abort "Incomplete unsigned artifact" unless artifact.fetch("name") == "MochiLog-Unsigned" &&
  artifact.fetch("path").lines.map(&:strip).sort == ["#{prefix}.ipa", "#{prefix}-standalone.ipa", "build/SHA256SUMS.txt"].sort
publish = by_name.fetch("Publish unsigned IPA to GitHub Releases").fetch("run")
%w[create upload].each do |action|
  abort "Missing release assets" unless publish.include?('gh release ' + action + ' "$tag" "$ipa" "$standalone" SHA256SUMS.txt')
end
abort "Missing release notes" unless publish.scan("MochiLog-*-unsigned-standalone.ipa").size == 3 &&
  publish.scan("MochiLog-*-unsigned.ipa").size == 3 && publish.include?("done < SHA256SUMS.txt")
File.write(File.join(ARGV.first, "verify.sh"), by_name.fetch("Verify unencrypted executable").fetch("run"))
File.write(File.join(ARGV.first, "package.sh"), by_name.fetch("Create Unsigned IPA").fetch("run"))
RUBY

# プロジェクト既定値と手動指定の両方を、実際の解決スクリプトで検証する。
resolved="$(BUILD_NUMBER='' bash scripts/resolve-ios-version.sh)"
resolver="$PWD/scripts/resolve-ios-version.sh"
test "$(cd "$folder" && BUILD_NUMBER='' bash "$resolver")" = "$resolved"
export MARKETING_VERSION="$(echo "$resolved" | sed -n 's/^MARKETING_VERSION=//p')"
export RESOLVED_BUILD_NUMBER="$(echo "$resolved" | sed -n 's/^RESOLVED_BUILD_NUMBER=//p')"
test -n "$MARKETING_VERSION" && test -n "$RESOLVED_BUILD_NUMBER"
grep -Fq "CURRENT_PROJECT_VERSION = $RESOLVED_BUILD_NUMBER;" MochiLog.xcodeproj/project.pbxproj
test "$(BUILD_NUMBER=12345 bash scripts/resolve-ios-version.sh | tail -1)" = RESOLVED_BUILD_NUMBER=12345
if BUILD_NUMBER=invalid bash scripts/resolve-ios-version.sh 2>/dev/null; then exit 1; fi

# 一時アーカイブと模擬ロードコマンドで、ワークフローの検証・梱包処理をそのまま実行する。
cd "$folder"
export PATH="$folder:$PATH"
cat > otool <<'SH'
#!/bin/bash
set -eu
test "$1" = -arch && test "$2" = all && test "$3" = -l
cat "$4"
SH
chmod +x otool
app=build/MochiLog.xcarchive/Products/Applications/MochiLog.app
executables=(MochiLog PlugIns/MochiLogWidget.appex/MochiLogWidget
  PlugIns/MochiLogShareExtension.appex/MochiLogShareExtension
  "Watch/MochiLog Watch App.app/MochiLog Watch App")
for executable in "${executables[@]}"; do
  binary="$app/$executable"
  bundle="${binary%/*}"
  mkdir -p "$bundle/_CodeSignature"
  printf 'cmd LC_ENCRYPTION_INFO_64\ncryptid 0\n' > "$binary"
  plutil -create xml1 "$bundle/Info.plist"
  plutil -insert CFBundleExecutable -string "${binary##*/}" "$bundle/Info.plist"
  plutil -insert CFBundleShortVersionString -string "$MARKETING_VERSION" "$bundle/Info.plist"
  plutil -insert CFBundleVersion -string "$RESOLVED_BUILD_NUMBER" "$bundle/Info.plist"
done
bash verify.sh
for executable in "${executables[@]}"; do
  binary="$app/$executable"
  plist="${binary%/*}/Info.plist"
  for invalid in 'cryptid 1' 'missing'; do
    printf 'cmd LC_ENCRYPTION_INFO_64\n%s\n' "$invalid" > "$binary"
    if bash verify.sh >/dev/null 2>&1; then exit 1; fi
  done
  printf 'cmd LC_ENCRYPTION_INFO\ncryptid 0\n' > "$binary"
  for key in CFBundleShortVersionString CFBundleVersion; do
    original="$(plutil -extract "$key" raw "$plist")"
    plutil -replace "$key" -string wrong "$plist"
    if bash verify.sh >/dev/null 2>&1; then exit 1; fi
    plutil -replace "$key" -string "$original" "$plist"
  done
done
bash verify.sh
mkdir -p "$app/Frameworks/Test.framework/_CodeSignature"
bash package.sh
cd build
ipa="MochiLog-${MARKETING_VERSION}-unsigned.ipa"
standalone="MochiLog-${MARKETING_VERSION}-unsigned-standalone.ipa"
shasum -a 256 -c SHA256SUMS.txt
shasum -a 256 "$ipa" "$standalone" | diff - SHA256SUMS.txt
unzip -Z1 "$ipa" > full.txt
unzip -Z1 "$standalone" > standalone.txt
if grep -E '(^|/)_CodeSignature(/|$)' full.txt; then exit 1; fi
for executable in "${executables[@]}"; do
  grep -Fxq "Payload/MochiLog.app/$executable" full.txt
done
grep -Fxq "Payload/MochiLog.app/MochiLog" standalone.txt
if grep -E '(^|/)(PlugIns|Watch|_CodeSignature)(/|$)' standalone.txt; then exit 1; fi
echo "PASS: 4 executables, version checks, both IPA layouts and checksums"
