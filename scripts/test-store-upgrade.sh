#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
folder="$(mktemp -d "${TMPDIR:-/tmp}/mochilog-upgrade.XXXXXX")"
trap 'rm -rf "$folder"' EXIT
# 実際のストアと競合解決を macOS 上で実行し、テスト専用の保存先だけを使う。
xcrun swiftc -j 2 -swift-version 5 -default-isolation MainActor -parse-as-library \
  -enable-upcoming-feature MemberImportVisibility -enable-upcoming-feature NonisolatedNonsendingByDefault \
  -enable-upcoming-feature InferIsolatedConformances -module-name MochiLog \
  MochiLog/Models/{BatteryRecord,DeviceProfile,WatchBatteryRecord}.swift \
  MochiLog/Services/{DataStore,SwiftDataStore,CoreDataStore,ICloudSyncManager,CloudKitErrorInspector}.swift \
  MochiLog/Services/{LogSourceIdentity,CloudSharedLogToken,LogParser,LogDateParser}.swift \
  Tests/StoreUpgradeTests.swift -o "$folder/tests"
"$folder/tests" "$folder"
