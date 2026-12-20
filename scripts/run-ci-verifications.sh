#!/usr/bin/env bash
# CI 事前検証スイートを全件並列実行する（テスト削減なしで待ち時間を短縮する）
set -euo pipefail

cd "$(dirname "$0")/.."

LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mochilog-ci-verify.XXXXXX")"
trap 'rm -rf "$LOG_DIR"' EXIT

declare -a NAMES=()
declare -a PIDS=()

run_group() {
  local name="$1"
  shift
  local logfile="$LOG_DIR/${#NAMES[@]}.log"
  NAMES+=("$name")
  (
    set -euo pipefail
    "$@"
  ) >"$logfile" 2>&1 &
  PIDS+=("$!")
}

# ios.yml の全検証項目を漏れなく並列投入する
run_group "audit-localizations" python3 scripts/audit-localizations.py
if [[ -f scripts/test-app-intents.sh ]]; then
  run_group "app-intents" bash scripts/test-app-intents.sh
fi
run_group "app-distribution" bash scripts/test-app-distribution.sh
run_group "cloud-sharing-and-identity" bash -c '
  set -euo pipefail
  bash scripts/test-cloud-sharing.sh
  bash scripts/test-log-source-identity-store.sh
'
run_group "selected-record-deletion" bash scripts/test-selected-record-deletion.sh
run_group "store-upgrade" bash scripts/test-store-upgrade.sh
run_group "batch-log-parser" bash -c '
  set -euo pipefail
  bash scripts/test-batch-log-parser.sh
  bash scripts/test-shared-import.sh
'
run_group "watch-sync" bash -c '
  set -euo pipefail
  bash scripts/test-watch-records.sh
  bash scripts/test-watch-connectivity.sh
'
run_group "raw-log-archive" bash scripts/test-raw-log-archive.sh
run_group "device-catalog-and-share-extension" bash -c '
  set -euo pipefail
  bash scripts/test-device-library.sh
  bash scripts/test-device-profiles.sh
  bash scripts/test-device-catalog.sh
  bash scripts/device-catalog.sh verify device-catalog/catalog.signed.json device-catalog/catalog.json
  python3 scripts/check-share-extension.py
'
run_group "diagnostic-archive-chunks" bash scripts/test-diagnostic-archive-chunks.sh
run_group "diagnostic-log-viewer" bash scripts/test-diagnostic-log-viewer.sh
run_group "local-pairing" bash scripts/test-local-pairing.sh
run_group "live-battery-comparison" bash scripts/test-live-battery-comparison.sh
run_group "chart-analytics-enhancements" bash scripts/test-chart-analytics-enhancements.sh
run_group "widget-snapshot" bash scripts/test-widget-snapshot.sh
run_group "pairing-support" bash scripts/test-pairing-support.sh

FAILED=0
for i in "${!PIDS[@]}"; do
  name="${NAMES[$i]}"
  pid="${PIDS[$i]}"
  logfile="$LOG_DIR/$i.log"
  if wait "$pid"; then
    echo "=== PASS: $name ==="
    cat "$logfile"
  else
    echo "=== FAIL: $name ===" >&2
    cat "$logfile" >&2
    FAILED=1
  fi
done

if [[ "$FAILED" -ne 0 ]]; then
  echo "ERROR: One or more CI verification groups failed." >&2
  exit 1
fi
echo "ALL ${#NAMES[@]} CI VERIFICATION GROUPS PASSED."
