#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
folder="$(mktemp -d "${TMPDIR:-/tmp}/mochilog-raw-archive.XXXXXX")"
trap 'rm -rf "$folder"' EXIT
module_dir="${MOCHILOG_ZIP_TEST_MODULE:-$folder/zip-module}"
if [[ ! -f "$module_dir/libZIPFoundation.dylib" ]]; then
  for checkout in "$HOME"/Library/Developer/Xcode/DerivedData/MochiLog-*/SourcePackages/checkouts/ZIPFoundation; do
    if [[ "$(git -C "$checkout" rev-parse HEAD 2>/dev/null || true)" == e7048f0569f0ba37df26f8357f560b9d25e9a284 ]]; then
      export MOCHILOG_ZIPFOUNDATION_SOURCE="${MOCHILOG_ZIPFOUNDATION_SOURCE:-$checkout}"
      break
    fi
  done
  bash scripts/prepare-zip-test-module.sh "$module_dir"
fi
xcrun swiftc -I "$module_dir" -L "$module_dir" -lZIPFoundation -D RAW_LOG_ARCHIVE_TEST \
  -warnings-as-errors -parse-as-library MochiLog/Services/RawLogArchiveStore.swift \
  Shared/AppGroupConfiguration.swift Shared/SharedLogInbox.swift \
  MochiLog/Services/SharedImportQueue.swift \
  MochiLog/Models/BatteryRecord.swift MochiLog/Services/LogDateParser.swift \
  MochiLog/Services/LogParser.swift MochiLog/Services/LogReimportRepair.swift \
  MochiLog/Services/RawLogArchiveReanalyzer.swift MochiLog/Services/ExactDuplicateRecords.swift \
  MochiLog/Services/SelectedRecordDeletion.swift Tests/RecordTestAdapters.swift \
  Tests/RawLogArchiveTests.swift -o "$folder/tests"
"$folder/tests" "$folder/fixture"
