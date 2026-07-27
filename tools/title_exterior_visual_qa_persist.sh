#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/tools/title_exterior_evidence_lock.sh"
boot_home=""
boot_output=""
boot_log=""
persist_backup_root=""
persist_backup_ready=0
persist_committed=0
managed_child_pid=""
managed_child_pgid=""
managed_descendant_pids=()
managed_descendant_pgids=()
managed_child_log=""
PERSIST_RUNNER_TERM_GRACE_SECONDS=4
PERSIST_RUNNER_CLEANUP_WAIT_ATTEMPTS=120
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

collect_managed_descendants() {
	local parent child child_group
	local -a frontier=()
	managed_descendant_pids=()
	managed_descendant_pgids=()
	[[ -n "$managed_child_pid" ]] || return 0
	frontier=("$managed_child_pid")
	while [[ "${#frontier[@]}" -gt 0 ]]; do
		parent="${frontier[0]}"
		frontier=("${frontier[@]:1}")
		while read -r child; do
			[[ "$child" =~ ^[0-9]+$ ]] || continue
			managed_descendant_pids+=("$child")
			child_group="$(ps -o pgid= -p "$child" 2>/dev/null | tr -d ' ' || true)"
			if [[ "$child_group" =~ ^[0-9]+$ ]]; then
				managed_descendant_pgids+=("$child_group")
			fi
			frontier+=("$child")
		done < <(ps -axo pid=,ppid= | awk -v parent="$parent" '$2 == parent {print $1}')
	done
}

signal_managed_descendants() {
	local signal_name="$1" pid group shell_group
	shell_group="$(ps -o pgid= -p "$$" 2>/dev/null | tr -d ' ' || true)"
	for pid in "${managed_descendant_pids[@]}"; do
		kill -s "$signal_name" "$pid" 2>/dev/null || true
	done
	for group in "${managed_descendant_pgids[@]}"; do
		if [[ "$group" =~ ^[0-9]+$ && "$group" != "$shell_group" && "$group" != "$managed_child_pgid" ]]; then
			kill -s "$signal_name" -- "-$group" 2>/dev/null || true
		fi
	done
}

managed_process_tree_alive() {
	local pid
	if [[ -n "$managed_child_pid" ]] && kill -0 "$managed_child_pid" 2>/dev/null; then
		return 0
	fi
	for pid in "${managed_descendant_pids[@]}"; do
		if kill -0 "$pid" 2>/dev/null; then
			return 0
		fi
	done
	return 1
}

terminate_managed_child() {
	local attempt child_group shell_group
	if [[ -z "$managed_child_pid" ]]; then
		return 0
	fi
	# The nested same-state fixture starts its inner runner with a new session.
	# Snapshot descendants before TERM so that a detached inner session/leaf is
	# still owned by this cleanup, rather than becoming an orphan after the
	# outer runner exits.
	collect_managed_descendants
	child_group="$(ps -o pgid= -p "$managed_child_pid" 2>/dev/null | tr -d ' ' || true)"
	shell_group="$(ps -o pgid= -p "$$" 2>/dev/null | tr -d ' ' || true)"
	kill -TERM "$managed_child_pid" 2>/dev/null || true
	if [[ "$child_group" =~ ^[0-9]+$ && "$child_group" != "$shell_group" ]]; then
		kill -TERM -- "-$child_group" 2>/dev/null || true
	fi
	signal_managed_descendants TERM
	# inner same-state/boot runners each have a 1s grace plus their KILL/reap
	# window. The outer runner therefore gets 4s, and this wrapper waits 6s
	# before its own fallback KILL so the nested process groups can settle.
	for attempt in $(seq 1 "$PERSIST_RUNNER_CLEANUP_WAIT_ATTEMPTS"); do
		if ! managed_process_tree_alive; then
			break
		fi
		sleep 0.05
	done
	if kill -0 "$managed_child_pid" 2>/dev/null; then
		kill -KILL "$managed_child_pid" 2>/dev/null || true
		if [[ "$child_group" =~ ^[0-9]+$ && "$child_group" != "$shell_group" ]]; then
			kill -KILL -- "-$child_group" 2>/dev/null || true
		fi
	fi
	signal_managed_descendants KILL
	wait "$managed_child_pid" 2>/dev/null || true
	managed_child_pid=""
	managed_child_pgid=""
	managed_descendant_pids=()
	managed_descendant_pgids=()
  if [[ -n "$managed_child_log" && -e "$managed_child_log" ]]; then
    unlink "$managed_child_log"
  fi
  managed_child_log=""
}

