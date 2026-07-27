#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
boot_home=""
cleanup_persist_qa() {
  if [[ -n "$boot_home" && -d "$boot_home" ]]; then
    rm -rf "$boot_home"
  fi
}
trap cleanup_persist_qa EXIT

TSURI_TITLE_VISUAL_QA_PERSIST=1 TSURI_TITLE_QA_KEEP_OUTPUT=0 "$ROOT/tools/title_visual_qa.sh" "$@"
boot_home="$(mktemp -d /tmp/tsuri_title_exterior_boot_captureXXXXXX)"
TSURI_BOOT_CAPTURE_HOME="$boot_home" "$ROOT/tools/title_exterior_boot_capture.sh"
python3 "$ROOT/tools/build_title_exterior_product_evidence.py" "$ROOT/docs/qa/evidence/title"
