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
persist_backup_parent=""
managed_child_pid=""
managed_snapshot_pids=()
managed_snapshot_ppids=()
managed_snapshot_pgids=()
managed_snapshot_starts=()
managed_snapshot_commands=()
managed_child_log=""
managed_direct_root_fixture=0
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

validate_persist_temp_parent() {
  local requested="$1" canonical
  [[ -d "$requested" && ! -L "$requested" ]] || {
    echo "persist temporary parent must be a physical directory: $requested" >&2
    return 1
  }
  canonical="$(cd "$requested" && pwd -P)" || return 1
  case "$canonical" in
    /private/tmp|/private/tmp/tsuri_title_*) printf '%s\n' "$canonical" ;;
    *)
      echo "persist temporary parent is outside private tmp: $canonical" >&2
      return 1
      ;;
  esac
}

snapshot_persist_evidence() {
	local test_backup_basename test_backup_path
	persist_backup_parent="$(validate_persist_temp_parent "${TSURI_TITLE_EXTERIOR_BACKUP_PARENT:-/private/tmp}")"
  persist_backup_root="$(mktemp -d "$persist_backup_parent/tsuri_title_exterior_visual_qa_persist_backup.XXXXXX")"
  for target in "${persist_tracked_paths[@]}"; do
    [[ -f "$target" && ! -L "$target" ]] || {
      echo "persist evidence backup target is missing or symlink: $target" >&2
      return 1
    }
    cp "$target" "$persist_backup_root/${target##*/}"
  done
  persist_backup_ready=1
  if [[ -n "${TSURI_TITLE_EXTERIOR_TEST_REMOVE_BACKUP_BASENAME:-}" ]]; then
    test_backup_basename="$TSURI_TITLE_EXTERIOR_TEST_REMOVE_BACKUP_BASENAME"
    [[ "$test_backup_basename" != */* ]] || {
      echo "test backup basename must not contain a path separator" >&2
      return 1
    }
    test_backup_path="$persist_backup_root/$test_backup_basename"
    [[ -f "$test_backup_path" && ! -L "$test_backup_path" ]] || {
      echo "test backup target is missing or symlink: $test_backup_basename" >&2
      return 1
    }
    unlink "$test_backup_path"
  fi
}

restore_persist_evidence() {
  local target target_dir target_base backup_path restore_tmp
  if [[ "${TSURI_TITLE_EXTERIOR_RESTORE_FAIL:-0}" == "1" ]]; then
    echo "injected persist evidence restore failure" >&2
    return 1
  fi
  for target in "${persist_tracked_paths[@]}"; do
    target_dir="${target%/*}"
    target_base="${target##*/}"
    backup_path="$persist_backup_root/$target_base"
    [[ -f "$backup_path" && ! -L "$backup_path" ]] || {
      echo "persist evidence restore backup is missing or symlink: $backup_path" >&2
      return 1
    }
    if ! restore_tmp="$(mktemp "$target_dir/.title_exterior_visual_qa_persist_restore.XXXXXX")"; then
      echo "persist evidence restore could not create temporary file: $target" >&2
      return 1
    fi
    if ! cp "$backup_path" "$restore_tmp"; then
      echo "persist evidence restore could not copy backup: $target" >&2
      [[ -e "$restore_tmp" && ! -L "$restore_tmp" ]] && unlink "$restore_tmp"
      return 1
    fi
    if ! mv -f "$restore_tmp" "$target"; then
      echo "persist evidence restore could not publish restored target: $target" >&2
      [[ -e "$restore_tmp" && ! -L "$restore_tmp" ]] && unlink "$restore_tmp"
      return 1
    fi
  done
}

process_start_identity() {
	local pid="$1"
	ps -o lstart= -p "$pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true
}

process_parent_id() {
	local pid="$1"
	ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ' || true
}

process_group_id() {
	local pid="$1"
	ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ' || true
}

process_command_identity() {
	local pid="$1"
	ps -o command= -p "$pid" 2>/dev/null | sed 's/^ *//; s/ *$//' || true
}

snapshot_managed_process() {
	local pid="$1" parent group start command existing
	[[ "$pid" =~ ^[0-9]+$ ]] || return 0
	if [[ "${#managed_snapshot_pids[@]}" -gt 0 ]]; then
		for existing in "${managed_snapshot_pids[@]}"; do
			[[ "$existing" != "$pid" ]] || return 0
		done
	fi
	parent="$(process_parent_id "$pid")"
	group="$(process_group_id "$pid")"
	start="$(process_start_identity "$pid")"
	command="$(process_command_identity "$pid")"
	[[ "$parent" =~ ^[0-9]+$ && "$group" =~ ^[0-9]+$ && -n "$start" && -n "$command" ]] || return 0
	managed_snapshot_pids+=("$pid")
	managed_snapshot_ppids+=("$parent")
	managed_snapshot_pgids+=("$group")
	managed_snapshot_starts+=("$start")
	managed_snapshot_commands+=("$command")
}

collect_managed_descendants() {
	local parent child
	local -a frontier=()
	managed_snapshot_pids=()
	managed_snapshot_ppids=()
	managed_snapshot_pgids=()
	managed_snapshot_starts=()
	managed_snapshot_commands=()
	[[ -n "$managed_child_pid" ]] || return 0
	snapshot_managed_process "$managed_child_pid"
	frontier=("$managed_child_pid")
	while [[ "${#frontier[@]}" -gt 0 ]]; do
		parent="${frontier[0]}"
		frontier=("${frontier[@]:1}")
		while read -r child; do
			[[ "$child" =~ ^[0-9]+$ ]] || continue
			snapshot_managed_process "$child"
			frontier+=("$child")
		done < <(ps -axo pid=,ppid= | awk -v parent="$parent" '$2 == parent {print $1}')
	done
}

snapshot_index_for_pid() {
	local sought_pid="$1" index
	for index in "${!managed_snapshot_pids[@]}"; do
		if [[ "${managed_snapshot_pids[$index]}" == "$sought_pid" ]]; then
			printf '%s\n' "$index"
			return 0
		fi
	done
	return 1
}

snapshot_basic_identity_is_owned() {
	local index="$1" pid current_start current_group current_command expected_group
	pid="${managed_snapshot_pids[$index]}"
	current_start="$(process_start_identity "$pid")"
	current_group="$(process_group_id "$pid")"
	current_command="$(process_command_identity "$pid")"
	expected_group="${managed_snapshot_pgids[$index]}"
	[[ -n "$current_start" && "$current_start" == "${managed_snapshot_starts[$index]}" ]] || return 1
	# An owned supervisor may exec from its shell/python launcher into Godot or
	# another settled executable. PID start time, process group, and ancestry
	# remain the ownership proof; command is retained as the expected pre-exec
	# diagnostic and must merely remain observable during the transition.
	[[ -n "$current_command" ]] || return 1
	[[ "$current_group" == "$expected_group" ]] || return 1
}

# A child that has already been reparented to launchd no longer has live
# ancestors to inspect. Its saved PID chain must still terminate at the
# managed outer runner; the child's own start/command/group identity is the
# only live-process proof required in that case.
snapshot_saved_chain_reaches_root() {
	local index="$1" current_index="$1" parent parent_index depth=0
	[[ "${managed_snapshot_pids[0]:-}" == "$managed_child_pid" ]] || return 1
	while [[ "$current_index" =~ ^[0-9]+$ && "$current_index" != "0" && "$depth" -lt 64 ]]; do
		parent="${managed_snapshot_ppids[$current_index]}"
		parent_index="$(snapshot_index_for_pid "$parent" || true)"
		[[ "$parent_index" =~ ^[0-9]+$ ]] || return 1
		current_index="$parent_index"
		depth=$((depth + 1))
	done
	[[ "$current_index" == "0" ]]
}

# When the saved parent is still the current parent, verify its current
# identity recursively. If an ancestor has already exited and the child is
# now parented by launchd, use the saved chain above instead of requiring the
# exited ancestor to remain alive.
snapshot_current_chain_is_owned() {
	local index="$1" pid current_parent expected_parent parent_index root_parent
	local depth="${2:-0}"
	[[ "$depth" -lt 64 ]] || return 1
	pid="${managed_snapshot_pids[$index]}"
	snapshot_basic_identity_is_owned "$index" || return 1
	if [[ "$index" == "0" ]]; then
		root_parent="$(process_parent_id "$pid")"
		[[ "$root_parent" == "${managed_snapshot_ppids[$index]}" && "$root_parent" == "$$" ]]
		return
	fi
	current_parent="$(process_parent_id "$pid")"
	expected_parent="${managed_snapshot_ppids[$index]}"
	if [[ "$current_parent" == "1" ]]; then
		snapshot_saved_chain_reaches_root "$index"
		return
	fi
	[[ "$current_parent" == "$expected_parent" ]] || return 1
	parent_index="$(snapshot_index_for_pid "$expected_parent" || true)"
	[[ "$parent_index" =~ ^[0-9]+$ ]] || return 1
	snapshot_current_chain_is_owned "$parent_index" "$((depth + 1))"
}

snapshot_process_identity_is_owned() {
	local index="$1" pid current_parent expected_parent
	pid="${managed_snapshot_pids[$index]}"
	snapshot_basic_identity_is_owned "$index" || return 1
	current_parent="$(process_parent_id "$pid")"
	expected_parent="${managed_snapshot_ppids[$index]}"
	if [[ "$index" == "0" ]]; then
		if [[ "$managed_direct_root_fixture" == "1" ]]; then
			[[ "$current_parent" == "$expected_parent" ]]
		else
			[[ "$current_parent" == "$expected_parent" && "$expected_parent" == "$$" ]]
		fi
		return
	fi
	if [[ "$current_parent" == "1" ]]; then
		# The saved ancestry is sufficient after a legitimate reparent; do not
		# require an ancestor that has already exited to remain inspectable.
		snapshot_saved_chain_reaches_root "$index"
		return
	fi
	if [[ "$current_parent" == "$expected_parent" ]]; then
		snapshot_current_chain_is_owned "$index"
		return
	fi
	return 1
}

kill_verified_managed_processes() {
	local index pid
	# Descendants first; no PGID-wide fallback is permitted after the grace.
	for ((index=${#managed_snapshot_pids[@]} - 1; index >= 0; index--)); do
		pid="${managed_snapshot_pids[$index]}"
		if kill -0 "$pid" 2>/dev/null && snapshot_process_identity_is_owned "$index"; then
			kill -KILL "$pid" 2>/dev/null || true
		fi
	done
}

managed_process_tree_alive() {
	local index pid
	for index in "${!managed_snapshot_pids[@]}"; do
		pid="${managed_snapshot_pids[$index]}"
		if kill -0 "$pid" 2>/dev/null && snapshot_process_identity_is_owned "$index"; then
			return 0
		fi
	done
	return 1
}

clear_managed_child_state() {
	if [[ -n "$managed_child_log" && -e "$managed_child_log" && ! -L "$managed_child_log" ]]; then
		unlink "$managed_child_log"
	fi
	managed_child_pid=""
	managed_snapshot_pids=()
	managed_snapshot_ppids=()
	managed_snapshot_pgids=()
	managed_snapshot_starts=()
	managed_snapshot_commands=()
	managed_child_log=""
}

terminate_managed_child() {
	local attempt
	if [[ -z "$managed_child_pid" ]]; then
		return 0
	fi
	# Send one TERM to the outer runner only. Its runner owns the child session
	# and must perform the inner TERM->grace->KILL/reap sequence itself.
	collect_managed_descendants
	if kill -0 "$managed_child_pid" 2>/dev/null && snapshot_process_identity_is_owned 0; then
		kill -TERM "$managed_child_pid" 2>/dev/null || true
	else
		echo "persist cleanup skipped TERM for an unverified or already-exited outer runner" >&2
	fi
	# inner same-state/boot runners each have a 1s grace plus their KILL/reap
	# window. The outer runner therefore gets 4s, and this wrapper waits 6s
	# before its own fallback KILL so the nested process groups can settle.
	for attempt in $(seq 1 "$PERSIST_RUNNER_CLEANUP_WAIT_ATTEMPTS"); do
		if ! managed_process_tree_alive; then
			break
		fi
		sleep 0.05
	done
	kill_verified_managed_processes
	wait "$managed_child_pid" 2>/dev/null || true
	for attempt in $(seq 1 40); do
		managed_process_tree_alive || break
		sleep 0.05
	done
	if managed_process_tree_alive; then
		echo "persist cleanup could not verify all owned process identities were gone" >&2
		clear_managed_child_state
		return 1
	fi
	clear_managed_child_state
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
  if wait "$managed_child_pid"; then
    child_status=0
  else
    child_status=$?
  fi
	managed_child_pid=""
	managed_snapshot_pids=()
	managed_snapshot_ppids=()
	managed_snapshot_pgids=()
	managed_snapshot_starts=()
	managed_snapshot_commands=()
	if [[ -n "$managed_child_log" && -e "$managed_child_log" ]]; then
    unlink "$managed_child_log"
  fi
  managed_child_log=""
	return "$child_status"
}

if [[ "${1:-}" == "--pid-reuse-negative" ]]; then
	reuse_test_dir="${TSURI_TITLE_EXTERIOR_PID_REUSE_TEST_DIR:-/private/tmp}"
	[[ -d "$reuse_test_dir" && ! -L "$reuse_test_dir" ]] || {
		echo "PID reuse fixture test directory must be a physical directory: $reuse_test_dir" >&2
		exit 125
	}
	reuse_marker="$(mktemp "$reuse_test_dir/tsuri_title_persist_pid_reuse_marker.XXXXXX")"
	reuse_pid_file="$(mktemp "$reuse_test_dir/tsuri_title_persist_pid_reuse_pid.XXXXXX")"
	reuse_script="$(mktemp "$reuse_test_dir/tsuri_title_persist_pid_reuse_script.XXXXXX")"
	reuse_identity_ready="$reuse_test_dir/tsuri_title_persist_pid_reuse_identity_ready"
	reuse_python_executable="$(python3 -c 'import sys; print(sys.executable)')"
	[[ -x "$reuse_python_executable" ]] || {
		echo "PID reuse fixture Python executable is unavailable" >&2
		exit 125
	}
	reuse_child_pid=""
	reuse_child_start=""
	reuse_child_command=""
	reuse_child_group=""
	reuse_child_parent=""
	reuse_early_term="${TSURI_TITLE_EXTERIOR_PID_REUSE_EARLY_TERM:-0}"
	cat >"$reuse_script" <<'PY'
import os
import signal
import sys
import time
from pathlib import Path

marker_path = Path(sys.argv[1])
pid_path = Path(sys.argv[2])
identity_ready_path = Path(sys.argv[3])
early_term = sys.argv[4] == "1"
signal.signal(signal.SIGTERM, signal.SIG_IGN)
signal.signal(signal.SIGINT, signal.SIG_IGN)
if early_term:
	# Exercise the PID-file-before-write window only after the parent has
	# atomically published its complete start/command/pgid/ppid snapshot.
	while not identity_ready_path.exists():
		time.sleep(0.01)
	os.kill(os.getppid(), signal.SIGTERM)
	time.sleep(0.2)
pid_path.write_text(f"{os.getpid()}\n", encoding="utf-8")
while True:
	with marker_path.open("a", encoding="utf-8") as marker:
		marker.write("marker")
		marker.flush()
	time.sleep(0.05)
PY
	cleanup_pid_reuse_fixture() {
		local exit_status="$?"
		local cleanup_failed=0 current_parent
		trap - EXIT
		trap '' INT TERM
		set +e
		if [[ -n "$reuse_child_pid" ]]; then
			current_parent="$(process_parent_id "$reuse_child_pid")"
			if [[ -n "$reuse_child_start" && "$(process_start_identity "$reuse_child_pid")" == "$reuse_child_start" && "$(process_command_identity "$reuse_child_pid")" == "$reuse_child_command" && "$(process_group_id "$reuse_child_pid")" == "$reuse_child_group" && ("$current_parent" == "$reuse_child_parent" || "$current_parent" == "1") ]]; then
				kill -KILL "$reuse_child_pid" 2>/dev/null || true
				wait "$reuse_child_pid" 2>/dev/null || true
			elif [[ -z "$reuse_child_start" ]] && ! kill -0 "$reuse_child_pid" 2>/dev/null; then
				:
			elif kill -0 "$reuse_child_pid" 2>/dev/null; then
				echo "PID reuse fixture could not verify the direct child identity; preserving test files" >&2
				cleanup_failed=1
			fi
		fi
		if [[ "$cleanup_failed" == "0" ]]; then
			for reuse_tmp in "$reuse_marker" "$reuse_pid_file" "$reuse_script" "$reuse_identity_ready"; do
				[[ -e "$reuse_tmp" && ! -L "$reuse_tmp" ]] && unlink "$reuse_tmp"
			done
		else
			exit_status=125
		fi
		trap - INT TERM
		exit "$exit_status"
	}
	trap cleanup_pid_reuse_fixture EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM
	# Hold signals during the only unsafe window: before the direct child has
	# a complete PID/start/command/pgid/ppid snapshot.
	trap '' INT TERM
	"$reuse_python_executable" "$reuse_script" "$reuse_marker" "$reuse_pid_file" "$reuse_identity_ready" "$reuse_early_term" &
	reuse_child_pid=$!
	reuse_child_start="$(process_start_identity "$reuse_child_pid")"
	reuse_child_command="$(process_command_identity "$reuse_child_pid")"
	reuse_child_group="$(process_group_id "$reuse_child_pid")"
	reuse_child_parent="$(process_parent_id "$reuse_child_pid")"
	[[ -n "$reuse_child_start" && -n "$reuse_child_command" && -n "$reuse_child_group" ]] || {
		echo "PID reuse fixture child identity was unavailable" >&2
		exit 1
	}
	trap 'exit 130' INT
	trap 'exit 143' TERM
	if [[ "$reuse_early_term" == "1" ]]; then
		[[ ! -e "$reuse_identity_ready" && ! -L "$reuse_identity_ready" ]] || {
			echo "PID reuse identity gate unexpectedly exists before snapshot" >&2
			exit 125
		}
		if ! (set -C; : >"$reuse_identity_ready") 2>/dev/null; then
			echo "PID reuse identity gate could not be published atomically" >&2
			exit 125
		fi
		while kill -0 "$reuse_child_pid" 2>/dev/null; do sleep 0.05; done
		echo "PID reuse identity negative early TERM unexpectedly returned" >&2
		exit 1
	fi
	for _attempt in $(seq 1 80); do
		[[ -s "$reuse_marker" && -s "$reuse_pid_file" ]] && break
		sleep 0.05
	done
	[[ "$(<"$reuse_pid_file")" == "$reuse_child_pid" ]] || {
		echo "PID reuse fixture PID file did not identify the direct child" >&2
		exit 1
	}
	reuse_marker_before="$(wc -c <"$reuse_marker" | tr -d ' ')"
	reuse_saved_start="$reuse_child_start"
	reuse_child_start="simulated-reused-pid-start"
	if [[ "$(process_start_identity "$reuse_child_pid")" == "$reuse_child_start" ]]; then
		echo "PID reuse negative fixture unexpectedly accepted the reused start identity" >&2
		exit 1
	fi
	sleep 0.2
	reuse_marker_after="$(wc -c <"$reuse_marker" | tr -d ' ')"
	if ! kill -0 "$reuse_child_pid" 2>/dev/null || [[ "$reuse_marker_after" -le "$reuse_marker_before" ]]; then
		echo "PID reuse negative fixture did not prove the reused PID was left alive" >&2
		exit 1
	fi
	reuse_child_start="$reuse_saved_start"
	[[ "$(process_start_identity "$reuse_child_pid")" == "$reuse_child_start" ]] || {
		echo "PID reuse fixture direct child start identity changed unexpectedly" >&2
		exit 1
	}
	kill -KILL "$reuse_child_pid" 2>/dev/null || true
	wait "$reuse_child_pid" 2>/dev/null || true
	if kill -0 "$reuse_child_pid" 2>/dev/null; then
		echo "PID reuse fixture left the owned direct child alive" >&2
		exit 1
	fi
	reuse_child_pid=""
	trap - EXIT INT TERM
	for reuse_tmp in "$reuse_marker" "$reuse_pid_file" "$reuse_script"; do
		[[ -e "$reuse_tmp" && ! -L "$reuse_tmp" ]] && unlink "$reuse_tmp"
	done
	echo "title_exterior_visual_qa_persist: PID reuse identity negative pass"
	exit 0
fi

cleanup_persist_qa() {
	local exit_status="$?"
	local restore_failed=0
	trap - EXIT
	trap '' INT TERM
	set +e
	if ! terminate_managed_child; then
		exit_status=125
	fi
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
	    if ! restore_persist_evidence; then
	      exit_status=125
	      restore_failed=1
	      echo "persist evidence restore failed; preserving recovery backup root: $persist_backup_root" >&2
	    fi
	fi
	if [[ "$restore_failed" != "1" && -n "$persist_backup_root" && -d "$persist_backup_root" ]]; then
		find "$persist_backup_root" -depth -delete
	fi
	release_title_exterior_evidence_lock
	trap - INT TERM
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
