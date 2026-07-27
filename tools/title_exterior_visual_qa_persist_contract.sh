#!/usr/bin/env bash
set -euo pipefail

# The explicit persist wrapper must delegate the complete publish to the
# deterministic same-state helper. It must never resurrect title_visual_qa's
# retired live-after cp path, even when the old environment flag is present.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fixture_root="$(mktemp -d /private/tmp/tsuri_title_exterior_visual_qa_persist_contract.XXXXXX)"
fixture_tools="$fixture_root/tools"
fixture_evidence="$fixture_root/docs/qa/evidence/title"
states=(normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact)
tracked_paths=()
for state in "${states[@]}"; do
  tracked_paths+=(
    "$fixture_evidence/2026-07-27_u04_before_${state}.png"
    "$fixture_evidence/2026-07-27_u04_after_${state}.png"
    "$fixture_evidence/2026-07-27_u04_before_after_${state}.png"
    "$fixture_evidence/2026-07-27_u04_shrink_${state}.png"
  )
done
tracked_paths+=(
  "$fixture_evidence/2026-07-27_u04_same_state_capture_manifest.txt"
  "$fixture_evidence/2026-07-27_u04_boot_splash_runtime.png"
  "$fixture_evidence/2026-07-27_u04_product_icon_shrink.png"
)
cleanup() {
  if [[ -d "$fixture_root" ]]; then
    find "$fixture_root" -depth -delete
  fi
}
trap cleanup EXIT

if rg -n 'TSURI_TITLE_VISUAL_QA_PERSIST|PERSIST_EVIDENCE|build_title_exterior_comparison|2026-07-27_u04_after_' \
  "$ROOT/tools/title_visual_qa.sh" >/dev/null; then
  echo "title_visual_qa.sh still contains a fixed-evidence persist path" >&2
  exit 1
fi
if ! rg -n 'title_exterior_same_state_capture\.sh' "$ROOT/tools/title_exterior_visual_qa_persist.sh" >/dev/null; then
  echo "persist wrapper does not delegate to same-state capture" >&2
  exit 1
fi
if rg -n 'title_visual_qa\.sh|TSURI_TITLE_VISUAL_QA_PERSIST=1' \
  "$ROOT/tools/title_exterior_visual_qa_persist.sh" >/dev/null; then
  echo "persist wrapper still invokes the retired live-after path" >&2
  exit 1
fi

mkdir -p "$fixture_tools" "$fixture_evidence"
cp "$ROOT/tools/title_exterior_visual_qa_persist.sh" "$fixture_tools/title_exterior_visual_qa_persist.sh"
cp "$ROOT/tools/title_exterior_boot_publish.sh" "$fixture_tools/title_exterior_boot_publish.sh"
chmod +x "$fixture_tools/title_exterior_visual_qa_persist.sh" "$fixture_tools/title_exterior_boot_publish.sh"

for state in "${states[@]}"; do
  printf 'before-%s\n' "$state" >"$fixture_evidence/2026-07-27_u04_before_${state}.png"
  printf 'after-original-%s\n' "$state" >"$fixture_evidence/2026-07-27_u04_after_${state}.png"
  printf 'comparison-%s\n' "$state" >"$fixture_evidence/2026-07-27_u04_before_after_${state}.png"
  printf 'shrink-%s\n' "$state" >"$fixture_evidence/2026-07-27_u04_shrink_${state}.png"
done
printf 'old-manifest\n' >"$fixture_evidence/2026-07-27_u04_same_state_capture_manifest.txt"
printf 'old-boot\n' >"$fixture_evidence/2026-07-27_u04_boot_splash_runtime.png"
printf 'old-icon-shrink\n' >"$fixture_evidence/2026-07-27_u04_product_icon_shrink.png"

cat >"$fixture_tools/title_visual_qa.sh" <<'FAKE_LIVE_QA'
#!/usr/bin/env bash
set -euo pipefail
printf 'live-after-path-called\n' >"$TSURI_PERSIST_CONTRACT_LIVE_MARKER"
exit 99
FAKE_LIVE_QA
chmod +x "$fixture_tools/title_visual_qa.sh"

cat >"$fixture_tools/title_exterior_same_state_capture.sh" <<'FAKE_SAME_STATE'
#!/usr/bin/env bash
set -euo pipefail
printf 'deterministic_mtime=2026-07-27 09:00:00\nstates=normal,empty,occupied,3slot,difficulty,overwrite,storage_blocked,invalid_artifact\n' \
  >"$TSURI_PERSIST_CONTRACT_SAME_STATE_MARKER"
if [[ "${TSURI_PERSIST_CONTRACT_MODE:-success}" == fail ]]; then
  exit 41
fi
stage="$(mktemp -d "$TSURI_PERSIST_CONTRACT_EVIDENCE/.u04_same_state_publish.contract.XXXXXX")"
cleanup_stage() {
  if [[ -d "$stage" ]]; then find "$stage" -depth -delete; fi
}
trap cleanup_stage EXIT
for state in normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact; do
  printf 'after-deterministic-%s\n' "$state" >"$stage/2026-07-27_u04_after_${state}.png"
done
for state in normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact; do
  mv -f "$stage/2026-07-27_u04_after_${state}.png" \
    "$TSURI_PERSIST_CONTRACT_EVIDENCE/2026-07-27_u04_after_${state}.png"
