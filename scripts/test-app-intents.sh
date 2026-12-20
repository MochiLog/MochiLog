#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

test_dir="$(mktemp -d "${TMPDIR:-/tmp}/mochilog-intents.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT

# コンパイルした翻訳を一時バンドルに入れ、言語ごとに独立したプロセスで検証する。
contents="$test_dir/IntentTests.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
xcrun xcstringstool compile MochiLog/Resources/strings/Localizable.xcstrings \
  --output-directory "$contents/Resources"
xcrun swiftc -parse-as-library -swift-version 5 -warnings-as-errors \
  -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility \
  -enable-upcoming-feature NonisolatedNonsendingByDefault \
  -enable-upcoming-feature InferIsolatedConformances \
  Shared/{AppGroupConfiguration,LanguageResolution,Localization,DeviceNameLocalizer,WidgetBatterySnapshot}.swift \
  MochiLog/Intents/MochiLogShortcuts.swift Tests/AppIntentTests.swift \
  -o "$contents/MacOS/IntentTests"
for language in en ja de es fr ko pt-BR th tr vi zh-Hans zh-Hant; do
  "$contents/MacOS/IntentTests" "$test_dir/$language" -appLanguage "$language"
done
