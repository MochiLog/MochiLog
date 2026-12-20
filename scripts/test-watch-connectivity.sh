#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
folder="$(mktemp -d "${TMPDIR:-/tmp}/mochilog-watch-sync.XXXXXX")"
trap 'rm -rf "$folder"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library -module-name WatchConnectivity \
  -emit-module -emit-module-path "$folder/WatchConnectivity.swiftmodule" -emit-object \
  Tests/WatchConnectivityStub.swift -o "$folder/WatchConnectivity.o"
common=(-swift-version 5 -default-isolation MainActor -parse-as-library \
  -enable-upcoming-feature MemberImportVisibility -enable-upcoming-feature NonisolatedNonsendingByDefault \
  -enable-upcoming-feature InferIsolatedConformances -I "$folder"
  "$folder/WatchConnectivity.o" Shared/WatchRecordSnapshot.swift Tests/WatchConnectivityTests.swift)
xcrun swiftc "${common[@]}" MochiLog/Models/WatchBatteryRecord.swift \
  MochiLog/Services/WatchConnectivityManager.swift -o "$folder/phone"
xcrun swiftc "${common[@]}" -D WATCH_RECEIVER "MochiLog Watch App/WatchBatteryRecord.swift" \
  "MochiLog Watch App/WatchConnectivityManager.swift" -o "$folder/watch"
"$folder/phone" "$folder" --unregistered
"$folder/phone" "$folder" --shrink
"$folder/phone" "$folder"
"$folder/watch" "$folder"
