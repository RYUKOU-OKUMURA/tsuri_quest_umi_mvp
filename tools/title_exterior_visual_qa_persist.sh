#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
boot_home=""
boot_output=""
boot_log=""
cleanup_persist_qa() {
  if [[ -n "$boot_home" && -d "$boot_home" ]]; then
    rm -rf "$boot_home"
  fi
  if [[ -n "$boot_output" && -e "$boot_output" ]]; then
    unlink "$boot_output"
  fi
  if [[ -n "$boot_log" && -e "$boot_log" ]]; then
    unlink "$boot_log"
  fi
}
trap cleanup_persist_qa EXIT

TSURI_TITLE_VISUAL_QA_PERSIST=1 TSURI_TITLE_QA_KEEP_OUTPUT=0 "$ROOT/tools/title_visual_qa.sh" "$@"
boot_home="$(mktemp -d /tmp/tsuri_title_exterior_boot_captureXXXXXX)"
boot_suffix="${boot_home##*/tsuri_title_exterior_boot_capture}"
boot_suffix="${boot_suffix#.}"
boot_output="/private/tmp/tsuri_title_exterior_boot_splash.${boot_suffix}.png"
boot_log="/private/tmp/tsuri_title_exterior_boot_capture.${boot_suffix}.log"
TSURI_BOOT_CAPTURE_HOME="$boot_home" TSURI_BOOT_CAPTURE_OUTPUT="$boot_output" \
  "$ROOT/tools/title_exterior_boot_capture.sh"
"$ROOT/tools/title_exterior_boot_publish.sh" \
  "$boot_output" "$ROOT/docs/qa/evidence/title/2026-07-27_u04_boot_splash_runtime.png"
python3 "$ROOT/tools/build_title_exterior_product_evidence.py" "$ROOT/docs/qa/evidence/title"