done
FAKE_SAME_STATE
chmod +x "$fixture_tools/title_exterior_same_state_capture.sh"

cat >"$fixture_tools/title_exterior_boot_capture.sh" <<'FAKE_BOOT_CAPTURE'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${TSURI_PERSIST_CONTRACT_MODE:-}" == boot_fail ]]; then
  printf 'partial-boot\n' >"$TSURI_BOOT_CAPTURE_OUTPUT"
  exit 42
fi
printf 'boot-capture\n' >"$TSURI_BOOT_CAPTURE_OUTPUT"
FAKE_BOOT_CAPTURE
chmod +x "$fixture_tools/title_exterior_boot_capture.sh"

cat >"$fixture_tools/build_title_exterior_product_evidence.py" <<'FAKE_PRODUCT_EVIDENCE'
from pathlib import Path
import os
Path(os.environ["TSURI_PERSIST_CONTRACT_PRODUCT_MARKER"]).write_text("product-evidence\n", encoding="utf-8")
FAKE_PRODUCT_EVIDENCE

hashes_before="$fixture_root/hashes_before.txt"
hashes_after="$fixture_root/hashes_after.txt"
for target in "${tracked_paths[@]}"; do
  shasum -a 256 "$target"
done >"$hashes_before"

success_marker="$fixture_root/same_state_success.marker"
live_marker="$fixture_root/live_after.marker"
product_marker="$fixture_root/product.marker"
TSURI_PERSIST_CONTRACT_MODE=success \
TSURI_PERSIST_CONTRACT_EVIDENCE="$fixture_evidence" \
TSURI_PERSIST_CONTRACT_SAME_STATE_MARKER="$success_marker" \
TSURI_PERSIST_CONTRACT_LIVE_MARKER="$live_marker" \
TSURI_PERSIST_CONTRACT_PRODUCT_MARKER="$product_marker" \
TSURI_TITLE_VISUAL_QA_PERSIST=1 \
"$fixture_tools/title_exterior_visual_qa_persist.sh"

[[ -s "$success_marker" ]] || { echo "same-state helper was not invoked" >&2; exit 1; }
rg -q '^deterministic_mtime=2026-07-27 09:00:00$' "$success_marker"
[[ ! -e "$live_marker" ]] || { echo "retired live-after path was invoked" >&2; exit 1; }
[[ -s "$product_marker" ]] || { echo "boot/product publish did not complete" >&2; exit 1; }
for state in "${states[@]}"; do
  rg -q "^after-deterministic-${state}$" "$fixture_evidence/2026-07-27_u04_after_${state}.png"
done

for target in "${tracked_paths[@]}"; do
  shasum -a 256 "$target"
done >"$hashes_before"
failure_marker="$fixture_root/same_state_failure.marker"
failure_live_marker="$fixture_root/failure_live_after.marker"
set +e
TSURI_PERSIST_CONTRACT_MODE=fail \
TSURI_PERSIST_CONTRACT_EVIDENCE="$fixture_evidence" \
TSURI_PERSIST_CONTRACT_SAME_STATE_MARKER="$failure_marker" \
TSURI_PERSIST_CONTRACT_LIVE_MARKER="$failure_live_marker" \
TSURI_PERSIST_CONTRACT_PRODUCT_MARKER="$fixture_root/failure_product.marker" \
TSURI_TITLE_VISUAL_QA_PERSIST=1 \
  "$fixture_tools/title_exterior_visual_qa_persist.sh" >"$fixture_root/failure.log" 2>&1
failure_status=$?
set -e
[[ "$failure_status" != 0 ]] || { echo "same-state failure fixture unexpectedly succeeded" >&2; exit 1; }
for target in "${tracked_paths[@]}"; do
  shasum -a 256 "$target"
done >"$hashes_after"
cmp -s "$hashes_before" "$hashes_after"
[[ ! -e "$failure_live_marker" ]] || { echo "failure invoked retired live-after path" >&2; exit 1; }

set +e
TSURI_PERSIST_CONTRACT_MODE=boot_fail \
TSURI_PERSIST_CONTRACT_EVIDENCE="$fixture_evidence" \
TSURI_PERSIST_CONTRACT_SAME_STATE_MARKER="$fixture_root/boot_failure_same_state.marker" \
TSURI_PERSIST_CONTRACT_LIVE_MARKER="$fixture_root/boot_failure_live_after.marker" \
TSURI_PERSIST_CONTRACT_PRODUCT_MARKER="$fixture_root/boot_failure_product.marker" \
TSURI_TITLE_VISUAL_QA_PERSIST=1 \
  "$fixture_tools/title_exterior_visual_qa_persist.sh" >"$fixture_root/boot_failure.log" 2>&1
boot_failure_status=$?
set -e
[[ "$boot_failure_status" != 0 ]] || { echo "boot failure fixture unexpectedly succeeded" >&2; exit 1; }
for target in "${tracked_paths[@]}"; do
  shasum -a 256 "$target"
done >"$hashes_after"
cmp -s "$hashes_before" "$hashes_after"

echo "title_exterior_visual_qa_persist_contract: deterministic delegation, no live cp, failure hash preservation pass"
