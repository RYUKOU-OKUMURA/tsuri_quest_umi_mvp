#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
source "$ROOT/tools/title_exterior_evidence_lock.sh"
publish_lock_guarded=0
publish_lock_failed=0
publish_tmp=""
publish_barrier_marker=""
publish_barrier_gate=""
publish_cleanup_running=0

cleanup_publish_resources() {
	local cleanup_status=0
	if [[ "$publish_cleanup_running" == "1" ]]; then
		return 125
	fi
	publish_cleanup_running=1
	if ! title_exterior_cleanup_barrier_marker_authority; then
		cleanup_status=125
		publish_lock_failed=1
		echo "boot publish retained barrier authority for recovery" >&2
	elif ! title_exterior_pending_supervisor_ledger_clear \
		|| ! title_exterior_barrier_marker_ledgers_clear; then
		cleanup_status=125
		publish_lock_failed=1
		echo "boot publish cleanup did not consume all authority ledgers" >&2
	fi
	if [[ -n "$publish_tmp" && -e "$publish_tmp" && ! -L "$publish_tmp" ]]; then
		if [[ "$publish_lock_failed" == "1" ]]; then
			echo "boot publish retained temporary output for recovery: $publish_tmp" >&2
		elif ! unlink "$publish_tmp"; then
			cleanup_status=125
		fi
	fi
	publish_cleanup_running=0
	return "$cleanup_status"
}

title_exterior_deliver_deferred_signal() {
	local signal_status="$1"
	trap - EXIT HUP INT TERM
	if ! cleanup_publish_resources; then
		signal_status=125
	fi
	exit "$signal_status"
}

handle_publish_signal() {
	local signal_status="$1"
	title_exterior_record_deferred_signal "$signal_status" || {
		title_exterior_deliver_deferred_signal 125
		return
	}
	if title_exterior_signal_delivery_is_deferred; then
		return
	fi
	if ! title_exterior_drain_deferred_signal_if_ready; then
		title_exterior_deliver_deferred_signal 125
	fi
}
trap 'handle_publish_signal 129' HUP
trap 'handle_publish_signal 130' INT
trap 'handle_publish_signal 143' TERM

assert_inherited_lock_owner() {
	if [[ "$publish_lock_guarded" == "1" ]] && ! lock_matches_snapshot; then
		publish_lock_failed=1
		echo "boot publish refused: evidence lock owner/token/inode is no longer valid" >&2
		return 1
	fi
}

