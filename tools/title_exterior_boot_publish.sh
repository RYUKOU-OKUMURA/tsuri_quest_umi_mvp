#!/usr/bin/env bash
set -euo pipefail

if [[ "$#" -ne 2 ]]; then
  echo "usage: title_exterior_boot_publish.sh <run-output> <tracked-target>" >&2
  exit 2
fi
source_path="$1"
target_path="$2"
target_parent="$(dirname "$target_path")"
target_base="$(basename "$target_path")"
source_parent="$(dirname "$source_path")"
source_base="$(basename "$source_path")"
source_parent="$(cd "$source_parent" && pwd -P)"
target_parent="$(cd "$target_parent" && pwd -P)"
[[ "$source_parent" == "/private/tmp" ]] || { echo "source must be under /private/tmp" >&2; exit 1; }
[[ "$source_base" =~ ^tsuri_title_exterior_boot_splash\.[A-Za-z0-9._-]+\.png$ ]] || {
  echo "source is not a run-specific boot capture: $source_path" >&2
  exit 1
}
[[ "$target_base" == "2026-07-27_u04_boot_splash_runtime.png" ]] || {
  echo "target is not the canonical U-04 boot evidence: $target_path" >&2
  exit 1
}
[[ -f "$source_path" && ! -L "$source_path" ]] || { echo "source is not a regular file" >&2; exit 1; }
[[ ! -L "$target_path" ]] || { echo "target symlink is forbidden" >&2; exit 1; }
publish_tmp="$(mktemp "$target_parent/.title_exterior_boot_publish.XXXXXX")"
cleanup_publish() {
  if [[ -e "$publish_tmp" ]]; then
    unlink "$publish_tmp"
  fi
}
trap cleanup_publish EXIT
cp "$source_path" "$publish_tmp"
mv -f "$publish_tmp" "$target_path"
publish_tmp=""
trap - EXIT
echo "title_exterior_boot_publish: atomic publish $target_path"
