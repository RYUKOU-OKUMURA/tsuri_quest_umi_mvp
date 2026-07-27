#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
boot_home=""
boot_output=""
boot_log=""
persist_backup_root=""
persist_backup_ready=0
persist_committed=0
states=(normal empty occupied 3slot difficulty overwrite storage_blocked invalid_artifact)
persist_tracked_paths=()
for state in "${states[@]}"; do
  persist_tracked_paths+=(
    "$ROOT/docs/qa/evidence/title/2026-07-27_u04_before_${state}.png"
    "$ROOT/docs/qa/evidence/title/2026-07-27_u04_after_${state}.png"
    "$ROOT/docs/qa/evidence/title/2026-07-27_u04_before_after_${state}.png"
    "$ROOT/docs/qa/evidence/title/2026-07-27_u04_shrink_${state}.png"
  )
done
persist_tracked_paths+=(
  "$ROOT/docs/qa/evidence/title/2026-07-27_u04_same_state_capture_manifest.txt"
  "$ROOT/docs/qa/evidence/title/2026-07-27_u04_boot_splash_runtime.png"
  "$ROOT/docs/qa/evidence/title/2026-07-27_u04_product_icon_shrink.png"
)

snapshot_persist_evidence() {
  persist_backup_root="$(mktemp -d /private/tmp/tsuri_title_exterior_visual_qa_persist_backup.XXXXXX)"
  for target in "${persist_tracked_paths[@]}"; do
    [[ -f "$target" && ! -L "$target" ]] || {
      echo "persist evidence backup target is missing or symlink: $target" >&2
      return 1
    }
    cp "$target" "$persist_backup_root/${target##*/}"
  done
  persist_backup_ready=1
}

restore_persist_evidence() {
  local target target_dir target_base restore_tmp
  for target in "${persist_tracked_paths[@]}"; do
    target_dir="${target%/*}"
    target_base="${target##*/}"
    restore_tmp="$(mktemp "$target_dir/.title_exterior_visual_qa_persist_restore.XXXXXX")"
    cp "$persist_backup_root/$target_base" "$restore_tmp"
    mv -f "$restore_tmp" "$target"
  done
}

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
  if [[ "$persist_committed" != "1" && "$persist_backup_ready" == "1" && -n "$persist_backup_root" && -d "$persist_backup_root" ]]; then
    restore_persist_evidence
  fi
  if [[ -n "$persist_backup_root" && -d "$persist_backup_root" ]]; then
    find "$persist_backup_root" -depth -delete
  fi
}
trap cleanup_persist_qa EXIT

if [[ "$#" -ne 0 ]]; then
  echo "title_exterior_visual_qa_persist.sh は引数を受け付けません。決定的8状態batchを使用します。" >&2
  exit 2
fi

# 固定日付title evidenceの正規publish経路。通常QAのlive after画像や環境mtimeは使わず、
# baseline 7d3f159e/currentを同じdeterministic harnessで16枚揃えてから一括publishする。
snapshot_persist_evidence
"$ROOT/tools/title_exterior_same_state_capture.sh"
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
persist_committed=1