run_managed() {
	local child_status=0 child_log_dir
	child_log_dir="${TSURI_TITLE_EXTERIOR_CHILD_LOG_DIR:-/private/tmp}"
	[[ -d "$child_log_dir" && ! -L "$child_log_dir" ]] || {
		echo "persist child log directory must be a physical directory: $child_log_dir" >&2
		return 1
	}
	# XXXXXX must be the template terminus. A suffix after it is literal on BSD
	# mktemp and would make every interrupted run reuse one stale log path.
	managed_child_log="$(mktemp "$child_log_dir/tsuri_title_exterior_visual_qa_persist_child.XXXXXX")"
	if [[ -n "${TSURI_TITLE_EXTERIOR_CHILD_LOG_RECORD:-}" ]]; then
		printf '%s\n' "$managed_child_log" >>"$TSURI_TITLE_EXTERIOR_CHILD_LOG_RECORD"
	fi
	python3 "$ROOT/tools/export_command_runner.py" run \
	    --timeout-seconds "${TSURI_TITLE_EXTERIOR_CHILD_TIMEOUT_SECONDS:-1800}" \
	    --term-grace-seconds "$PERSIST_RUNNER_TERM_GRACE_SECONDS" \
    --log "$managed_child_log" --echo -- "$@" &
  managed_child_pid=$!
  managed_child_pgid="$(ps -o pgid= -p "$managed_child_pid" 2>/dev/null | tr -d ' ' || true)"
  if wait "$managed_child_pid"; then
    child_status=0
  else
    child_status=$?
  fi
	managed_child_pid=""
	managed_child_pgid=""
	managed_descendant_pids=()
	managed_descendant_pgids=()
  if [[ -n "$managed_child_log" && -e "$managed_child_log" ]]; then
    unlink "$managed_child_log"
  fi
  managed_child_log=""
  return "$child_status"
}

cleanup_persist_qa() {
  local exit_status="$?"
  trap - EXIT INT TERM
  set +e
  terminate_managed_child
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
  release_title_exterior_evidence_lock
  exit "$exit_status"
}
trap cleanup_persist_qa EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ "$#" -ne 0 ]]; then
  echo "title_exterior_visual_qa_persist.sh は引数を受け付けません。決定的8状態batchを使用します。" >&2
  exit 2
fi

# 固定日付title evidenceの正規publish経路。通常QAのlive after画像や環境mtimeは使わず、
# baseline 7d3f159e/currentを同じdeterministic harnessで16枚揃えてから一括publishする。
acquire_title_exterior_evidence_lock
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD=1
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID"
export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN"
snapshot_persist_evidence
run_managed python3 "$ROOT/tools/process_title_exterior_assets.py" --check
run_managed "$ROOT/tools/title_exterior_same_state_capture.sh"
boot_home="$(mktemp -d /tmp/tsuri_title_exterior_boot_captureXXXXXX)"
boot_suffix="${boot_home##*/tsuri_title_exterior_boot_capture}"
boot_suffix="${boot_suffix#.}"
boot_output="/private/tmp/tsuri_title_exterior_boot_splash.${boot_suffix}.png"
boot_log="/private/tmp/tsuri_title_exterior_boot_capture.${boot_suffix}.log"
run_managed env TSURI_BOOT_CAPTURE_HOME="$boot_home" TSURI_BOOT_CAPTURE_OUTPUT="$boot_output" \
  "$ROOT/tools/title_exterior_boot_capture.sh"
run_managed "$ROOT/tools/title_exterior_boot_publish.sh" \
  "$boot_output" "$ROOT/docs/qa/evidence/title/2026-07-27_u04_boot_splash_runtime.png"
run_managed python3 "$ROOT/tools/build_title_exterior_product_evidence.py" "$ROOT/docs/qa/evidence/title"
persist_committed=1