path_has_symlink_component() {
	local path="$1" current="/" component
	[[ "$path" == /* ]] || return 1
	IFS='/' read -r -a components <<<"${path#/}"
	for component in "${components[@]}"; do
		[[ -n "$component" || "$current" != "/" ]] || continue
		if [[ "$component" == "." || -z "$component" ]]; then
			continue
		elif [[ "$component" == ".." ]]; then
			current="$(dirname "$current")"
		else
			current="${current%/}/$component"
		fi
		[[ ! -L "$current" ]] || return 0
	done
	return 1
}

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

canonical_target_parent="$(cd "$ROOT/docs/qa/evidence/title" && pwd -P)"
canonical_target="$canonical_target_parent/2026-07-27_u04_boot_splash_runtime.png"
[[ "$target_parent" == "$canonical_target_parent" ]] || {
	echo "boot publish target must remain inside the helper's physical evidence directory" >&2
	exit 125
}
if [[ "$target_parent/$target_base" == "$canonical_target" ]]; then
	path_has_symlink_component "$(dirname "$target_path")" && {
		echo "boot publish rejects a symlink component in the canonical target path" >&2
		exit 125
	}
	fixture_lock_root="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-$ROOT}"
	if [[ "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" != "/private/tmp/tsuri_title_exterior_evidence_publish.lock" ]] && ! title_exterior_is_owned_fixture_worktree "$ROOT" "$fixture_lock_root"; then
		echo "canonical repository boot publish cannot override the production evidence lock path" >&2
		exit 125
	fi
	if [[ -z "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID:-}" && "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD:-0}" != "1" ]]; then
		echo "boot publish requires the inherited U-04 evidence lock for the canonical target" >&2
		exit 125
	fi
	assert_inherited_lock_owner || exit 125
	publish_lock_guarded=1
	snapshot_title_exterior_evidence_lock || { echo "boot publish could not snapshot inherited evidence lock" >&2; exit 125; }
elif [[ -n "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID:-}" || "${TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD:-0}" == "1" ]]; then
	assert_inherited_lock_owner || exit 125
	snapshot_title_exterior_evidence_lock || { echo "boot publish could not snapshot inherited evidence lock" >&2; exit 125; }
	publish_lock_guarded=1
fi
publish_tmp="$(mktemp "$target_parent/.title_exterior_boot_publish.XXXXXX")"
trap cleanup_publish_resources EXIT
trap 'handle_publish_signal 129' HUP
trap 'handle_publish_signal 130' INT
trap 'handle_publish_signal 143' TERM
cp "$source_path" "$publish_tmp"
assert_inherited_lock_owner || exit 125
if [[ -n "${TSURI_TITLE_EXTERIOR_BOOT_PUBLISH_BEFORE_REPLACE_MARKER:-}" ]]; then
	marker="${TSURI_TITLE_EXTERIOR_BOOT_PUBLISH_BEFORE_REPLACE_MARKER}"
	gate="${TSURI_TITLE_EXTERIOR_BOOT_PUBLISH_BEFORE_REPLACE_GATE:-}"
	pause_root="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-}"
	[[ -n "$pause_root" ]] && title_exterior_is_owned_fixture_root "$pause_root" || { echo "boot publish pause requires an owned fixture root" >&2; exit 125; }
	pause_root="$(cd "$pause_root" && pwd -P)"
	marker_parent="$(cd "$(dirname "$marker")" && pwd -P)"
	gate_parent="$(cd "$(dirname "$gate")" && pwd -P)"
	marker_base="$(basename "$marker")"
	gate_base="$(basename "$gate")"
	[[ "$marker_parent" == "$pause_root" && "$gate_parent" == "$pause_root" && "$(dirname "$marker")" == "$pause_root" && "$(dirname "$gate")" == "$pause_root" && "$marker_base" =~ ^[A-Za-z0-9._-]+$ && "$gate_base" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "boot publish pause marker/gate must be direct children of its owned fixture root" >&2; exit 125; }
	[[ ! -e "$marker" && ! -L "$marker" && -f "$gate" && ! -L "$gate" ]] || { echo "boot publish pause files invalid" >&2; exit 125; }
	title_exterior_prepare_barrier_marker "$marker" "$gate" || { publish_lock_failed=1; exit 125; }
	title_exterior_copy_barrier_marker_to_hook_ledger || { publish_lock_failed=1; exit 125; }
	title_exterior_acknowledge_barrier_marker \
		"$title_exterior_barrier_marker_hook_path" \
		"$title_exterior_barrier_marker_hook_tmp" \
		"$title_exterior_barrier_marker_hook_anchor" \
		"$title_exterior_barrier_marker_hook_anchor_inode" \
		"$title_exterior_barrier_marker_hook_nonce" \
		"$title_exterior_barrier_marker_hook_inode" \
		"$title_exterior_barrier_marker_hook_owner" \
		"$title_exterior_barrier_marker_hook_content" || { publish_lock_failed=1; exit 125; }
	publish_barrier_marker="$marker"
	publish_barrier_gate="$gate"
	title_exterior_wait_barrier_gate "$marker" "$gate" || { publish_lock_failed=1; exit 125; }
	publish_barrier_marker=""
	assert_inherited_lock_owner || exit 125
fi
assert_inherited_lock_owner || exit 125
if [[ -n "${TSURI_TITLE_EXTERIOR_BOOT_PUBLISH_AFTER_FINAL_CHECK_MARKER:-}" ]]; then
	barrier_marker="${TSURI_TITLE_EXTERIOR_BOOT_PUBLISH_AFTER_FINAL_CHECK_MARKER}"
	barrier_gate="${TSURI_TITLE_EXTERIOR_BOOT_PUBLISH_AFTER_FINAL_CHECK_GATE:-}"
	title_exterior_prepare_barrier_marker "$barrier_marker" "$barrier_gate" || { publish_lock_failed=1; echo "boot publish final-check barrier could not be created" >&2; exit 125; }
	title_exterior_copy_barrier_marker_to_hook_ledger || { publish_lock_failed=1; exit 125; }
	title_exterior_acknowledge_barrier_marker \
		"$title_exterior_barrier_marker_hook_path" \
		"$title_exterior_barrier_marker_hook_tmp" \
		"$title_exterior_barrier_marker_hook_anchor" \
		"$title_exterior_barrier_marker_hook_anchor_inode" \
		"$title_exterior_barrier_marker_hook_nonce" \
		"$title_exterior_barrier_marker_hook_inode" \
		"$title_exterior_barrier_marker_hook_owner" \
		"$title_exterior_barrier_marker_hook_content" || { publish_lock_failed=1; exit 125; }
	publish_barrier_marker="$barrier_marker"
	publish_barrier_gate="$barrier_gate"
fi
atomic_helper="$ROOT/tools/title_exterior_atomic_publish.py"
atomic_args=(replace \
	--source "$publish_tmp" --target "$target_path" \
	--lock-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" \
	--token-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE" \
	--mutex-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH" \
	--expected-pid "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID" \
	--expected-token "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN" \
	--expected-inode "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE" \
	--expected-token-inode "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE")
if [[ -n "$publish_barrier_gate" ]]; then
	atomic_args+=(--gate "$publish_barrier_gate")
fi
	if ! python3 "$atomic_helper" "${atomic_args[@]}"; then
		publish_lock_failed=1
		title_exterior_cleanup_barrier_marker_authority || true
	echo "boot publish refused at atomic replace boundary" >&2
	exit 125
fi
if [[ -n "$publish_barrier_marker" ]]; then
	title_exterior_cleanup_barrier_marker_authority || { publish_lock_failed=1; exit 125; }
	publish_barrier_marker=""
fi
if ! title_exterior_pending_supervisor_ledger_clear \
	|| ! title_exterior_barrier_marker_ledgers_clear; then
	publish_lock_failed=1
	echo "boot publish refused success with unconsumed durable authority" >&2
	exit 125
fi
publish_tmp=""
trap - EXIT
trap - HUP INT TERM
echo "title_exterior_boot_publish: atomic publish $target_path"
