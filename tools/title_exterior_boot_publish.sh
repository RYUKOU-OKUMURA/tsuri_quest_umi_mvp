#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/tools/title_exterior_evidence_lock.sh"
publish_lock_guarded=0
publish_lock_failed=0
publish_tmp=""

assert_inherited_lock_owner() {
	if [[ "$publish_lock_guarded" == "1" ]] && ! lock_matches_snapshot; then
		publish_lock_failed=1
		echo "boot publish refused: evidence lock owner/token/inode is no longer valid" >&2
		return 1
	fi
}

assert_inherited_lock_owner || exit 125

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
if [[ "$target_path" == "$ROOT/docs/qa/evidence/title/2026-07-27_u04_boot_splash_runtime.png" && -z "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID:-}" && "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD:-0}" != "1" ]]; then
	echo "boot publish requires the inherited U-04 evidence lock for the canonical target" >&2
	exit 125
fi
assert_inherited_lock_owner || exit 125
if [[ -n "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID:-}" || "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD:-0}" == "1" ]]; then
	snapshot_title_exterior_evidence_lock || { echo "boot publish could not snapshot inherited evidence lock" >&2; exit 125; }
	publish_lock_guarded=1
fi
publish_tmp="$(mktemp "$target_parent/.title_exterior_boot_publish.XXXXXX")"
cleanup_publish() {
	if [[ "$publish_lock_failed" != "1" && -e "$publish_tmp" ]]; then
		unlink "$publish_tmp"
	elif [[ "$publish_lock_failed" == "1" && -e "$publish_tmp" ]]; then
		echo "boot publish retained temporary output for recovery: $publish_tmp" >&2
	fi
}
trap cleanup_publish EXIT
cp "$source_path" "$publish_tmp"
assert_inherited_lock_owner || exit 125
if [[ -n "${TSURI_TITLE_EXTERIOR_BOOT_PUBLISH_BEFORE_REPLACE_MARKER:-}" ]]; then
	marker="${TSURI_TITLE_EXTERIOR_BOOT_PUBLISH_BEFORE_REPLACE_MARKER}"
	gate="${TSURI_TITLE_EXTERIOR_BOOT_PUBLISH_BEFORE_REPLACE_GATE:-}"
	marker_parent="$(cd "$(dirname "$marker")" && pwd -P)"
	case "$marker_parent" in /private/tmp/tsuri_title_*) ;; *) echo "boot publish pause marker outside private tmp" >&2; exit 125;; esac
	[[ ! -e "$marker" && ! -L "$marker" && -f "$gate" && ! -L "$gate" ]] || { echo "boot publish pause files invalid" >&2; exit 125; }
	( set -o noclobber; : >"$marker" ) || { echo "boot publish pause marker could not be created" >&2; exit 125; }
	for _attempt in $(seq 1 600); do
		[[ ! -e "$gate" && ! -L "$gate" ]] && break
		sleep 0.05
	done
	[[ ! -e "$gate" && ! -L "$gate" ]] || { echo "boot publish pause gate timed out" >&2; exit 125; }
	assert_inherited_lock_owner || exit 125
fi
mv -f "$publish_tmp" "$target_path"
publish_tmp=""
trap - EXIT
echo "title_exterior_boot_publish: atomic publish $target_path"
