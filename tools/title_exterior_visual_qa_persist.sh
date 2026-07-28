#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
source "$ROOT/tools/title_exterior_evidence_lock.sh"
boot_home=""
boot_output=""
boot_log=""
persist_backup_root=""
persist_backup_ready=0
persist_committed=0
persist_backup_parent=""
managed_child_pid=""
managed_child_start=""
managed_child_parent=""
managed_child_group=""
managed_child_command=""
managed_snapshot_pids=()
managed_snapshot_ppids=()
managed_snapshot_pgids=()
managed_snapshot_starts=()
managed_snapshot_commands=()
managed_snapshot_lease_derived=()
managed_signal_pids=()
managed_signal_starts=()
managed_signal_phases=()
managed_trace_pids=()
managed_trace_starts=()
managed_trace_phases=()
managed_test_signal_trace_path=""
managed_child_log=""
managed_handoff_record=""
managed_handoff_root=""
managed_lease_path=""
managed_lease_identity=""
managed_lease_holder_pids=""
managed_direct_root_fixture=0
PERSIST_RUNNER_TERM_GRACE_SECONDS=4
PERSIST_RUNNER_CLEANUP_WAIT_ATTEMPTS=120
managed_spawn_in_progress=0
managed_clear_in_progress=0
managed_signal_pending=0
managed_cleanup_failure=0
managed_wait_in_progress=0
managed_cleanup_required=0
managed_late_unverified=0
managed_late_unverified_pids=()
managed_test_shell_exec=0
managed_test_force_reservation_failure=0
managed_test_empty_snapshot=0
managed_test_runner_pid_record=""
managed_test_reservation_failure_ack=""
managed_test_reservation_failure_gate=""
managed_test_exec_gate=""
managed_test_reservation_ack=""
managed_test_exec_observed=""
managed_test_handoff_root_record=""
managed_test_runner_identity_record=""
managed_test_emergency_runner_kill_record=""
managed_test_emergency_runner_wait_record=""
managed_test_emergency_holder_kill_record=""
managed_test_reservation_holder_ready=""
managed_test_emergency_runner_attempts=""
managed_test_emergency_holder_attempts=""
managed_test_clear_delete_failure=0
managed_test_clear_delete_observed=""
managed_test_outer_wait_record=""
managed_test_force_signal_failure=0
managed_test_final_reclass_failure=0
restore_barrier_marker_created=0
restore_barrier_marker_inode=""
restore_barrier_marker_owner=""
restore_barrier_marker_content=""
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

early_cleanup_persist() {
	local exit_status="${1:-$?}"
	local process_cleanup_status=0
	if [[ "$managed_test_force_signal_failure" == "1" ]]; then
		managed_signal_pending="$exit_status"
		managed_cleanup_failure=1
		return 0
	fi
	if [[ "$managed_spawn_in_progress" == "1" ]]; then
		[[ "$managed_signal_pending" == "0" ]] && managed_signal_pending="$exit_status"
		return 0
	fi
	trap - EXIT HUP INT TERM
  if [[ -n "$managed_child_pid" || -n "$managed_lease_path" ]]; then
    set +e
    terminate_managed_child
    process_cleanup_status=$?
    set -e
    if [[ "$process_cleanup_status" != "0" ]]; then
      echo "persist early cleanup failed; preserving process recovery state" >&2
      exit 125
    fi
  fi
  if [[ -n "$managed_test_signal_trace_path" ]]; then
    if ! write_managed_signal_trace; then
      echo "persist signal trace could not be recorded" >&2
      exit 125
    fi
  fi
  if [[ -n "$managed_child_log" && -e "$managed_child_log" && ! -L "$managed_child_log" ]]; then
    unlink "$managed_child_log"
  fi
  if [[ -n "$managed_handoff_record" && -e "$managed_handoff_record" && ! -L "$managed_handoff_record" ]]; then
    unlink "$managed_handoff_record"
  fi
  if [[ -n "$managed_lease_path" && -e "$managed_lease_path" && ! -L "$managed_lease_path" ]]; then
    unlink "$managed_lease_path"
  fi
  if [[ -n "$managed_handoff_root" && -d "$managed_handoff_root" && ! -L "$managed_handoff_root" ]]; then
    find "$managed_handoff_root" -depth -delete
  fi
  for _early_path in "$boot_output" "$boot_log"; do
    if [[ -n "${_early_path:-}" && -e "$_early_path" && ! -L "$_early_path" ]]; then
      unlink "$_early_path"
    fi
  done
  if [[ -n "$boot_home" && -d "$boot_home" && ! -L "$boot_home" ]]; then
    find "$boot_home" -depth -delete
  fi
  exit "$exit_status"
}
trap 'early_cleanup_persist 129' HUP
trap 'early_cleanup_persist 130' INT
trap 'early_cleanup_persist 143' TERM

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

validate_owned_fixture_root() {
  local requested="$1" canonical
  [[ -n "$requested" && -d "$requested" && ! -L "$requested" ]] || return 1
  canonical="$(cd "$requested" 2>/dev/null && pwd -P)" || return 1
  [[ "$requested" == "$canonical" ]] || return 1
  case "$canonical" in
    /private/tmp/tsuri_title_*) ;;
    *) return 1 ;;
  esac
  [[ "$(dirname "$canonical")" == "/private/tmp" ]] || return 1
  [[ "$(stat -f '%Su' "$canonical" 2>/dev/null || true)" == "$(id -un)" ]]
}

create_owned_fixture_file() {
  local path="$1" content="$2"
  python3 - "$path" "$content" <<'PY'
import os
import sys

path, content = sys.argv[1:]
parent, name = os.path.split(path)
if not parent or not name or name in {'.', '..'} or '/' in name:
    raise SystemExit("fixture file must use a simple basename")
directory_flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
directory_fd = os.open(parent, directory_flags)
try:
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
    file_fd = os.open(name, flags, 0o600, dir_fd=directory_fd)
    try:
        os.write(file_fd, (content + "\n").encode())
    finally:
        os.close(file_fd)
finally:
    os.close(directory_fd)
PY
}

write_owned_fixture_file() {
  local path="$1" content="$2"
  python3 - "$path" "$content" <<'PY'
import os
import sys

path, content = sys.argv[1:]
parent, name = os.path.split(path)
directory_fd = os.open(parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0))
try:
    file_fd = os.open(name, os.O_WRONLY | os.O_TRUNC | getattr(os, "O_NOFOLLOW", 0), dir_fd=directory_fd)
    try:
        os.write(file_fd, (content + "\n").encode())
    finally:
        os.close(file_fd)
finally:
    os.close(directory_fd)
PY
}

append_owned_fixture_record() {
  local path="$1" content="$2" root="${TSURI_PERSIST_CONTRACT_ROOT:-}"
  validate_owned_fixture_root "$root" || {
    echo "persist child log record requires an owned physical contract root" >&2
    return 125
  }
  python3 - "$path" "$root" "$content" <<'PY'
import os
import sys

path, root, content = sys.argv[1:]
parent, name = os.path.split(path)
if parent != root or not name or name in {'.', '..'} or '/' in name:
    raise SystemExit("persist child log record must be a direct child simple basename")
if os.path.islink(path):
    raise SystemExit("persist child log record cannot be a symlink")
directory_fd = os.open(parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0))
try:
    flags = os.O_WRONLY | os.O_CREAT | os.O_APPEND | getattr(os, "O_NOFOLLOW", 0)
    file_fd = os.open(name, flags, 0o600, dir_fd=directory_fd)
    try:
        os.write(file_fd, (content + "\n").encode())
    finally:
        os.close(file_fd)
finally:
    os.close(directory_fd)
PY
}

validate_restore_barrier_files() {
  local root marker gate marker_parent gate_parent marker_base gate_base root_canonical
  root="${TSURI_PERSIST_CONTRACT_ROOT:-}"
  marker="${TSURI_PERSIST_CONTRACT_RESTORE_MARKER:-}"
  gate="${TSURI_PERSIST_CONTRACT_RESTORE_GATE:-}"
  [[ -n "$root" && -d "$root" && ! -L "$root" ]] || {
    echo "persist restore barrier requires an owned physical contract root" >&2
    return 1
  }
  root_canonical="$(cd "$root" && pwd -P)" || return 1
  [[ "$root" == "$root_canonical" ]] || { echo "persist restore barrier root must be a physical path" >&2; return 1; }
  root="$root_canonical"
  case "$root" in /private/tmp/tsuri_title_*) ;; *) echo "persist restore barrier root is outside private tmp" >&2; return 1;; esac
  [[ "$(dirname "$root")" == "/private/tmp" ]] || return 1
  [[ "$(stat -f '%Su' "$root")" == "$(id -un)" ]] || return 1
  marker_parent="$(cd "$(dirname "$marker")" 2>/dev/null && pwd -P)" || return 1
  gate_parent="$(cd "$(dirname "$gate")" 2>/dev/null && pwd -P)" || return 1
  [[ "$marker_parent" == "$root" && "$gate_parent" == "$root" && "$(dirname "$marker")" == "$root" && "$(dirname "$gate")" == "$root" ]] || {
    echo "persist restore barrier marker/gate must be direct children of its contract root" >&2
    return 1
  }
  marker_base="$(basename "$marker")"
  gate_base="$(basename "$gate")"
  [[ "$marker_base" =~ ^[A-Za-z0-9._-]+$ && "$gate_base" =~ ^[A-Za-z0-9._-]+$ ]] || {
    echo "persist restore barrier marker/gate must use simple basenames" >&2
    return 1
  }
  [[ ! -e "$marker" && ! -L "$marker" && -f "$gate" && ! -L "$gate" ]] || {
    echo "persist restore barrier marker/gate must have safe initial state" >&2
    return 1
  }
  TSURI_PERSIST_CONTRACT_ROOT="$root"
  barrier_marker="$marker"
  barrier_gate="$gate"
}

create_restore_barrier_marker() {
  local marker_tmp
  validate_restore_barrier_files || return 1
  marker_tmp="$(mktemp "$TSURI_PERSIST_CONTRACT_ROOT/.u04_restore_barrier_marker.XXXXXX")" || return 1
  printf '%s\n' "$$" >"$marker_tmp" || { unlink "$marker_tmp"; return 1; }
  if ! ln "$marker_tmp" "$barrier_marker"; then
    unlink "$marker_tmp"
    echo "persist restore barrier marker was created concurrently" >&2
    return 1
  fi
  unlink "$marker_tmp"
  restore_barrier_marker_created=1
  restore_barrier_marker_inode="$(stat -f '%d:%i' "$barrier_marker")"
  restore_barrier_marker_owner="$(stat -f '%Su' "$barrier_marker")"
  restore_barrier_marker_content="$$"
}

atomic_replace_persist_locked() {
  local source_path="$1" target_path="$2" gate_path="${3:-}" helper="$ROOT/tools/title_exterior_atomic_publish.py"
  local -a args=(replace
    --source "$source_path" --target "$target_path"
    --lock-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR"
    --token-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_TOKEN_FILE"
    --mutex-path "$TITLE_EXTERIOR_EVIDENCE_LOCK_MUTEX_PATH"
    --expected-pid "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_PID"
    --expected-token "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN"
    --expected-inode "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_INODE"
    --expected-token-inode "$TITLE_EXTERIOR_EVIDENCE_LOCK_SNAPSHOT_TOKEN_INODE")
  if [[ -n "$gate_path" ]]; then
    args+=(--gate "$gate_path")
  fi
  python3 "$helper" "${args[@]}"
}

cleanup_restore_barrier_marker() {
  [[ "$restore_barrier_marker_created" == "1" && -n "${barrier_marker:-}" ]] || return 0
  if python3 - "$barrier_marker" "$restore_barrier_marker_inode" "$restore_barrier_marker_owner" "$restore_barrier_marker_content" <<'PY'
import os
import pwd
import sys

path, expected_dev_inode, expected_owner, expected_content = sys.argv[1:]
parent, name = os.path.split(path)
directory_flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
try:
    directory_fd = os.open(parent, directory_flags)
    try:
        file_flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
        file_fd = os.open(name, file_flags, dir_fd=directory_fd)
        try:
            stat_result = os.fstat(file_fd)
            content = os.read(file_fd, 1 << 20)
            if f"{stat_result.st_dev}:{stat_result.st_ino}" != expected_dev_inode or pwd.getpwuid(stat_result.st_uid).pw_name != expected_owner or content != (expected_content + "\n").encode():
                raise RuntimeError("restore barrier marker identity/content mismatch")
        finally:
            os.close(file_fd)
        quarantine = f".{name}.owned.{os.getpid()}"
        os.mkdir(os.path.join(parent, quarantine), 0o700)
        quarantine_fd = os.open(os.path.join(parent, quarantine), os.O_RDONLY | getattr(os, "O_DIRECTORY", 0), dir_fd=directory_fd)
        try:
            os.rename(name, "marker", src_dir_fd=directory_fd, dst_dir_fd=quarantine_fd)
            moved_fd = os.open("marker", file_flags, dir_fd=quarantine_fd)
            try:
                quarantine_stat = os.fstat(moved_fd)
                quarantine_content = os.read(moved_fd, 1 << 20)
                if (f"{quarantine_stat.st_dev}:{quarantine_stat.st_ino}" != expected_dev_inode
                        or pwd.getpwuid(quarantine_stat.st_uid).pw_name != expected_owner
                        or quarantine_content != (expected_content + "\n").encode()):
                    raise RuntimeError("restore barrier marker quarantine identity/content changed")
            finally:
                os.close(moved_fd)
            os.unlink("marker", dir_fd=quarantine_fd)
        finally:
            os.close(quarantine_fd)
        os.rmdir(os.path.join(parent, quarantine))
    finally:
        os.close(directory_fd)
except (OSError, RuntimeError) as error:
    print(f"safe restore barrier marker cleanup refused: {error}", file=sys.stderr)
    raise SystemExit(1)
PY
  then
    restore_barrier_marker_created=0
  else
    echo "persist restore barrier marker ownership changed; preserving it: $barrier_marker" >&2
    return 1
  fi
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
  local target target_dir target_base backup_path restore_tmp recovery_tmp barrier_gate=""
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
	barrier_gate=""
	if [[ "${TSURI_PERSIST_CONTRACT_MODE:-}" == "restore_barrier" && "$target" == "${persist_tracked_paths[0]}" ]]; then
		create_restore_barrier_marker || return 1
		barrier_gate="${TSURI_PERSIST_CONTRACT_RESTORE_GATE:-}"
	fi
	if ! lock_matches_snapshot; then
      mkdir -p "$persist_backup_root/recovery"
      recovery_tmp="$persist_backup_root/recovery/${target_base}.$$.restore"
      if ! mv -f "$restore_tmp" "$recovery_tmp"; then
        echo "persist evidence restore could not retain staged recovery copy: $target" >&2
        return 1
      fi
		echo "persist evidence restore refused immediately before replace; retained staged recovery: $recovery_tmp" >&2
		return 1
	fi
	if [[ "$target" == "${persist_tracked_paths[0]}" && -n "${TSURI_TITLE_EXTERIOR_PERSIST_RESTORE_AFTER_CHECK_MARKER:-}" ]]; then
		title_exterior_prepare_barrier_marker "$TSURI_TITLE_EXTERIOR_PERSIST_RESTORE_AFTER_CHECK_MARKER" "${TSURI_TITLE_EXTERIOR_PERSIST_RESTORE_AFTER_CHECK_GATE:-}" || return 1
		barrier_gate="${TSURI_TITLE_EXTERIOR_PERSIST_RESTORE_AFTER_CHECK_GATE:-}"
	fi
	if ! atomic_replace_persist_locked "$restore_tmp" "$target" "$barrier_gate"; then
		mkdir -p "$persist_backup_root/recovery"
		recovery_tmp="$persist_backup_root/recovery/${target_base}.$$.restore"
		if ! mv -f "$restore_tmp" "$recovery_tmp"; then
			echo "persist evidence restore could not retain staged recovery copy at atomic boundary: $target" >&2
			return 1
		fi
		if [[ "$target" == "${persist_tracked_paths[0]}" && -n "${TSURI_TITLE_EXTERIOR_PERSIST_RESTORE_AFTER_CHECK_MARKER:-}" ]]; then
			title_exterior_remove_barrier_marker "$TSURI_TITLE_EXTERIOR_PERSIST_RESTORE_AFTER_CHECK_MARKER" || true
		fi
		if [[ "$target" == "${persist_tracked_paths[0]}" && "${TSURI_PERSIST_CONTRACT_MODE:-}" == "restore_barrier" ]]; then
			cleanup_restore_barrier_marker || true
		fi
		echo "persist evidence restore refused at atomic replace boundary; retained staged recovery: $recovery_tmp" >&2
		return 1
	fi
	if [[ "$target" == "${persist_tracked_paths[0]}" && -n "${TSURI_TITLE_EXTERIOR_PERSIST_RESTORE_AFTER_CHECK_MARKER:-}" ]]; then
		title_exterior_remove_barrier_marker "$TSURI_TITLE_EXTERIOR_PERSIST_RESTORE_AFTER_CHECK_MARKER" || return 1
	fi
	if [[ "$target" == "${persist_tracked_paths[0]}" && "${TSURI_PERSIST_CONTRACT_MODE:-}" == "restore_barrier" ]]; then
		cleanup_restore_barrier_marker || return 1
	fi
  done
}

process_start_identity() {
	local pid="$1"
	# ps uses two spaces for a single-digit day on Darwin. Collapse whitespace
	# consistently at both reservation and revalidation boundaries.
	ps -o lstart= -p "$pid" 2>/dev/null | awk '{$1=$1; print}' || true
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

# Classify a saved pair without using numeric PID liveness as proof. Gone,
# zombie, or a different start identity is retired; a live process whose start
# identity is unchanged remains owned even if its PGID changed. The bounded
# loop is also the only precondition for a direct-child wait after KILL.
managed_identity_pair_retired() {
	local pid="$1" saved_start="$2" saved_group="$3" current_start process_state
	[[ "$pid" =~ ^[0-9]+$ && -n "$saved_start" && "$saved_group" =~ ^[0-9]+$ ]] || return 1
	for _managed_pair_attempt in $(seq 1 80); do
		if ! kill -0 "$pid" 2>/dev/null; then
			return 0
		fi
		process_state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
		[[ "$process_state" == Z* ]] && return 0
		current_start="$(process_start_identity "$pid")"
		[[ -n "$current_start" ]] || return 1
		[[ "$current_start" == "$saved_start" ]] || return 0
		sleep 0.01
	done
	return 1
}

record_owned_process_identity() {
	local pid_file="$1" identity_file="$2" pid start parent group state
	[[ -s "$pid_file" ]] || return 1
	pid="$(<"$pid_file")"
	[[ "$pid" =~ ^[0-9]+$ ]] || return 1
	kill -0 "$pid" 2>/dev/null || return 1
	state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
	[[ -n "$state" && "$state" != Z* ]] || return 1
	start="$(process_start_identity "$pid")"
	parent="$(process_parent_id "$pid")"
	group="$(process_group_id "$pid")"
	[[ -n "$start" && "$parent" =~ ^[0-9]+$ && "$group" =~ ^[0-9]+$ ]] || return 1
	write_owned_fixture_file "$identity_file" "$pid|$start|$parent|$group"
}

create_managed_lease() {
	local lease_path="$1"
	managed_lease_identity="$(python3 - "$lease_path" <<'PY'
import os
import stat
import sys

path = sys.argv[1]
flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
fd = os.open(path, flags, 0o600)
try:
    value = os.fstat(fd)
    if value.st_uid != os.getuid() or not stat.S_ISREG(value.st_mode):
        raise SystemExit(125)
    print(f"{value.st_dev}:{value.st_ino}")
finally:
    os.close(fd)
PY
  )" || return 1
  [[ "$managed_lease_identity" =~ ^[0-9]+:[0-9]+$ ]]
}

scan_managed_lease_holders() {
	[[ -n "$managed_lease_path" && -n "$managed_lease_identity" ]] || return 125
	python3 "$ROOT/tools/export_command_runner.py" lease-holders \
		--path "$managed_lease_path" --identity "$managed_lease_identity"
}

managed_lease_holder_list_contains() {
	local sought_pid="$1" holder
	while IFS= read -r holder; do
		[[ "$holder" == "$sought_pid" ]] && return 0
	done <<<"$managed_lease_holder_pids"
	return 1
}

collect_managed_lease_processes() {
	local holder existing_index
	managed_lease_holder_pids="$(scan_managed_lease_holders)" || return 125
	while IFS= read -r holder; do
		[[ "$holder" =~ ^[0-9]+$ ]] || continue
		[[ "$holder" == "$$" || "$holder" == "$managed_child_pid" ]] && continue
		snapshot_managed_process "$holder"
		existing_index="$(snapshot_index_for_pid "$holder" || true)"
		if [[ ! "$existing_index" =~ ^[0-9]+$ ]]; then
			kill -0 "$holder" 2>/dev/null || continue
			return 125
		fi
		managed_snapshot_lease_derived[$existing_index]=1
	done <<<"$managed_lease_holder_pids"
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
	managed_snapshot_lease_derived+=("0")
}

reset_managed_snapshot_registry() {
	managed_snapshot_pids=()
	managed_snapshot_ppids=()
	managed_snapshot_pgids=()
	managed_snapshot_starts=()
	managed_snapshot_commands=()
	managed_snapshot_lease_derived=()
}

reset_managed_signal_ledger() {
	managed_signal_pids=()
	managed_signal_starts=()
	managed_signal_phases=()
}

reset_managed_signal_trace() {
	managed_trace_pids=()
	managed_trace_starts=()
	managed_trace_phases=()
}

mark_managed_cleanup_failure() {
	managed_cleanup_failure=1
	return 1
}

managed_signal_ledger_contains() {
	local phase="$1" pid="$2" start="$3" index
	for index in "${!managed_signal_pids[@]}"; do
		if [[ "${managed_signal_phases[$index]}" == "$phase" && "${managed_signal_pids[$index]}" == "$pid" && "${managed_signal_starts[$index]}" == "$start" ]]; then
			return 0
		fi
	done
	return 1
}

managed_signal_ledger_register() {
	local phase="$1" pid="$2" start="$3"
	managed_signal_phases+=("$phase")
	managed_signal_pids+=("$pid")
	managed_signal_starts+=("$start")
}

managed_signal_trace_record() {
	local phase="$1" pid="$2" start="$3"
	managed_trace_phases+=("$phase")
	managed_trace_pids+=("$pid")
	managed_trace_starts+=("$start")
}

write_managed_signal_trace() {
	local trace_path="$managed_test_signal_trace_path" trace="" index
	[[ -n "$trace_path" ]] || return 0
	for index in "${!managed_trace_pids[@]}"; do
		trace+="${managed_trace_phases[$index]}|${managed_trace_pids[$index]}|${managed_trace_starts[$index]}"$'\n'
	done
	[[ -n "$trace" ]] || trace="empty"
	write_owned_fixture_file "$trace_path" "${trace%$'\n'}"
}

collect_managed_descendants() {
	local parent child
	local -a frontier=()
	reset_managed_snapshot_registry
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

collect_managed_late_descendants() {
	local pid group current_shell_group existing_index
	local -a groups=()
	managed_late_unverified=0
	managed_late_unverified_pids=()
	[[ -n "$managed_child_pid" ]] || return 0
	# export_command_runner starts the actual command in a new session, but the
	# runner supervisor itself inherits this wrapper's PGID. Never scan that
	# shared group: it contains the wrapper and parallel sibling runs, not owned
	# late descendants. The command/session PGIDs saved below remain eligible.
	current_shell_group="$(process_group_id "$$")"
	for group in "$managed_child_group" "${managed_snapshot_pgids[@]-}"; do
		[[ "$group" =~ ^[0-9]+$ ]] || continue
		[[ -n "$current_shell_group" && "$group" == "$current_shell_group" ]] && continue
		case " ${groups[*]-} " in *" $group "*) continue;; esac
		groups+=("$group")
		while read -r pid; do
			[[ "$pid" =~ ^[0-9]+$ ]] || continue
			# The managed runner can share the wrapper's process group.  Only
			# adopt processes that are still descendants of the managed child;
			# wrapper/ancestor PIDs are never owned by this cleanup.
			if lock_owner_is_process_ancestor "$pid"; then
				continue
			fi
			existing_index="$(snapshot_index_for_pid "$pid" || true)"
			if [[ "$existing_index" =~ ^[0-9]+$ ]]; then
				if snapshot_process_identity_is_owned "$existing_index"; then
					continue
				fi
				if managed_runner_live "$pid"; then
					managed_late_unverified=1
					managed_late_unverified_pids+=("$pid")
				fi
				continue
			fi
			# A process group is not an ownership boundary: unrelated processes
			# can join a permitted command session PGID. Only adopt the managed
			# runner itself or a process whose live PPID chain reaches it. A live
			# non-zombie process without that proof is never signaled, but it must
			# fail closed and retain recovery state rather than being skipped.
			if [[ "$pid" != "$managed_child_pid" ]] && ! process_descends_from_managed_child "$pid"; then
				if managed_runner_live "$pid"; then
					managed_late_unverified=1
					managed_late_unverified_pids+=("$pid")
				fi
				continue
			fi
			snapshot_managed_process "$pid"
		done < <(ps -axo pid=,pgid= | awk -v group="$group" '$2 == group {print $1}')
		# The runner normally shares the wrapper's process group. Do not adopt
		# the wrapper or any of its ancestors merely because they have the same
		# PGID; they are never managed descendants and must not affect cleanup.
	done
	if [[ "$managed_late_unverified" == "1" ]]; then
		echo "persist cleanup found live same-PGID process without managed-child ancestry; refusing signal: ${managed_late_unverified_pids[*]}" >&2
		return 2
	fi
}

process_descends_from_managed_child() {
	local pid="$1" current="$1" parent current_index depth=0
	[[ "$current" =~ ^[0-9]+$ && "$managed_child_pid" =~ ^[0-9]+$ ]] || return 1
	while [[ "$current" =~ ^[0-9]+$ && "$depth" -lt 64 ]]; do
		current_index="$(snapshot_index_for_pid "$current" || true)"
		if [[ "$current_index" =~ ^[0-9]+$ ]]; then
			# Every saved node in the live chain must still match its saved
			# start, PGID, PPID and command.  A numeric PPID chain alone is not
			# an ownership proof after PID reuse or executable replacement.
			snapshot_basic_identity_is_owned "$current_index" || return 1
			[[ "$current" == "$managed_child_pid" ]] && return 0
		fi
		parent="$(process_parent_id "$current")"
		[[ "$parent" =~ ^[0-9]+$ && "$parent" != "$current" && "$parent" != "1" ]] || return 1
		current="$parent"
		depth=$((depth + 1))
	done
	return 1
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
	# The outer runner may legitimately cross shell -> exec Python without
	# changing its PID, PPID, or PGID. Its command is diagnostic only; descendants
	# still retain the stronger command identity check below.
	if [[ "$pid" != "$managed_child_pid" ]]; then
		[[ -n "$current_command" && "$current_command" == "${managed_snapshot_commands[$index]}" ]] || return 1
	fi
	[[ "$current_group" == "$expected_group" ]] || return 1
}

# A child that has already been reparented to launchd no longer has live
# ancestors to inspect. Its saved PID chain must still terminate at the
# managed outer runner; the child's own start/command/group identity is the
# only live-process proof required in that case.
snapshot_saved_chain_reaches_root() {
	local index="$1" current_index="$1" parent parent_index root_index depth=0
	root_index="$(snapshot_index_for_pid "$managed_child_pid" || true)"
	[[ "$root_index" =~ ^[0-9]+$ ]] || return 1
	while [[ "$current_index" =~ ^[0-9]+$ && "$current_index" != "$root_index" && "$depth" -lt 64 ]]; do
		parent="${managed_snapshot_ppids[$current_index]}"
		parent_index="$(snapshot_index_for_pid "$parent" || true)"
		[[ "$parent_index" =~ ^[0-9]+$ ]] || return 1
		current_index="$parent_index"
		depth=$((depth + 1))
	done
	[[ "$current_index" == "$root_index" ]]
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
	if [[ "$pid" == "$managed_child_pid" ]]; then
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

managed_lease_snapshot_is_owned() {
	local index="$1" pid current_start current_parent current_group current_command
	pid="${managed_snapshot_pids[$index]}"
	current_start="$(process_start_identity "$pid")"
	current_parent="$(process_parent_id "$pid")"
	current_group="$(process_group_id "$pid")"
	current_command="$(process_command_identity "$pid")"
	[[ -n "$current_start" && "$current_start" == "${managed_snapshot_starts[$index]}" && -n "$current_command" && "$current_command" == "${managed_snapshot_commands[$index]}" && "$current_group" == "${managed_snapshot_pgids[$index]}" && ( "$current_parent" == "${managed_snapshot_ppids[$index]}" || "$current_parent" == "1" ) ]] || return 1
	# This is deliberately the final ownership check before a lease-derived
	# syscall. A cached holder list is never sufficient after the identity read.
	managed_lease_holder_pids="$(scan_managed_lease_holders)" || return 1
	managed_lease_holder_list_contains "$pid"
}

snapshot_process_identity_is_owned() {
	local index="$1" pid current_parent expected_parent
	pid="${managed_snapshot_pids[$index]}"
	if [[ "${managed_snapshot_lease_derived[$index]:-0}" == "1" ]]; then
		managed_lease_snapshot_is_owned "$index"
		return
	fi
	snapshot_basic_identity_is_owned "$index" || return 1
	current_parent="$(process_parent_id "$pid")"
	expected_parent="${managed_snapshot_ppids[$index]}"
	if [[ "$pid" == "$managed_child_pid" ]]; then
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
	local index pid cleanup_status=0
	if [[ -n "$managed_lease_path" ]]; then
		managed_lease_holder_pids="$(scan_managed_lease_holders)" || return 1
	fi
	# Descendants first; no PGID-wide fallback is permitted after the grace.
	for ((index=${#managed_snapshot_pids[@]} - 1; index >= 0; index--)); do
		pid="${managed_snapshot_pids[$index]}"
		[[ "$pid" == "$managed_child_pid" ]] && continue
		signal_verified_snapshot_process_once KILL "$index" || cleanup_status=1
	done
	return "$cleanup_status"
}

wait_managed_descendants_after_kill() {
	local attempt index state descendants_live
	for attempt in $(seq 1 40); do
		descendants_live=0
		for index in "${!managed_snapshot_pids[@]}"; do
			[[ "${managed_snapshot_pids[$index]}" == "$managed_child_pid" ]] && continue
			managed_process_identity_state "$index"
			state="$?"
			case "$state" in
				0) descendants_live=1;;
				1) ;;
				*) mark_managed_cleanup_failure
					return 1;;
			esac
		done
		[[ "$descendants_live" == "0" ]] && return 0
		sleep 0.05
	done
	mark_managed_cleanup_failure
	return 1
}

wait_managed_outer_after_kill() {
	local attempt state
	[[ "$managed_child_pid" =~ ^[0-9]+$ ]] || {
		mark_managed_cleanup_failure
		return 1
	}
	for attempt in $(seq 1 40); do
		managed_runner_identity_state "$managed_child_pid"
		state="$?"
		case "$state" in
			1|3)
				wait "$managed_child_pid" 2>/dev/null || true
				if [[ -n "$managed_test_outer_wait_record" ]]; then
					write_owned_fixture_file "$managed_test_outer_wait_record" "waited" || {
						mark_managed_cleanup_failure
						return 1
					}
				fi
				return 0
				;;
			0) sleep 0.05;;
			*)
				mark_managed_cleanup_failure
				return 1
				;;
		esac
	done
	mark_managed_cleanup_failure
	return 1
}

managed_process_identity_state() {
	local index="$1" pid process_state
	pid="${managed_snapshot_pids[$index]}"
	if ! kill -0 "$pid" 2>/dev/null; then
		return 1
	fi
	process_state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
	[[ "$process_state" == Z* ]] && return 1
	if snapshot_process_identity_is_owned "$index"; then
		return 0
	fi
	# ps/ancestry reads can race with a short-lived child exiting. Recheck the
	# process after the failed identity read; only a confirmed gone/zombie PID
	# is gone. A live non-zombie mismatch remains state=2 and is never killed.
	if ! kill -0 "$pid" 2>/dev/null; then
		return 1
	fi
	process_state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
	if [[ "$process_state" == Z* ]]; then
		return 1
	fi
	return 2
}

# 0=verified alive, 1=all gone, 2=live but identity unverifiable.  The third
# state is deliberately not treated as gone: cleanup must fail closed and
# preserve recovery material rather than silently leaving an unknown process.
managed_process_tree_state() {
	local index identity_state saw_verified=1
	if [[ -n "$managed_lease_path" ]]; then
		managed_lease_holder_pids="$(scan_managed_lease_holders)" || return 2
	fi
	for index in "${!managed_snapshot_pids[@]}"; do
		if managed_process_identity_state "$index"; then
			saw_verified=0
		else
			identity_state=$?
			[[ "$identity_state" == "1" ]] || return 2
		fi
	done
	[[ "$saw_verified" == "0" ]] && return 0
	return 1
}

managed_process_tree_alive() {
	managed_process_tree_state
}

clear_managed_child_state() {
	if [[ -n "$managed_child_log" && ( -e "$managed_child_log" || -L "$managed_child_log" ) ]]; then
		[[ ! -L "$managed_child_log" ]] || return 1
		unlink "$managed_child_log" || return 1
		[[ ! -e "$managed_child_log" && ! -L "$managed_child_log" ]] || return 1
		if [[ "$managed_test_clear_delete_failure" == "1" ]]; then
			if [[ -n "$managed_test_clear_delete_observed" ]]; then
				write_owned_fixture_file "$managed_test_clear_delete_observed" "injected-delete-failure" || return 1
			fi
			return 1
		fi
	fi
	if [[ -n "$managed_handoff_record" && ( -e "$managed_handoff_record" || -L "$managed_handoff_record" ) ]]; then
		[[ ! -L "$managed_handoff_record" ]] || return 1
		unlink "$managed_handoff_record" || return 1
		[[ ! -e "$managed_handoff_record" && ! -L "$managed_handoff_record" ]] || return 1
	fi
	if [[ -n "$managed_lease_path" && ( -e "$managed_lease_path" || -L "$managed_lease_path" ) ]]; then
		[[ ! -L "$managed_lease_path" ]] || return 1
		unlink "$managed_lease_path" || return 1
		[[ ! -e "$managed_lease_path" && ! -L "$managed_lease_path" ]] || return 1
	fi
	if [[ -n "$managed_handoff_root" && ( -e "$managed_handoff_root" || -L "$managed_handoff_root" ) ]]; then
		[[ -d "$managed_handoff_root" && ! -L "$managed_handoff_root" ]] || return 1
		find "$managed_handoff_root" -depth -delete || return 1
		[[ ! -e "$managed_handoff_root" && ! -L "$managed_handoff_root" ]] || return 1
	fi
	managed_child_pid=""
	managed_child_start=""
	managed_child_parent=""
	managed_child_group=""
	managed_child_command=""
	managed_snapshot_pids=()
	managed_snapshot_ppids=()
	managed_snapshot_pgids=()
	managed_snapshot_starts=()
	managed_snapshot_commands=()
	managed_snapshot_lease_derived=()
	managed_child_log=""
	managed_handoff_record=""
	managed_handoff_root=""
	managed_lease_path=""
	managed_lease_identity=""
	managed_lease_holder_pids=""
	managed_late_unverified=0
	managed_late_unverified_pids=()
	reset_managed_signal_ledger
}

managed_runner_identity_matches() {
	local pid="$1"
	if managed_runner_identity_state "$pid"; then
		return 0
	fi
	return 1
}

managed_runner_identity_state() {
	local pid="$1" current_start current_group current_parent process_state
	[[ "$pid" =~ ^[0-9]+$ && "$pid" == "$managed_child_pid" ]] || return 2
	if ! kill -0 "$pid" 2>/dev/null; then
		return 1
	fi
	process_state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
	[[ -n "$process_state" ]] || {
		kill -0 "$pid" 2>/dev/null || return 1
		return 2
	}
	[[ "$process_state" == Z* ]] && return 3
	current_start="$(process_start_identity "$pid")"
	current_group="$(process_group_id "$pid")"
	current_parent="$(process_parent_id "$pid")"
	if [[ -n "$current_start" && -n "$current_group" && -n "$current_parent" && "$current_start" == "$managed_child_start" && "$current_group" == "$managed_child_group" && "$current_parent" == "$managed_child_parent" ]]; then
		return 0
	fi
	# A process can disappear between the single ps snapshot and the comparison.
	# Reconfirm absence/zombie before calling it a live identity mismatch.
	if ! kill -0 "$pid" 2>/dev/null; then
		return 1
	fi
	process_state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
	[[ "$process_state" == Z* ]] && return 3
	[[ -n "$process_state" ]] || return 2
	return 2
}

managed_runner_live() {
	local pid="$1" process_state
	kill -0 "$pid" 2>/dev/null || return 1
	process_state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
	[[ -n "$process_state" && "$process_state" != Z* ]]
}

signal_verified_outer_runner_once() {
	local signum="$1" phase state pid start recheck_state
	case "$signum" in
		TERM) phase=TERM;;
		KILL) phase=KILL;;
		*) mark_managed_cleanup_failure
			return 1;;
	esac
	pid="$managed_child_pid"
	start="$managed_child_start"
	[[ "$pid" =~ ^[0-9]+$ && -n "$start" ]] || {
		mark_managed_cleanup_failure
		return 1
	}
	managed_runner_identity_state "$pid"
	state=$?
	case "$state" in
		1|3) return 0;;
		0) ;;
		*) mark_managed_cleanup_failure
			return 1;;
	esac
	if managed_signal_ledger_contains "$phase" "$pid" "$start"; then
		managed_runner_identity_state "$pid"
		recheck_state=$?
		case "$recheck_state" in
			1|3|0) return 0;;
			*) mark_managed_cleanup_failure
				return 1;;
		esac
	fi
	# Reclassify immediately before the ledger check and syscall. No failed
	# ownership observation is allowed to reserve a future signal.
	managed_runner_identity_state "$pid"
	recheck_state=$?
	case "$recheck_state" in
		1|3) return 0;;
		0) ;;
		*) mark_managed_cleanup_failure
			return 1;;
	esac
	if managed_signal_ledger_contains "$phase" "$pid" "$start"; then
		return 0
	fi
	managed_signal_ledger_register "$phase" "$pid" "$start" || {
		mark_managed_cleanup_failure
		return 1
	}
	if ! kill -"$signum" "$managed_child_pid" 2>/dev/null; then
		managed_runner_identity_state "$pid"
		recheck_state=$?
		case "$recheck_state" in
			1|3) return 0;;
			*) mark_managed_cleanup_failure
				return 1;;
		esac
	fi
	managed_signal_trace_record "$phase" "$pid" "$start"
	return 0
}

signal_verified_snapshot_process_once() {
	local signum="$1" index="$2" phase state pid start recheck_state
	case "$signum" in
		KILL) phase=KILL;;
		TERM) phase=TERM;;
		*) mark_managed_cleanup_failure
			return 1;;
	esac
	pid="${managed_snapshot_pids[$index]}"
	start="${managed_snapshot_starts[$index]}"
	[[ "$pid" =~ ^[0-9]+$ && -n "$start" ]] || {
		mark_managed_cleanup_failure
		return 1
	}
	managed_process_identity_state "$index"
	state=$?
	case "$state" in
		1) return 0;;
		0) ;;
		*) mark_managed_cleanup_failure
			return 1;;
	esac
	if [[ "$managed_test_final_reclass_failure" == "1" ]]; then
		# Selector-only negative boundary: the first ownership classification above
		# is real; only the final reclassification is made unverifiable.
		managed_snapshot_starts[$index]="forced-final-reclass-failure"
		managed_test_final_reclass_failure=0
	fi
	managed_process_identity_state "$index"
	recheck_state="$?"
	case "$recheck_state" in
		1) return 0;;
		0) ;;
		*) mark_managed_cleanup_failure
			return 1;;
	esac
	if managed_signal_ledger_contains "$phase" "$pid" "$start"; then
		return 0
	fi
	managed_signal_ledger_register "$phase" "$pid" "$start" || {
		mark_managed_cleanup_failure
		return 1
	}
	if ! kill -"$signum" "$pid" 2>/dev/null; then
		managed_process_identity_state "$index"
		recheck_state=$?
		case "$recheck_state" in
			1) return 0;;
			*) mark_managed_cleanup_failure
				return 1;;
		esac
	fi
	managed_signal_trace_record "$phase" "$pid" "$start"
	return 0
}

reserve_managed_runner_identity() {
	local pid="$1" start group parent command sample previous_sample="" stable_count=0
	[[ "$pid" =~ ^[0-9]+$ ]] || return 1
	if [[ "$managed_test_force_reservation_failure" != "0" ]]; then
		if [[ -n "$managed_test_reservation_holder_ready" ]]; then
			for _reservation_holder_attempt in $(seq 1 120); do
				[[ -e "$managed_test_reservation_holder_ready" && ! -L "$managed_test_reservation_holder_ready" ]] && break
				sleep 0.05
			done
			[[ -e "$managed_test_reservation_holder_ready" && ! -L "$managed_test_reservation_holder_ready" ]] || return 1
		fi
		if [[ -n "$managed_test_reservation_failure_ack" ]]; then
			write_owned_fixture_file "$managed_test_reservation_failure_ack" "critical-reservation-window" || return 1
		fi
		if [[ -n "$managed_test_reservation_failure_gate" ]]; then
			for _reservation_gate_attempt in $(seq 1 120); do
				[[ -e "$managed_test_reservation_failure_gate" && ! -L "$managed_test_reservation_failure_gate" ]] && break
				sleep 0.05
			done
			[[ -e "$managed_test_reservation_failure_gate" && ! -L "$managed_test_reservation_failure_gate" ]] || return 1
		fi
		return 1
	fi
	for _reserve_attempt in $(seq 1 120); do
		if ! kill -0 "$pid" 2>/dev/null; then
			sleep 0.01
			continue
		fi
		start="$(process_start_identity "$pid")"
		parent="$(process_parent_id "$pid")"
		group="$(process_group_id "$pid")"
		command="$(process_command_identity "$pid")"
		if [[ -n "$start" && "$parent" == "$$" && "$group" =~ ^[0-9]+$ ]]; then
			sample="$start|$parent|$group"
			if [[ "$sample" == "$previous_sample" ]]; then
				stable_count=$((stable_count + 1))
			else
				previous_sample="$sample"
				stable_count=1
			fi
			if [[ "$stable_count" -ge 2 ]]; then
				managed_child_start="$start"
				managed_child_parent="$parent"
				managed_child_group="$group"
				managed_child_command="$command"
				return 0
			fi
		else
			previous_sample=""
			stable_count=0
		fi
		sleep 0.01
	done
	return 1
}

emergency_reap_managed_lease_holders() {
	local holder current_start current_parent current_group current_command recheck_start recheck_parent recheck_group recheck_command post_kill_start post_kill_parent post_kill_group post_kill_command index seen
	local holder_attempts="${managed_test_emergency_holder_attempts:-$PERSIST_RUNNER_CLEANUP_WAIT_ATTEMPTS}"
	local -a killed_pids=() killed_starts=()
	if [[ ! "$holder_attempts" =~ ^[0-9]+$ || "$holder_attempts" -le 0 ]]; then
		return 1
	fi
	for _lease_attempt in $(seq 1 "$holder_attempts"); do
		managed_lease_holder_pids="$(scan_managed_lease_holders)" || return 1
		[[ -z "$managed_lease_holder_pids" ]] && return 0
		while IFS= read -r holder; do
			[[ "$holder" =~ ^[0-9]+$ ]] || continue
			current_start="$(process_start_identity "$holder")"
			current_parent="$(process_parent_id "$holder")"
			current_group="$(process_group_id "$holder")"
			current_command="$(process_command_identity "$holder")"
			if [[ -z "$current_start" || ! "$current_parent" =~ ^[0-9]+$ || ! "$current_group" =~ ^[0-9]+$ || -z "$current_command" ]]; then
				kill -0 "$holder" 2>/dev/null && return 1
				continue
			fi
			seen=0
			for index in "${!killed_pids[@]}"; do
				if [[ "${killed_pids[$index]}" == "$holder" ]]; then
					[[ "${killed_starts[$index]}" == "$current_start" ]] || return 1
					seen=1
					break
				fi
			done
			[[ "$seen" == "1" ]] && continue
			# Recheck the complete process identity first. The fresh lease scan is
			# deliberately the last ownership capability check before KILL; no
			# cached holder list is sufficient at the syscall boundary.
			recheck_start="$(process_start_identity "$holder")"
			recheck_parent="$(process_parent_id "$holder")"
			recheck_group="$(process_group_id "$holder")"
			recheck_command="$(process_command_identity "$holder")"
			[[ -n "$recheck_start" && "$recheck_start" == "$current_start" && "$recheck_group" == "$current_group" && "$recheck_command" == "$current_command" && "$recheck_parent" =~ ^[0-9]+$ && ( "$recheck_parent" == "$current_parent" || "$recheck_parent" == "1" ) ]] || return 1
			managed_lease_holder_pids="$(scan_managed_lease_holders)" || return 1
			managed_lease_holder_list_contains "$holder" || continue
			killed_pids+=("$holder")
			killed_starts+=("$current_start")
			if kill -KILL "$holder" 2>/dev/null; then
				if [[ -n "$managed_test_emergency_holder_kill_record" ]]; then
					_holder_kill_record=""
					if [[ -s "$managed_test_emergency_holder_kill_record" ]]; then
						_holder_kill_record="$(<"$managed_test_emergency_holder_kill_record")"
						_holder_kill_record+=$'\n'
					fi
					write_owned_fixture_file "$managed_test_emergency_holder_kill_record" "${_holder_kill_record}${holder}|$recheck_start" || return 1
				fi
			else
				# A failed syscall is not a license to retry. Reclassify the
				# process first, then make a fresh lease scan the final check.
				post_kill_start="$(process_start_identity "$holder")"
				post_kill_parent="$(process_parent_id "$holder")"
				post_kill_group="$(process_group_id "$holder")"
				post_kill_command="$(process_command_identity "$holder")"
				if [[ -n "$post_kill_start" && "$post_kill_start" == "$current_start" && "$post_kill_group" == "$current_group" && "$post_kill_command" == "$current_command" && "$post_kill_parent" =~ ^[0-9]+$ && ( "$post_kill_parent" == "$current_parent" || "$post_kill_parent" == "1" ) ]]; then
					:
				elif kill -0 "$holder" 2>/dev/null; then
					return 1
				fi
				managed_lease_holder_pids="$(scan_managed_lease_holders)" || return 1
				managed_lease_holder_list_contains "$holder" && return 1
			fi
		done <<<"$managed_lease_holder_pids"
		sleep 0.05
	done
	managed_lease_holder_pids="$(scan_managed_lease_holders)" || return 1
	[[ -z "$managed_lease_holder_pids" ]]
}

finish_emergency_reap_managed_runner() {
	kill -0 "$managed_child_pid" 2>/dev/null && return 1
	if [[ -n "$managed_lease_path" ]]; then
		emergency_reap_managed_lease_holders
		return $?
	fi
	return 0
}

emergency_runner_retirement_ready() {
	local pid="$1" start="$2" group="$3" state
	if [[ -n "$start" && "$group" =~ ^[0-9]+$ ]]; then
		managed_identity_pair_retired "$pid" "$start" "$group"
		return $?
	fi
	if ! kill -0 "$pid" 2>/dev/null; then
		return 0
	fi
	state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
	[[ "$state" == Z* ]]
}

emergency_reap_managed_runner_wait_if_retired() {
	local pid="$1" start="$2" group="$3" status=0 finish_status
	if ! emergency_runner_retirement_ready "$pid" "$start" "$group"; then
		return 1
	fi
	if [[ -n "$managed_test_emergency_runner_wait_record" ]]; then
		write_owned_fixture_file "$managed_test_emergency_runner_wait_record" "bounded-retired" || status=1
	fi
	wait "$pid" 2>/dev/null || true
	finish_emergency_reap_managed_runner
	finish_status=$?
	[[ "$status" == "0" ]] || return 1
	return "$finish_status"
}

managed_spawn_failure_cleanup() {
	local reason="$1"
	managed_cleanup_required=1
	echo "$reason" >&2
	if emergency_reap_managed_runner && clear_managed_child_state; then
		managed_cleanup_required=0
		managed_spawn_in_progress=0
		return 0
	fi
	echo "persist runner spawn cleanup could not prove runner/lease holder absence; preserving recovery state" >&2
	return 1
}

emergency_reap_managed_runner() {
	local pid="$managed_child_pid" start="$managed_child_start" group="$managed_child_group" parent state current_start current_group current_parent current_state
	local runner_attempts="${managed_test_emergency_runner_attempts:-$PERSIST_RUNNER_CLEANUP_WAIT_ATTEMPTS}"
	[[ "$pid" =~ ^[0-9]+$ ]] || return 1
	if kill -0 "$pid" 2>/dev/null; then
		state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
		if [[ -z "$state" ]]; then
			if kill -0 "$pid" 2>/dev/null; then
				return 1
			fi
			emergency_reap_managed_runner_wait_if_retired "$pid" "$start" "$group"
			return $?
		fi
		if [[ "$state" != Z* ]]; then
			start="$(process_start_identity "$pid")"
			group="$(process_group_id "$pid")"
			parent="$(process_parent_id "$pid")"
			[[ -n "$start" && "$group" =~ ^[0-9]+$ && "$parent" == "$$" ]] || return 1
			kill -TERM "$pid" 2>/dev/null || true
		fi
	fi
	# TERM is advisory. Poll without blocking so a TERM-ignore runner cannot
	# hold the wrapper until its command timeout; every live observation must
	# still prove the saved direct-child boundary before KILL is considered.
	if [[ "$runner_attempts" =~ ^[0-9]+$ && "$runner_attempts" -gt 0 ]]; then
		for _emergency_attempt in $(seq 1 "$runner_attempts"); do
			if ! kill -0 "$pid" 2>/dev/null; then
				break
			fi
			state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
			if [[ -z "$state" ]]; then
				if kill -0 "$pid" 2>/dev/null; then
					return 1
				fi
				emergency_reap_managed_runner_wait_if_retired "$pid" "$start" "$group"
				return $?
			fi
			[[ "$state" == Z* ]] && break
			current_start="$(process_start_identity "$pid")"
			current_group="$(process_group_id "$pid")"
			current_parent="$(process_parent_id "$pid")"
			[[ -n "$start" && "$current_start" == "$start" && "$current_group" == "$group" && "$current_parent" == "$$" ]] || return 1
			sleep 0.05
		done
	fi
	if kill -0 "$pid" 2>/dev/null; then
		state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
		if [[ -z "$state" ]]; then
			if kill -0 "$pid" 2>/dev/null; then
				return 1
			fi
			emergency_reap_managed_runner_wait_if_retired "$pid" "$start" "$group"
			return $?
		fi
		if [[ "$state" != Z* ]]; then
			current_start="$(process_start_identity "$pid")"
			current_group="$(process_group_id "$pid")"
			current_parent="$(process_parent_id "$pid")"
			[[ -n "${start:-}" && "$current_start" == "$start" && "$current_group" == "$group" && "$current_parent" == "$$" ]] || return 1
			if kill -KILL "$pid" 2>/dev/null; then
				if [[ -n "$managed_test_emergency_runner_kill_record" ]]; then
					write_owned_fixture_file "$managed_test_emergency_runner_kill_record" "$pid|$start|$current_group|$current_parent" || return 1
				fi
			else
				current_start="$(process_start_identity "$pid")"
				current_group="$(process_group_id "$pid")"
				current_parent="$(process_parent_id "$pid")"
				current_state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
				if [[ -n "$current_start" && "$current_start" == "$start" && "$current_group" == "$group" && "$current_parent" == "$$" && "$current_state" != Z* ]]; then
					return 1
				fi
			fi
		fi
	fi
	# Gone, zombie, or a changed start identity are the only boundaries that
	# permit the shell-owned wait. A still-live saved identity returns 125 and
	# preserves state rather than entering an unbounded wait.
	emergency_reap_managed_runner_wait_if_retired "$pid" "$start" "$group"
}

seed_managed_runner_snapshot() {
	local existing command
	[[ "$managed_child_pid" =~ ^[0-9]+$ && -n "$managed_child_start" && "$managed_child_parent" == "$$" && "$managed_child_group" =~ ^[0-9]+$ ]] || return 1
	existing="$(snapshot_index_for_pid "$managed_child_pid" || true)"
	[[ "$existing" =~ ^[0-9]+$ ]] && return 0
	command="${managed_child_command:-outer-runner-exec-transition}"
	managed_snapshot_pids+=("$managed_child_pid")
	managed_snapshot_ppids+=("$managed_child_parent")
	managed_snapshot_pgids+=("$managed_child_group")
	managed_snapshot_starts+=("$managed_child_start")
	managed_snapshot_commands+=("$command")
	managed_snapshot_lease_derived+=("0")
}

terminate_managed_child() {
	local attempt state runner_state
	if [[ -n "$managed_lease_path" ]]; then
		collect_managed_lease_processes || {
			echo "persist cleanup could not verify the run-owned lease holders" >&2
			mark_managed_cleanup_failure
			return 1
		}
	fi
	if [[ "$managed_late_unverified" == "1" ]]; then
		echo "persist cleanup retains recovery state for live same-PGID process with unverifiable ownership" >&2
		mark_managed_cleanup_failure
		return 1
	fi
	if [[ -z "$managed_child_pid" && "${#managed_snapshot_pids[@]}" -eq 0 ]]; then
			if [[ "$managed_cleanup_required" == "1" ]]; then
				echo "persist cleanup has an unresolved managed child setup failure; preserving recovery state" >&2
				mark_managed_cleanup_failure
				return 1
			fi
		return 0
	fi
	# Send one TERM to the outer runner only. Its runner owns the child session
	# and must perform the inner TERM->grace->KILL/reap sequence itself.
	if [[ "${#managed_snapshot_pids[@]}" -eq 0 ]]; then
		collect_managed_descendants
	fi
	if [[ "$managed_test_empty_snapshot" == "1" ]]; then
		# Deterministic focused proof of the empty-snapshot fail-safe. Keep the
		# separately saved runner identity; only the fresh process registry is
		# being made unavailable.
		reset_managed_snapshot_registry
	fi
	if [[ "${#managed_snapshot_pids[@]}" -eq 0 ]]; then
		if [[ -z "$managed_child_pid" ]]; then
				if [[ "$managed_cleanup_required" == "1" ]]; then
					echo "persist cleanup has no verified process snapshot after runner failure; preserving recovery state" >&2
					mark_managed_cleanup_failure
					return 1
				fi
			clear_managed_child_state || return 1
			return 0
		fi
		if managed_runner_identity_state "$managed_child_pid"; then
			runner_state=0
		else
			runner_state=$?
		fi
		case "$runner_state" in
			0)
				# A transiently empty ps/ancestry scan must not clear a live,
				# verified outer runner. Seed it directly from the reservation.
				seed_managed_runner_snapshot || {
					echo "persist cleanup could not seed the saved live outer runner" >&2
					mark_managed_cleanup_failure
					return 1
				}
				;;
			1|3)
				# Gone and zombie are distinct observations, but both require the
				# shell-owned direct child wait boundary before state is cleared.
				wait "$managed_child_pid" 2>/dev/null || true
				if [[ -n "$managed_lease_path" ]]; then
					collect_managed_lease_processes || return 1
					[[ -z "$managed_lease_holder_pids" ]] || {
						echo "persist cleanup found lease holders after the saved runner was reaped" >&2
						return 1
					}
				fi
				clear_managed_child_state || return 1
				return 0
				;;
			*)
				echo "persist cleanup found a live outer runner with an unverifiable saved identity; preserving recovery state" >&2
				mark_managed_cleanup_failure
				return 1
				;;
		esac
	fi
	if [[ "${TSURI_TITLE_EXTERIOR_TEST_FORCE_IDENTITY_MISMATCH:-0}" == "1" ]]; then
		managed_child_start="forced-unverified-start-identity"
	fi
	if [[ -n "$managed_child_pid" ]]; then
		if ! signal_verified_outer_runner_once TERM; then
			echo "persist cleanup refused TERM for an unverifiable outer runner" >&2
			return 1
		fi
	fi
	# The outer runner owns TERM delivery to its inner session. The wrapper only
	# waits the bounded grace before collecting fresh descendant/lease identities.
	for attempt in $(seq 1 "$PERSIST_RUNNER_CLEANUP_WAIT_ATTEMPTS"); do
		if managed_process_tree_state; then
			state=0
		else
			state=$?
		fi
		[[ "$state" == "0" ]] || break
		sleep 0.05
	done
	if managed_process_tree_state; then
		state=0
	else
		state=$?
	fi
	if [[ "$state" == "2" ]]; then
		echo "persist cleanup found a live process with an unverifiable identity; refusing fallback kill" >&2
		mark_managed_cleanup_failure
		return 1
	fi
	if ! collect_managed_lease_processes || ! collect_managed_late_descendants; then
		echo "persist cleanup could not refresh owned descendants/lease holders before KILL" >&2
		mark_managed_cleanup_failure
		return 1
	fi
	if ! kill_verified_managed_processes; then
		echo "persist cleanup refused KILL for an unverifiable owned process" >&2
		return 1
	fi
	if [[ -n "$managed_child_pid" ]]; then
		if ! wait_managed_descendants_after_kill; then
			echo "persist cleanup could not verify descendant retirement before outer KILL" >&2
			return 1
		fi
		if ! signal_verified_outer_runner_once KILL; then
			echo "persist cleanup refused KILL for an unverifiable outer runner" >&2
			return 1
		fi
		if ! wait_managed_outer_after_kill; then
			echo "persist cleanup could not boundedly reap the outer runner after KILL" >&2
			return 1
		fi
	fi
	for attempt in $(seq 1 40); do
		if ! collect_managed_lease_processes || ! collect_managed_late_descendants; then
			return 1
		fi
		kill_verified_managed_processes || return 1
		if managed_process_tree_state; then
			state=0
		else
			state=$?
		fi
		[[ "$state" == "0" ]] || break
		sleep 0.05
	done
	if managed_process_tree_state; then
		state=0
	else
		state=$?
	fi
	if [[ "$state" == "2" ]]; then
		echo "persist cleanup could not verify all owned process identities were gone" >&2
		mark_managed_cleanup_failure
		return 1
	fi
	if [[ "$state" == "0" ]]; then
		echo "persist cleanup could not reap all verified owned processes" >&2
		mark_managed_cleanup_failure
		return 1
	fi
	if ! clear_managed_child_state; then
		mark_managed_cleanup_failure
		return 1
	fi
}

run_managed() {
	local child_status=0 child_log_dir pending_signal=0
	local -a runner_args=()
	managed_cleanup_required=0
	managed_keep_state=0
	reset_managed_signal_ledger
	reset_managed_signal_trace
	managed_cleanup_failure=0
	child_log_dir="${TSURI_TITLE_EXTERIOR_CHILD_LOG_DIR:-/private/tmp}"
	[[ -d "$child_log_dir" && ! -L "$child_log_dir" ]] || {
		echo "persist child log directory must be a physical directory: $child_log_dir" >&2
		return 1
	}
	# XXXXXX must be the template terminus. A suffix after it is literal on BSD
	# mktemp and would make every interrupted run reuse one stale log path.
	managed_child_log="$(mktemp "$child_log_dir/tsuri_title_exterior_visual_qa_persist_child.XXXXXX")"
	managed_handoff_root="$(mktemp -d /private/tmp/tsuri_title_persist_handoff.XXXXXX)"
	managed_handoff_record="$managed_handoff_root/handoff.json"
	managed_lease_path="$managed_handoff_root/owner.lease"
	create_managed_lease "$managed_lease_path" || {
		managed_cleanup_required=1
		echo "persist runner run-owned lease could not be created" >&2
		return 125
	}
	if [[ -n "$managed_test_handoff_root_record" ]]; then
		write_owned_fixture_file "$managed_test_handoff_root_record" "$managed_handoff_root" || {
			managed_cleanup_required=1
			return 125
		}
	fi
	if [[ -n "${TSURI_TITLE_EXTERIOR_CHILD_LOG_RECORD:-}" ]]; then
		append_owned_fixture_record "$TSURI_TITLE_EXTERIOR_CHILD_LOG_RECORD" "$managed_child_log" || {
			managed_cleanup_required=1
			return 125
		}
	fi
	managed_spawn_in_progress=1
	runner_args=(
		python3 "$ROOT/tools/export_command_runner.py" run
		--timeout-seconds "${TSURI_TITLE_EXTERIOR_CHILD_TIMEOUT_SECONDS:-1800}"
		--term-grace-seconds "$PERSIST_RUNNER_TERM_GRACE_SECONDS"
		--log "$managed_child_log" --echo -- "$@"
	)
	if [[ "$managed_test_shell_exec" == "1" ]]; then
		if [[ -n "$managed_test_exec_gate" ]]; then
			TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD="$managed_handoff_record" \
			TSURI_TITLE_GUARD_OWNER_LEASE_PATH="$managed_lease_path" \
			TSURI_TITLE_GUARD_OWNER_LEASE_ID="$managed_lease_identity" \
			sh -c 'gate="$1"; shift; while [ ! -f "$gate" ]; do sleep 0.01; done; exec "$@"' persist-title-exterior-runner-shell "$managed_test_exec_gate" "${runner_args[@]}" &
		else
			TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD="$managed_handoff_record" \
			TSURI_TITLE_GUARD_OWNER_LEASE_PATH="$managed_lease_path" \
			TSURI_TITLE_GUARD_OWNER_LEASE_ID="$managed_lease_identity" \
			sh -c 'exec "$@"' persist-title-exterior-runner-shell "${runner_args[@]}" &
		fi
	else
		TSURI_EXPORT_COMMAND_RUNNER_HANDOFF_RECORD="$managed_handoff_record" \
		TSURI_TITLE_GUARD_OWNER_LEASE_PATH="$managed_lease_path" \
		TSURI_TITLE_GUARD_OWNER_LEASE_ID="$managed_lease_identity" \
		"${runner_args[@]}" &
	fi
	managed_child_pid=$!
	if [[ -n "$managed_test_runner_pid_record" ]]; then
		if ! write_owned_fixture_file "$managed_test_runner_pid_record" "$managed_child_pid"; then
			managed_spawn_failure_cleanup "persist runner PID record write failed during critical spawn reservation" || true
			return 125
		fi
	fi
	if ! reserve_managed_runner_identity "$managed_child_pid"; then
		managed_spawn_failure_cleanup "persist runner identity could not be reserved with two stable start/PPID/PGID samples" || true
		return 125
	fi
	if [[ -n "$managed_test_runner_identity_record" ]]; then
		write_owned_fixture_file "$managed_test_runner_identity_record" "$managed_child_pid|$managed_child_start|$managed_child_parent|$managed_child_group" || {
			managed_spawn_failure_cleanup "persist runner identity record could not be recorded" || true
			return 125
		}
	fi
	if [[ -n "$managed_test_reservation_ack" ]]; then
		write_owned_fixture_file "$managed_test_reservation_ack" "$managed_child_pid|$managed_child_start|$managed_child_parent|$managed_child_group|$managed_child_command" || {
			managed_spawn_failure_cleanup "persist runner reservation ACK could not be recorded" || true
			return 125
		}
	fi
	if [[ -n "$managed_test_exec_gate" ]]; then
		test_reserved_command="$managed_child_command"
		create_owned_fixture_file "$managed_test_exec_gate" "release" || {
			managed_spawn_failure_cleanup "persist runner exec gate could not be released" || true
			return 125
		}
		test_exec_observed=0
		for _exec_transition_attempt in $(seq 1 120); do
			if managed_runner_live "$managed_child_pid"; then
				test_current_command="$(process_command_identity "$managed_child_pid")"
				if [[ -n "$test_current_command" && "$test_current_command" != "$test_reserved_command" && "$test_current_command" == *export_command_runner.py* ]]; then
					if [[ -n "$managed_test_exec_observed" ]]; then
						write_owned_fixture_file "$managed_test_exec_observed" "$test_reserved_command => $test_current_command" || {
							managed_spawn_failure_cleanup "persist runner exec transition observation could not be recorded" || true
							return 125
						}
					fi
					test_exec_observed=1
					break
				fi
			fi
			sleep 0.05
		done
		if [[ "$test_exec_observed" != "1" ]]; then
			managed_spawn_failure_cleanup "persist runner shell-to-exec transition was not observed after gate release" || true
			return 125
		fi
	fi
	managed_spawn_in_progress=0
	managed_handoff_seen=0
	for _handoff_attempt in $(seq 1 100); do
		if [[ -s "$managed_handoff_record" ]]; then
			handoff_pid="$(python3 - "$managed_handoff_record" pid <<'PY'
import json
import sys
print(json.load(open(sys.argv[1], encoding="utf-8")).get(sys.argv[2], ""))
PY
			)"
			handoff_pgid="$(python3 - "$managed_handoff_record" pgid <<'PY'
import json
import sys
print(json.load(open(sys.argv[1], encoding="utf-8")).get(sys.argv[2], ""))
PY
			)"
			handoff_ppid="$(python3 - "$managed_handoff_record" ppid <<'PY'
import json
import sys
print(json.load(open(sys.argv[1], encoding="utf-8")).get(sys.argv[2], ""))
PY
			)"
			handoff_start="$(python3 - "$managed_handoff_record" start <<'PY'
import json
import sys
print(json.load(open(sys.argv[1], encoding="utf-8")).get(sys.argv[2], ""))
PY
			)"
		handoff_command="$(python3 - "$managed_handoff_record" command <<'PY'
import json
import sys
print(json.load(open(sys.argv[1], encoding="utf-8")).get(sys.argv[2], ""))
PY
			)"
			handoff_lease="$(python3 - "$managed_handoff_record" lease <<'PY'
import json
import sys
print(json.load(open(sys.argv[1], encoding="utf-8")).get(sys.argv[2], ""))
PY
			)"
			handoff_lease_id="$(python3 - "$managed_handoff_record" lease_id <<'PY'
import json
import sys
print(json.load(open(sys.argv[1], encoding="utf-8")).get(sys.argv[2], ""))
PY
			)"
			# The command is mutable across a legitimate shebang/exec transition;
			# PID/start/PPID/PGID and exact lease capability are the ownership boundary.
			if [[ "$handoff_pid" =~ ^[0-9]+$ && "$handoff_pgid" =~ ^[0-9]+$ && "$handoff_ppid" == "$managed_child_pid" && "$handoff_lease" == "$managed_lease_path" && "$handoff_lease_id" == "$managed_lease_identity" && "$(process_start_identity "$handoff_pid")" == "$handoff_start" && "$(process_group_id "$handoff_pid")" == "$handoff_pgid" && "$(process_parent_id "$handoff_pid")" == "$handoff_ppid" ]]; then
				snapshot_managed_process "$handoff_pid"
				managed_handoff_seen=1
				break
			fi
		fi
		managed_runner_live "$managed_child_pid" || break
		sleep 0.02
	done
	if [[ "$managed_signal_pending" != "0" ]]; then
		pending_signal="$managed_signal_pending"
		if [[ "$managed_test_force_signal_failure" == "1" ]]; then
			# Focus-only fault injection: keep the real run_managed signal path, but
			# make the saved outer identity unverifiable before its syscall boundary.
			# This branch is never enabled by production callers or environment.
			managed_child_start="forced-signal-failure"
		fi
		if [[ -n "$managed_child_pid" ]] && ! signal_verified_outer_runner_once TERM; then
			echo "persist signal refused TERM for an unverified runner identity" >&2
			managed_signal_pending=125
			managed_keep_state=1
		elif [[ -z "$managed_child_pid" ]]; then
			child_status=125
		fi
	fi
	if [[ "$pending_signal" != "0" || "$managed_signal_pending" != "0" ]] && managed_runner_live "$managed_child_pid"; then
		# Snapshot the runner and any late descendants before the supervisor
		# exits. Keep this registry if the runner reports cleanup failure.
		collect_managed_descendants
	fi
	# Keep the wait/reap-to-clear transition inside one signal-critical
	# section. TERM/INT/HUP during the wait still terminate the runner, while
	# the trap defers the outer exit until the PID/log state is cleared.
	managed_wait_in_progress=1
	managed_clear_in_progress=1
	# Snapshot the runner and all currently owned descendants before wait. This
	# preserves a late-cleanup diagnosis even when the runner exits rc125 and
	# cannot be rediscovered after it reparents its children.
	collect_managed_descendants
	if ! collect_managed_lease_processes; then
		child_status=125
		managed_keep_state=1
		managed_cleanup_failure=1
		echo "persist runner lease handshake could not be verified; retaining recovery state" >&2
	fi
	if wait "$managed_child_pid"; then
	  child_status=0
	else
	  child_status=$?
	fi
	if [[ -n "$managed_test_outer_wait_record" ]]; then
		write_owned_fixture_file "$managed_test_outer_wait_record" "waited" || {
			managed_cleanup_failure=1
			child_status=125
			managed_keep_state=1
		}
	fi
	# The runner may have exited and reparented a delayed/double-fork child.
	# Re-discover by the saved process groups even when the runner PID is gone;
	# a one-shot parent walk alone cannot provide this late-writer protection.
	if ! collect_managed_lease_processes; then
		child_status=125
		managed_keep_state=1
		managed_cleanup_failure=1
		echo "persist runner lease holder scan failed after wait; retaining recovery state" >&2
	fi
	if ! collect_managed_late_descendants; then
		child_status=125
		managed_keep_state=1
		managed_cleanup_failure=1
	fi
	# Bash may interrupt wait(2) to run the signal trap while the runner is
	# still alive. Keep the runner PID and identity until its own process-group
	# cleanup has finished; otherwise TERM-ignore descendants can be orphaned.
	if [[ "$managed_signal_pending" != "0" || "$pending_signal" != "0" ]] && managed_runner_live "$managed_child_pid"; then
		for _runner_wait in $(seq 1 120); do
			managed_runner_live "$managed_child_pid" || break
			sleep 0.05
		done
		if managed_runner_live "$managed_child_pid"; then
				if ! signal_verified_outer_runner_once KILL; then
					echo "persist runner identity changed during bounded cleanup; refusing fallback kill" >&2
					child_status=125
				fi
		fi
		if ! wait_managed_outer_after_kill; then
			echo "persist runner could not boundedly reap after fallback KILL" >&2
			child_status=125
		fi
	fi
	managed_wait_in_progress=0
	# Runner failures (including cleanup/exec failures) must win over a signal
	# captured during spawn/clear; otherwise the outer cleanup could incorrectly
	# return 129/130/143 and discard recovery diagnosis.
	if [[ "$managed_cleanup_failure" == "1" ]]; then
		child_status=125
		managed_keep_state=1
		pending_signal=0
	fi
	if [[ "$child_status" == "125" || "$child_status" == "127" || "$child_status" == "137" ]]; then
		child_status=125
		pending_signal=0
	fi
	if [[ "${#managed_snapshot_pids[@]}" -gt 0 ]]; then
		if managed_process_tree_state; then
			managed_snapshot_state=0
		else
			managed_snapshot_state=$?
		fi
		if [[ "$managed_snapshot_state" == "0" ]]; then
			child_status=125
			managed_keep_state=1
			if printf '%s\n' "${managed_snapshot_lease_derived[@]-}" | rg -q '^1$'; then
				echo "persist runner detected a live lease-derived detached process after wait; retaining recovery state" >&2
			else
				echo "persist runner left a live owned process after wait; retaining recovery state" >&2
			fi
		elif [[ "$managed_snapshot_state" != "1" ]]; then
			child_status=125
			managed_keep_state=1
			managed_cleanup_failure=1
		fi
	fi
	if [[ "$child_status" == "125" && "${#managed_snapshot_pids[@]}" -eq 0 ]]; then
		managed_cleanup_required=1
		managed_keep_state=1
		echo "persist runner failure left no verified process snapshot; retaining cleanup state" >&2
	fi
	if [[ "$child_status" == "125" && "$managed_handoff_seen" != "1" && -n "$managed_handoff_record" ]]; then
		managed_cleanup_required=1
		managed_keep_state=1
		echo "persist runner failure did not publish a verified child-session handoff; retaining recovery state" >&2
	fi
	if [[ "$child_status" == "125" ]]; then
		managed_keep_state=1
	fi
	if [[ "$managed_keep_state" == "0" ]]; then
		if ! clear_managed_child_state; then
			managed_cleanup_required=1
			managed_keep_state=1
			managed_cleanup_failure=1
			child_status=125
		fi
	fi
	# Keep the critical clear flag set until every unlink/find operation has
	# completed. Signals arriving in this window are only recorded by the trap;
	# a deletion failure must retain state and win over that pending signal.
	if [[ "$child_status" == "125" || "$managed_keep_state" != "0" ]]; then
		pending_signal=0
	elif [[ "$pending_signal" == "0" && "$managed_signal_pending" != "0" ]]; then
		pending_signal="$managed_signal_pending"
	fi
	managed_signal_pending=0
	managed_clear_in_progress=0
	if [[ "$pending_signal" != "0" ]]; then
		return "$pending_signal"
	fi
	return "$child_status"
}

if [[ "${1:-}" == "--outer-runner-identity-focus" && "$#" -eq 1 ]]; then
	outer_identity_focus_root="$(mktemp -d /private/tmp/tsuri_title_persist_outer_runner_identity_focus.XXXXXX)"
	validate_owned_fixture_root "$outer_identity_focus_root" || exit 125
	focus_pair_state=""
	focus_wrapper_state=""
	focus_pair_pid=""
	focus_pair_start=""
	focus_pair_parent=""
	focus_pair_group=""
	focus_pair_process_state=""
	focus_wrapper_pid=""
	focus_wrapper_start=""
	focus_wrapper_parent=""
	focus_wrapper_group=""
	focus_wrapper_process_state=""
	focus_classify_recorded_pair() {
		local pid_file="$1" identity_file="$2" pid identity_value saved_pid start parent group current_start current_parent current_group process_state
		focus_pair_state="unknown"
		focus_pair_pid=""
		focus_pair_start=""
		focus_pair_parent=""
		focus_pair_group=""
		focus_pair_process_state=""
		if [[ ! -e "$pid_file" && ! -L "$pid_file" && ! -e "$identity_file" && ! -L "$identity_file" ]]; then
			focus_pair_state="none"
			return 0
		fi
		if [[ ! -f "$pid_file" || -L "$pid_file" || ! -f "$identity_file" || -L "$identity_file" || ! -s "$pid_file" || ! -s "$identity_file" ]]; then
			focus_pair_state="invalid"
			return 1
		fi
		pid="$(<"$pid_file")"
		focus_pair_pid="$pid"
		identity_value="$(<"$identity_file")"
		if [[ "$identity_value" == "pending" ]]; then
			[[ "$pid" =~ ^[0-9]+$ ]] || { focus_pair_state="invalid"; return 1; }
			if kill -0 "$pid" 2>/dev/null; then
				focus_pair_state="pending-live"
				return 1
			fi
			focus_pair_state="pending-gone"
			return 0
		fi
		IFS='|' read -r saved_pid start parent group <<<"$identity_value"
		[[ "$pid" =~ ^[0-9]+$ && "$saved_pid" == "$pid" && -n "$start" && "$parent" =~ ^[0-9]+$ && "$group" =~ ^[0-9]+$ ]] || {
			focus_pair_state="invalid"
			return 1
		}
		focus_pair_start="$start"
		focus_pair_parent="$parent"
		focus_pair_group="$group"
		if ! kill -0 "$pid" 2>/dev/null; then
			focus_pair_state="gone"
			return 0
		fi
		current_start="$(process_start_identity "$pid")"
		current_parent="$(process_parent_id "$pid")"
		current_group="$(process_group_id "$pid")"
		process_state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
		if [[ -z "$current_start" || -z "$current_parent" || -z "$current_group" || -z "$process_state" ]]; then
			focus_pair_state="unknown"
			return 1
		fi
		focus_pair_start="$current_start"
		focus_pair_parent="$current_parent"
		focus_pair_group="$current_group"
		focus_pair_process_state="$process_state"
		# A recorded descendant may be reparented to init or another contractually
		# allowed supervisor while it remains the same process. PPID is retained
		# above for diagnostics, but only start+PGID authorize a signal.
		if [[ "$current_start" != "$start" || "$current_group" != "$group" ]]; then
			focus_pair_state="reused"
		elif [[ "$process_state" == Z* ]]; then
			focus_pair_state="zombie"
		else
			focus_pair_state="owned"
		fi
		return 0
	}
	focus_classify_wrapper_identity() {
		local pid="$1" saved_start="$2" saved_parent="$3" saved_group="$4" current_start current_parent current_group process_state
		focus_wrapper_state="unknown"
		focus_wrapper_pid="$pid"
		focus_wrapper_start=""
		focus_wrapper_parent=""
		focus_wrapper_group=""
		focus_wrapper_process_state=""
		[[ "$pid" =~ ^[0-9]+$ && -n "$saved_start" && "$saved_parent" =~ ^[0-9]+$ && "$saved_group" =~ ^[0-9]+$ ]] || {
			focus_wrapper_state="invalid"
			return 1
		}
		if ! kill -0 "$pid" 2>/dev/null; then
			focus_wrapper_state="gone"
			return 0
		fi
		current_start="$(process_start_identity "$pid")"
		current_parent="$(process_parent_id "$pid")"
		current_group="$(process_group_id "$pid")"
		process_state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
		if [[ -z "$current_start" || -z "$current_parent" || -z "$current_group" || -z "$process_state" ]]; then
			focus_wrapper_state="unknown"
			return 1
		fi
		focus_wrapper_start="$current_start"
		focus_wrapper_parent="$current_parent"
		focus_wrapper_group="$current_group"
		focus_wrapper_process_state="$process_state"
		if [[ "$current_start" != "$saved_start" || "$current_group" != "$saved_group" ]]; then
			focus_wrapper_state="reused"
		elif [[ "$current_parent" != "$saved_parent" ]]; then
			focus_wrapper_state="unknown"
		elif [[ "$process_state" == Z* ]]; then
			focus_wrapper_state="zombie"
		else
			focus_wrapper_state="owned"
		fi
		return 0
	}
	focus_wait_recorded_pair_retired() {
		local pid_file="$1" identity_file="$2" retirement_mode="${3:-retire}" kill_marker="${4:-}" pair_status signal_sent=0
		for _focus_retire_attempt in $(seq 1 160); do
			focus_classify_recorded_pair "$pid_file" "$identity_file"
			pair_status=$?
			[[ "$pair_status" == "0" ]] || return 1
			case "$focus_pair_state" in
				none|gone|reused|pending-gone) return 0;;
				zombie)
					if [[ "$focus_pair_parent" == "$$" ]]; then
						wait "$focus_pair_pid" 2>/dev/null || true
					fi
					;;
				owned)
					if [[ "$retirement_mode" != "kill_owned_once" ]]; then
						return 1
					fi
					if [[ "$signal_sent" == "0" ]]; then
						focus_target_registration_child_kill_count=$((focus_target_registration_child_kill_count + 1))
						if [[ -n "$kill_marker" ]]; then
							create_owned_fixture_file "$kill_marker" "identity-verified-kill-issued" || return 1
						fi
						focus_classify_recorded_pair "$pid_file" "$identity_file"
						pair_status=$?
						if [[ "$pair_status" != "0" ]]; then
							return 1
						fi
						case "$focus_pair_state" in
							owned)
								kill -KILL "$focus_pair_pid" 2>/dev/null || return 1
								signal_sent=1
								;;
							gone|reused|pending-gone)
								focus_target_registration_child_kill_count=$((focus_target_registration_child_kill_count - 1))
								if [[ -n "$kill_marker" && -e "$kill_marker" ]]; then
									unlink "$kill_marker" || return 1
								fi
								focus_target_registration_kill_marker=""
								return 0
								;;
							zombie)
								focus_target_registration_child_kill_count=$((focus_target_registration_child_kill_count - 1))
								if [[ -n "$kill_marker" && -e "$kill_marker" ]]; then
									unlink "$kill_marker" || return 1
								fi
								focus_target_registration_kill_marker=""
								if [[ "$focus_pair_parent" == "$$" ]]; then
									wait "$focus_pair_pid" 2>/dev/null || true
								fi
								;;
							*) return 1;;
						esac
					fi
					;;
				*) return 1;;
			esac
			sleep 0.05
		done
		return 1
	}
	focus_wait_wrapper_retired() {
		local pid="$1" saved_start="$2" saved_parent="$3" saved_group="$4" wrapper_status
		for _focus_wrapper_retire_attempt in $(seq 1 160); do
			focus_classify_wrapper_identity "$pid" "$saved_start" "$saved_parent" "$saved_group"
			wrapper_status=$?
			[[ "$wrapper_status" == "0" ]] || return 1
			case "$focus_wrapper_state" in
				gone|reused) return 0;;
				zombie)
					if [[ "$focus_wrapper_parent" == "$$" ]]; then
						wait "$focus_wrapper_pid" 2>/dev/null || true
					fi
					;;
				owned) return 1;;
				*) return 1;;
			esac
			sleep 0.05
		done
		return 1
	}
	focus_signal_recorded_identity() {
		local identity_file="$1" pid_file pair_status
		pid_file="${identity_file%.identity}.pid"
		for _focus_initial_scan_attempt in $(seq 1 40); do
			focus_classify_recorded_pair "$pid_file" "$identity_file"
			pair_status=$?
			[[ "$pair_status" == "0" ]] && break
			case "$focus_pair_state" in
				unknown|pending-live) sleep 0.05;;
				*) return 1;;
			esac
		done
		[[ "$pair_status" == "0" ]] || return 1
		case "$focus_pair_state" in
			none|gone|reused|pending-gone) return 0;;
			zombie)
				focus_wait_recorded_pair_retired "$pid_file" "$identity_file"
				return $?
				;;
			owned) ;;
			*) return 1;;
		esac
		pid="$focus_pair_pid"
		kill -TERM "$pid" 2>/dev/null || true
		for _focus_term_attempt in $(seq 1 160); do
			focus_classify_recorded_pair "$pid_file" "$identity_file"
			pair_status=$?
			if [[ "$pair_status" != "0" ]]; then
				case "$focus_pair_state" in
					unknown|pending-live) sleep 0.05; continue;;
					*) return 1;;
				 esac
			fi
			case "$focus_pair_state" in
				gone|reused|pending-gone) return 0;;
				zombie)
					[[ "$focus_pair_parent" == "$$" ]] && wait "$focus_pair_pid" 2>/dev/null || true
					;;
				owned) ;;
				*) return 1;;
			esac
			sleep 0.05
		done
		focus_classify_recorded_pair "$pid_file" "$identity_file"
		pair_status=$?
		[[ "$pair_status" == "0" && "$focus_pair_state" == "owned" ]] || {
			[[ "$focus_pair_state" == "gone" || "$focus_pair_state" == "reused" || "$focus_pair_state" == "pending-gone" ]] && return 0
			return 1
		}
		kill -KILL "$focus_pair_pid" 2>/dev/null || true
		for _focus_kill_attempt in $(seq 1 120); do
			focus_classify_recorded_pair "$pid_file" "$identity_file"
			pair_status=$?
			[[ "$pair_status" == "0" ]] || return 1
			case "$focus_pair_state" in
				gone|reused|pending-gone) return 0;;
				zombie)
					[[ "$focus_pair_parent" == "$$" ]] && wait "$focus_pair_pid" 2>/dev/null || true
					;;
				owned) ;;
				*) return 1;;
			esac
			sleep 0.05
		done
		return 1
	}
	focus_stop_case_wrapper() {
		local pid="$1" saved_start="$2" saved_parent="$3" saved_group="$4" reaped="${5:-0}"
		local wrapper_status
		[[ "$reaped" == "1" ]] && return 0
		focus_classify_wrapper_identity "$pid" "$saved_start" "$saved_parent" "$saved_group"
		wrapper_status=$?
		[[ "$wrapper_status" == "0" ]] || return 1
		case "$focus_wrapper_state" in
			gone|reused) return 0;;
			zombie)
				focus_wait_wrapper_retired "$pid" "$saved_start" "$saved_parent" "$saved_group"
				return $?
				;;
			owned) ;;
			*) return 1;;
		esac
		kill -TERM "$pid" 2>/dev/null || true
		for _focus_wrapper_term_attempt in $(seq 1 40); do
			focus_classify_wrapper_identity "$pid" "$saved_start" "$saved_parent" "$saved_group"
			wrapper_status=$?
			[[ "$wrapper_status" == "0" ]] || return 1
			case "$focus_wrapper_state" in
				gone|reused) return 0;;
				zombie)
					[[ "$focus_wrapper_parent" == "$$" ]] && wait "$focus_wrapper_pid" 2>/dev/null || true
					;;
				owned) ;;
				*) return 1;;
			esac
			sleep 0.05
		done
		focus_classify_wrapper_identity "$pid" "$saved_start" "$saved_parent" "$saved_group"
		wrapper_status=$?
		[[ "$wrapper_status" == "0" && "$focus_wrapper_state" == "owned" ]] || {
			[[ "$focus_wrapper_state" == "gone" || "$focus_wrapper_state" == "reused" ]] && return 0
			return 1
		}
		kill -KILL "$focus_wrapper_pid" 2>/dev/null || true
		for _focus_wrapper_kill_attempt in $(seq 1 120); do
			focus_classify_wrapper_identity "$pid" "$saved_start" "$saved_parent" "$saved_group"
			wrapper_status=$?
			[[ "$wrapper_status" == "0" ]] || return 1
			case "$focus_wrapper_state" in
				gone|reused) return 0;;
				zombie)
					[[ "$focus_wrapper_parent" == "$$" ]] && wait "$focus_wrapper_pid" 2>/dev/null || true
					;;
				owned) ;;
				*) return 1;;
			 esac
			sleep 0.05
		done
		return 1
	}
	focus_cleanup_case_recorded_processes() {
		local case_key="$1" case_dir="$outer_identity_focus_root/$1" role pid_file identity_file cleanup_status=0 pair_status
		for role in holder target runner; do
			pid_file="$case_dir/$role.pid"
			identity_file="$case_dir/$role.identity"
			focus_classify_recorded_pair "$pid_file" "$identity_file"
			pair_status=$?
			if [[ "$focus_pair_state" == "none" ]]; then
				continue
			fi
			if [[ "$pair_status" != "0" ]]; then
				cleanup_status=1
				continue
			fi
			case "$focus_pair_state" in
				owned|zombie)
					if ! focus_signal_recorded_identity "$identity_file"; then
						cleanup_status=1
						continue
					fi
					focus_classify_recorded_pair "$pid_file" "$identity_file"
					pair_status=$?
					;;
				gone|reused|pending-gone) pair_status=0;;
				*) cleanup_status=1; continue;;
			esac
			if [[ "$pair_status" == "0" && ( "$focus_pair_state" == "gone" || "$focus_pair_state" == "reused" || "$focus_pair_state" == "pending-gone" ) ]]; then
				unlink "$pid_file" || cleanup_status=1
				unlink "$identity_file" || cleanup_status=1
			else
				cleanup_status=1
			fi
		done
		return "$cleanup_status"
	}
	focus_cleanup_case_handoff() {
		local case_key="$1" case_dir="$outer_identity_focus_root/$1" marker handoff_root child remaining allow_missing="${2:-0}"
		if [[ ! -e "$case_dir" ]]; then
			return 0
		fi
		[[ -d "$case_dir" && ! -L "$case_dir" ]] || return 1
		marker="$case_dir/handoff.root"
		if [[ ! -e "$marker" && ! -L "$marker" ]]; then
			[[ "$allow_missing" == "1" ]] || return 1
			return 0
		fi
		[[ ! -L "$marker" && -s "$marker" ]] || return 1
		handoff_root="$(<"$marker")"
		[[ -n "$handoff_root" && "$handoff_root" != "pending" ]] || return 1
		if [[ ! -e "$handoff_root" ]]; then
			return 0
		fi
		validate_owned_fixture_root "$handoff_root" || return 1
		for child in owner.lease handoff.json; do
			if [[ -e "$handoff_root/$child" ]]; then
				[[ ! -L "$handoff_root/$child" && -f "$handoff_root/$child" ]] || return 1
				[[ "$(stat -f '%Su' "$handoff_root/$child" 2>/dev/null || true)" == "$(id -un)" ]] || return 1
				unlink "$handoff_root/$child" || return 1
			fi
		done
		remaining="$(find "$handoff_root" -mindepth 1 -print -quit 2>/dev/null)" || return 1
		[[ -z "$remaining" ]] || return 1
		rmdir "$handoff_root" || return 1
		[[ ! -e "$handoff_root" ]]
	}
	focus_cleanup_case_child_logs() {
		local case_key="$1" case_dir="$outer_identity_focus_root/$1" child_log
		[[ -d "$case_dir" && ! -L "$case_dir" ]] || return 0
		for child_log in "$case_dir"/tsuri_title_exterior_visual_qa_persist_child.*; do
			[[ -e "$child_log" ]] || continue
			[[ -f "$child_log" && ! -L "$child_log" ]] || return 1
			unlink "$child_log" || return 1
			[[ ! -e "$child_log" && ! -L "$child_log" ]] || return 1
		done
	}
	focus_cleanup_case_resources() {
		local case_key="$1" case_pid="$2" case_start="$3" case_parent="$4" case_group="$5" wrapper_reaped="${6:-0}" cleanup_status=0 wrapper_state
		focus_stop_case_wrapper "$case_pid" "$case_start" "$case_parent" "$case_group" "$wrapper_reaped" || cleanup_status=1
		if [[ "$wrapper_reaped" != "1" ]]; then
			wrapper_state="$(ps -o stat= -p "$case_pid" 2>/dev/null | tr -d ' ' || true)"
			if ! kill -0 "$case_pid" 2>/dev/null || [[ "$wrapper_state" == Z* ]]; then
				wait "$case_pid" 2>/dev/null || true
			fi
		fi
		focus_cleanup_case_recorded_processes "$case_key" || cleanup_status=1
		focus_cleanup_case_handoff "$case_key" || cleanup_status=1
		focus_cleanup_case_child_logs "$case_key" || cleanup_status=1
		return "$cleanup_status"
	}
	focus_assert_case_processes_gone() {
		local case_key="$1" case_dir="$outer_identity_focus_root/$1" role pid_file identity_file
		for role in runner target holder; do
			pid_file="$case_dir/$role.pid"
			identity_file="$case_dir/$role.identity"
			focus_wait_recorded_pair_retired "$pid_file" "$identity_file" || return 1
		done
	}
	focus_assert_case_wrapper_gone() {
		local case_key="$1" pid_file="$outer_identity_focus_root/$1.wrapper.pid" identity_file="$outer_identity_focus_root/$1.wrapper.identity"
		local pid saved_start saved_parent saved_group
		if [[ ! -e "$pid_file" && ! -L "$pid_file" && ! -e "$identity_file" && ! -L "$identity_file" ]]; then
			return 0
		fi
		[[ -f "$pid_file" && ! -L "$pid_file" && -s "$pid_file" ]] || return 1
		[[ -f "$identity_file" && ! -L "$identity_file" && -s "$identity_file" ]] || return 1
		pid="$(<"$pid_file")"
		IFS='|' read -r _saved_pid saved_start saved_parent saved_group <"$identity_file"
		[[ "$pid" =~ ^[0-9]+$ && "$pid" == "$_saved_pid" ]] || return 1
		focus_wait_wrapper_retired "$pid" "$saved_start" "$saved_parent" "$saved_group"
	}
	focus_reap_known_direct_wrapper() {
		local pid="$1" parent
		[[ "$pid" =~ ^[0-9]+$ ]] || return 1
		if kill -0 "$pid" 2>/dev/null; then
			parent="$(process_parent_id "$pid")"
			# Stable identity could not be reserved. The shell job table plus the
			# still-direct parent boundary is the only emergency authority here.
			[[ "$parent" == "$$" ]] || return 1
			kill -KILL "$pid" 2>/dev/null || true
		fi
		wait "$pid" 2>/dev/null || true
		! kill -0 "$pid" 2>/dev/null
	}
	focus_wait_case_processes_gone() {
		local case_key="$1"
		for _focus_gone_attempt in $(seq 1 120); do
			if focus_assert_case_processes_gone "$case_key" && focus_assert_case_wrapper_gone "$case_key"; then
				return 0
			fi
			sleep 0.05
		done
		return 1
	}
	focus_write_case_trace() {
		local case_key="$1" phase trace_path trace_value=""
		trace_path="$outer_identity_focus_root/$case_key.parent.trace"
		[[ -e "$trace_path" ]] || return 1
		[[ -s "$trace_path" ]] && trace_value="$(<"$trace_path")$'\n'"
		write_owned_fixture_file "$trace_path" "${trace_value}$(date +%s)|$phase"
	}
		focus_finish_case() {
			local case_key="$1" case_status="$2" expected_status="$3" case_pid="$4" case_start="$5" case_parent="$6" case_group="$7"
			if [[ "$case_status" == "$expected_status" ]] && focus_assert_case_processes_gone "$case_key"; then
				focus_cleanup_case_resources "$case_key" "$case_pid" "$case_start" "$case_parent" "$case_group" 1 || return 125
				focus_assert_case_wrapper_gone "$case_key" || return 125
				if [[ "$case_key" == "timeout" ]]; then
					create_owned_fixture_file "$outer_identity_focus_root/timeout.cleanup.success" "cleanup-complete" || return 125
				fi
				return "$case_status"
			fi
			focus_cleanup_case_resources "$case_key" "$case_pid" "$case_start" "$case_parent" "$case_group" 1 || return 125
			focus_assert_case_processes_gone "$case_key" || return 125
			focus_assert_case_wrapper_gone "$case_key" || return 125
			if [[ "$case_status" == "$expected_status" ]]; then
				if [[ "$case_key" == "timeout" ]]; then
					create_owned_fixture_file "$outer_identity_focus_root/timeout.cleanup.success" "cleanup-complete" || return 125
				fi
				return "$case_status"
			fi
			return 125
		}
	run_outer_identity_case_bounded() {
		local case_name="$1" case_key case_record case_identity case_log expected_status case_attempts=240
		local case_pid case_start case_parent case_group case_state current_start current_parent current_group current_sample previous_sample="" case_status=125 finish_status bookkeeping_status=0
		local stable_samples=0 wrapper_identity_status=1 cleanup_status=0 mismatch_status=0 negative_status=0 saved_group bookkeeping_marker_value correct_marker_value
		case "$case_name" in
			--outer-runner-identity-exec-case) case_key=exec; expected_status=143;;
			--outer-runner-empty-snapshot-case) case_key=empty; expected_status=143;;
			--outer-runner-reservation-failure-case) case_key=reservation; expected_status=0;;
			--outer-runner-bookkeeping-failure-case) case_key=bookkeeping; expected_status=125;;
			--outer-runner-timeout-case) case_key=timeout; expected_status=125; case_attempts=240;;
			--outer-runner-cleanup-delete-failure-case) case_key=delete-failure; expected_status=0;;
			*) return 125;;
		esac
		case_record="$outer_identity_focus_root/$case_key.wrapper.pid"
		case_log="$outer_identity_focus_root/$case_key.log"
		create_owned_fixture_file "$outer_identity_focus_root/$case_key.parent.trace" "start" || return 125
		TSURI_TITLE_EXTERIOR_FOCUS_ROOT="$outer_identity_focus_root" bash "$0" "$case_name" >"$case_log" 2>&1 &
		case_pid=$!
		focus_write_case_trace "$case_key" "spawned:$case_pid" || bookkeeping_status=1
		create_owned_fixture_file "$case_record" "$case_pid" || bookkeeping_status=1
		# Reserve the wrapper with two identical PID/start/parent/PGID samples.
		# command is deliberately not part of ownership: the child may exec while
		# this parent is recording it.
		for _wrapper_reserve_attempt in $(seq 1 120); do
			current_start="$(process_start_identity "$case_pid")"
			current_parent="$(process_parent_id "$case_pid")"
			current_group="$(process_group_id "$case_pid")"
			if [[ -n "$current_start" && "$current_parent" == "$$" && "$current_group" =~ ^[0-9]+$ ]]; then
				current_sample="$current_start|$current_parent|$current_group"
				if [[ "$current_sample" == "$previous_sample" ]]; then
					stable_samples=$((stable_samples + 1))
				else
					previous_sample="$current_sample"
					stable_samples=1
				fi
				if [[ "$stable_samples" -ge 2 ]]; then
					case_start="$current_start"
					case_parent="$current_parent"
					case_group="$current_group"
					wrapper_identity_status=0
					break
				fi
			else
				previous_sample=""
				stable_samples=0
			fi
			sleep 0.01
		done
		if [[ "$wrapper_identity_status" == "0" ]]; then
			case_identity="$outer_identity_focus_root/$case_key.wrapper.identity"
			create_owned_fixture_file "$case_identity" "$case_pid|$case_start|$case_parent|$case_group" || bookkeeping_status=1
			focus_write_case_trace "$case_key" "wrapper-identity:$case_start:$case_parent:$case_group" || bookkeeping_status=1
		else
			focus_write_case_trace "$case_key" "wrapper-identity-failed" || bookkeeping_status=1
		fi
		[[ "$case_key" == "bookkeeping" ]] && bookkeeping_status=1
		if [[ "$wrapper_identity_status" != "0" ]]; then
			if focus_reap_known_direct_wrapper "$case_pid"; then
				focus_write_case_trace "$case_key" "direct-wrapper-reaped" || bookkeeping_status=1
			else
				bookkeeping_status=1
			fi
		fi
		if [[ "$case_key" == "bookkeeping" && "$wrapper_identity_status" == "0" ]]; then
			# Negative PID/identity join: the recorded PID is the parent itself but
			# the identity names the wrapper. It must refuse to signal either PID.
			local mismatch_dir="$outer_identity_focus_root/bookkeeping"
			local mismatch_pid_file="$mismatch_dir/runner.pid" mismatch_identity_file="$mismatch_dir/runner.identity"
			mkdir -m 700 "$mismatch_dir" || bookkeeping_status=1
			create_owned_fixture_file "$mismatch_pid_file" "$$" || bookkeeping_status=1
			create_owned_fixture_file "$mismatch_identity_file" "$case_pid|mismatch|$$|$case_group" || bookkeeping_status=1
			if [[ "$bookkeeping_status" == "1" && -d "$mismatch_dir" && -f "$mismatch_pid_file" && -f "$mismatch_identity_file" ]]; then
				focus_cleanup_case_recorded_processes bookkeeping
				mismatch_status=$?
				[[ "$mismatch_status" != "0" ]] || negative_status=1
				if [[ "$mismatch_status" != "0" && "$(kill -0 "$$" 2>/dev/null; echo $?)" == "0" ]]; then
					create_owned_fixture_file "$outer_identity_focus_root/bookkeeping.pid-identity-mismatch.refused" "refused" || bookkeeping_status=1
				else
					negative_status=1
				fi
			else
				negative_status=1
			fi
			if [[ -e "$mismatch_pid_file" || -L "$mismatch_pid_file" ]]; then unlink "$mismatch_pid_file" || bookkeeping_status=1; fi
			if [[ -e "$mismatch_identity_file" || -L "$mismatch_identity_file" ]]; then unlink "$mismatch_identity_file" || bookkeeping_status=1; fi
			rmdir "$mismatch_dir" || bookkeeping_status=1

			# Negative PGID identity: the wrapper stays live while the saved PGID is
			# wrong, so cleanup must refuse to signal it. The owner then restores the
			# verified PGID and performs the exact cleanup.
			saved_group="$case_group"
			case_group="$((saved_group + 1))"
			for _bookkeeping_marker_attempt in $(seq 1 120); do
				[[ -f "$outer_identity_focus_root/bookkeeping.term.count" ]] && break
				sleep 0.01
			done
			focus_cleanup_case_resources bookkeeping "$case_pid" "$case_start" "$case_parent" "$case_group" 0
			mismatch_status=$?
			bookkeeping_marker_value="$(cat "$outer_identity_focus_root/bookkeeping.term.count" 2>/dev/null || true)"
			case_state="$(ps -o stat= -p "$case_pid" 2>/dev/null | tr -d ' ' || true)"
			current_start="$(process_start_identity "$case_pid")"
			current_parent="$(process_parent_id "$case_pid")"
			current_group="$(process_group_id "$case_pid")"
			create_owned_fixture_file "$outer_identity_focus_root/bookkeeping.pgid-mismatch.observation" "$mismatch_status|$bookkeeping_marker_value|$case_state|$current_start|$current_parent|$current_group|$case_start|$case_parent|$saved_group" || bookkeeping_status=1
			if [[ "$bookkeeping_marker_value" != "0" || "$case_state" == Z* || -z "$current_start" || "$current_start" != "$case_start" || "$current_parent" != "$case_parent" || "$current_group" != "$saved_group" ]] || ! kill -0 "$case_pid" 2>/dev/null; then
				bookkeeping_status=1
			else
				create_owned_fixture_file "$outer_identity_focus_root/bookkeeping.pgid-mismatch.refused" "refused" || bookkeeping_status=1
			fi
			case_group="$saved_group"
			focus_cleanup_case_resources bookkeeping "$case_pid" "$case_start" "$case_parent" "$case_group" 0
			cleanup_status=$?
			correct_marker_value="$(cat "$outer_identity_focus_root/bookkeeping.term.count" 2>/dev/null || true)"
			if [[ "$cleanup_status" == "0" ]] && [[ "$correct_marker_value" =~ ^[1-9][0-9]*$ ]] && ! kill -0 "$case_pid" 2>/dev/null; then
				create_owned_fixture_file "$outer_identity_focus_root/bookkeeping.pgid-mismatch.signal-observed" "$correct_marker_value" || cleanup_status=1
				create_owned_fixture_file "$outer_identity_focus_root/bookkeeping.cleanup.success" "cleanup-complete" || cleanup_status=1
			else
				cleanup_status=1
			fi
			[[ "$negative_status" == "0" ]] || bookkeeping_status=1
			[[ "$cleanup_status" == "0" ]] || bookkeeping_status=1
			return 125
		fi
		if [[ "$bookkeeping_status" != "0" ]]; then
			if [[ "$wrapper_identity_status" == "0" ]]; then
				focus_cleanup_case_resources "$case_key" "$case_pid" "$case_start" "$case_parent" "$case_group" 0
				cleanup_status=$?
			else
				cleanup_status=1
			fi
			if [[ "$cleanup_status" == "0" ]] && focus_assert_case_wrapper_gone "$case_key"; then
				create_owned_fixture_file "$outer_identity_focus_root/$case_key.cleanup.success" "cleanup-complete" || cleanup_status=1
			else
				cleanup_status=1
			fi
			[[ "$cleanup_status" == "0" ]] || return 125
			return 125
		fi
		if [[ "$case_key" == "timeout" ]]; then
			for _timeout_ready_attempt in $(seq 1 120); do
				[[ -s "$outer_identity_focus_root/timeout.ready" ]] && break
				sleep 0.05
			done
			if [[ ! -s "$outer_identity_focus_root/timeout.ready" ]]; then
				focus_cleanup_case_resources "$case_key" "$case_pid" "$case_start" "$case_parent" "$case_group" 0
				cleanup_status=$?
				if [[ "$cleanup_status" == "0" ]] && focus_assert_case_wrapper_gone "$case_key"; then
					create_owned_fixture_file "$outer_identity_focus_root/timeout.cleanup.success" "cleanup-complete" || cleanup_status=1
				fi
				return 125
			fi
		fi
		for _case_attempt in $(seq 1 "$case_attempts"); do
			if ! kill -0 "$case_pid" 2>/dev/null; then
				wait "$case_pid" 2>/dev/null
				case_status=$?
				focus_write_case_trace "$case_key" "wrapper-gone:$case_status" || true
				focus_finish_case "$case_key" "$case_status" "$expected_status" "$case_pid" "$case_start" "$case_parent" "$case_group"
				finish_status=$?
				focus_write_case_trace "$case_key" "finish:$finish_status" || true
				return "$finish_status"
			fi
			case_state="$(ps -o stat= -p "$case_pid" 2>/dev/null | tr -d ' ' || true)"
			if [[ "$case_state" == Z* ]]; then
				wait "$case_pid" 2>/dev/null
				case_status=$?
				focus_write_case_trace "$case_key" "wrapper-zombie:$case_status" || true
				focus_finish_case "$case_key" "$case_status" "$expected_status" "$case_pid" "$case_start" "$case_parent" "$case_group"
				finish_status=$?
				focus_write_case_trace "$case_key" "finish:$finish_status" || true
				return "$finish_status"
			fi
			sleep 0.05
		done
		# Timeout cleanup first revalidates the shell case PID, then waits/reaps
		# that known job. Its recorded runner/target/holder identities are cleaned
		# separately below; a case wrapper alone is not an ownership boundary for
		# those descendants.
		focus_write_case_trace "$case_key" "case-timeout" || true
		focus_cleanup_case_resources "$case_key" "$case_pid" "$case_start" "$case_parent" "$case_group" 0
		cleanup_status=$?
		focus_write_case_trace "$case_key" "timeout-wrapper-reaped" || true
		focus_write_case_trace "$case_key" "timeout-recorded-cleanup" || true
		if [[ "$cleanup_status" == "0" ]] && focus_wait_case_processes_gone "$case_key"; then
			create_owned_fixture_file "$outer_identity_focus_root/$case_key.cleanup.success" "cleanup-complete" || cleanup_status=1
		else
			cleanup_status=1
		fi
		[[ "$cleanup_status" == "0" ]] || return 125
		return 125
	}
	focus_assert_outer_identity_residue_zero() {
		local case_name handoff_record residue_path cleanup_marker
		for case_name in exec empty reservation bookkeeping timeout delete-failure; do
			focus_assert_case_processes_gone "$case_name" || return 1
			focus_assert_case_wrapper_gone "$case_name" || return 1
			if [[ "$case_name" == "bookkeeping" || "$case_name" == "timeout" ]]; then
				cleanup_marker="$outer_identity_focus_root/$case_name.cleanup.success"
				[[ -f "$cleanup_marker" && ! -L "$cleanup_marker" && "$(<"$cleanup_marker")" == "cleanup-complete" ]] || return 1
			fi
			if [[ "$case_name" == "bookkeeping" ]]; then
				[[ -f "$outer_identity_focus_root/bookkeeping.pid-identity-mismatch.refused" && ! -L "$outer_identity_focus_root/bookkeeping.pid-identity-mismatch.refused" && "$(<"$outer_identity_focus_root/bookkeeping.pid-identity-mismatch.refused")" == "refused" ]] || return 1
				[[ -f "$outer_identity_focus_root/bookkeeping.pgid-mismatch.refused" && ! -L "$outer_identity_focus_root/bookkeeping.pgid-mismatch.refused" && "$(<"$outer_identity_focus_root/bookkeeping.pgid-mismatch.refused")" == "refused" ]] || return 1
				[[ -f "$outer_identity_focus_root/bookkeeping.pgid-mismatch.signal-observed" && ! -L "$outer_identity_focus_root/bookkeeping.pgid-mismatch.signal-observed" && "$(<"$outer_identity_focus_root/bookkeeping.pgid-mismatch.signal-observed")" =~ ^[1-9][0-9]*$ ]] || return 1
			fi
			handoff_record="$outer_identity_focus_root/$case_name/handoff.root"
			if [[ -e "$handoff_record" ]]; then
				[[ ! -L "$handoff_record" && -s "$handoff_record" ]] || return 1
				[[ "$(<"$handoff_record")" != "pending" && ! -e "$(<"$handoff_record")" ]] || return 1
			fi
		done
		residue_path="$(find "$outer_identity_focus_root" -type f \( -name 'owner.lease' -o -name 'handoff.json' -o -name 'tsuri_title_exterior_visual_qa_persist_child.*' \) -print -quit)" || return 1
		[[ -z "$residue_path" ]]
	}
	focus_reserve_target_process() {
		local pid="$1" previous_sample="" current_sample current_start current_parent current_group stable_samples=0
		focus_test_start=""
		focus_test_parent=""
		focus_test_group=""
		for _focus_target_reserve_attempt in $(seq 1 120); do
			current_start="$(process_start_identity "$pid")"
			current_parent="$(process_parent_id "$pid")"
			current_group="$(process_group_id "$pid")"
			if [[ -n "$current_start" && "$current_parent" == "$$" && "$current_group" =~ ^[0-9]+$ ]]; then
				current_sample="$current_start|$current_parent|$current_group"
				if [[ "$current_sample" == "$previous_sample" ]]; then
					stable_samples=$((stable_samples + 1))
				else
					previous_sample="$current_sample"
					stable_samples=1
				fi
				if [[ "$stable_samples" -ge 2 ]]; then
					focus_test_start="$current_start"
					focus_test_parent="$current_parent"
					focus_test_group="$current_group"
					return 0
				fi
			else
				previous_sample=""
				stable_samples=0
			fi
			sleep 0.01
		done
		return 1
	}
	focus_target_process_pid=""
	focus_target_process_start=""
	focus_target_process_parent=""
	focus_target_process_group=""
	focus_target_extra_pid=""
	focus_target_extra_start=""
	focus_target_extra_parent=""
	focus_target_extra_group=""
	focus_target_extra_reparentable=0
	focus_target_extra_pair_case=""
	focus_target_signal_marker=""
	focus_target_cleanup_entry_marker=""
	focus_target_cleanup_entry_ack=""
	focus_target_signal_sender_pid=""
	focus_target_registration_in_progress=0
	focus_target_registration_case=""
	focus_target_registration_child_pid=""
	focus_target_registration_child_identity=""
	focus_target_registration_force_failure=0
	focus_target_registration_force_child_pair_failure=0
	focus_target_registration_force_holder_failure=0
	focus_target_registration_kill_marker=""
	focus_target_registration_child_kill_count=0
	focus_registration_holder_start=""
	focus_registration_holder_group=""
	focus_registration_holder_used_kill=0
	focus_target_pending_signal=0
	focus_target_handle_signal() {
		trap '' HUP INT TERM
		local signal_status="$1"
		# The first command in the handler closes the second-signal window. The
		# registration fixture may defer the first signal, but every later signal
		# remains ignored until the common EXIT teardown is complete.
		if [[ "$focus_target_registration_in_progress" == "1" ]]; then
			if [[ "$focus_target_pending_signal" == "0" ]]; then
				focus_target_pending_signal="$signal_status"
			fi
			trap 'focus_target_handle_signal 129' HUP
			trap 'focus_target_handle_signal 130' INT
			trap 'focus_target_handle_signal 143' TERM
			return 0
		fi
		exit "$signal_status"
	}
	focus_target_register_process() {
		local pid="$1"
		focus_target_process_pid="$pid"
		focus_target_process_start=""
		focus_target_process_parent=""
		focus_target_process_group=""
		if [[ "$focus_target_registration_force_failure" == "1" ]]; then
			return 1
		fi
		if focus_reserve_target_process "$pid"; then
			focus_target_process_start="$focus_test_start"
			focus_target_process_parent="$focus_test_parent"
			focus_target_process_group="$focus_test_group"
			return 0
		fi
		return 1
	}
	focus_target_clear_process() {
		focus_target_process_pid=""
		focus_target_process_start=""
		focus_target_process_parent=""
		focus_target_process_group=""
	}
	focus_reserve_registration_holder_identity() {
		local pid="$1" previous_sample="" current_sample current_start current_parent current_group stable_samples=0
		focus_registration_holder_start=""
		focus_registration_holder_group=""
		[[ "$focus_target_registration_force_holder_failure" == "1" ]] && return 1
		for _registration_holder_attempt in $(seq 1 40); do
			current_start="$(process_start_identity "$pid")"
			current_parent="$(process_parent_id "$pid")"
			current_group="$(process_group_id "$pid")"
			if [[ -n "$current_start" && "$current_parent" == "$$" && "$current_group" =~ ^[0-9]+$ ]]; then
				current_sample="$current_start|$current_parent|$current_group"
				if [[ "$current_sample" == "$previous_sample" ]]; then
					stable_samples=$((stable_samples + 1))
				else
					previous_sample="$current_sample"
					stable_samples=1
				fi
				if [[ "$stable_samples" -ge 2 ]]; then
					focus_registration_holder_start="$current_start"
					focus_registration_holder_group="$current_group"
					return 0
				fi
			else
				previous_sample=""
				stable_samples=0
			fi
			sleep 0.01
		done
		return 1
	}
	focus_prepare_registration_child_pair() {
		local case_dir="$outer_identity_focus_root/$focus_target_registration_case" pid_file identity_file pid previous_sample="" current_sample current_start current_parent current_group stable_samples=0
		focus_target_registration_child_identity=""
		[[ "$focus_target_registration_force_child_pair_failure" == "1" ]] && return 1
		[[ -n "$focus_target_registration_child_pid" ]] || return 0
		pid_file="$case_dir/child.pid"
		identity_file="$case_dir/child.identity"
		[[ -f "$pid_file" && ! -L "$pid_file" && -s "$pid_file" ]] || return 1
		pid="$(<"$pid_file")"
		[[ "$pid" =~ ^[0-9]+$ && "$pid" == "$focus_target_registration_child_pid" ]] || return 1
		for _registration_child_attempt in $(seq 1 40); do
			current_start="$(process_start_identity "$pid")"
			current_parent="$(process_parent_id "$pid")"
			current_group="$(process_group_id "$pid")"
			if [[ -n "$current_start" && "$current_parent" == "$focus_target_process_pid" && "$current_group" =~ ^[0-9]+$ ]]; then
				current_sample="$current_start|$current_parent|$current_group"
				if [[ "$current_sample" == "$previous_sample" ]]; then
					stable_samples=$((stable_samples + 1))
				else
					previous_sample="$current_sample"
					stable_samples=1
				fi
				if [[ "$stable_samples" -ge 2 ]]; then
					create_owned_fixture_file "$identity_file" "$pid|$current_start|$current_parent|$current_group" || return 1
					focus_target_registration_child_identity="$identity_file"
					return 0
				fi
			else
				previous_sample=""
				stable_samples=0
			fi
			sleep 0.01
		done
		return 1
	}
	focus_stop_registration_holder_fallback() {
		local pid="$1" saved_start="$2" saved_group="$3" holder_status
		focus_registration_holder_used_kill=0
		[[ "$(process_parent_id "$pid")" == "$$" ]] || return 1
		kill -TERM "$pid" 2>/dev/null || return 1
		for _registration_holder_term_attempt in $(seq 1 40); do
			focus_classify_wrapper_identity "$pid" "$saved_start" "$$" "$saved_group"
			holder_status=$?
			if [[ "$holder_status" != "0" ]]; then
				case "$focus_wrapper_state" in
					unknown) sleep 0.05; continue;;
					*) return 1;;
				esac
			fi
			case "$focus_wrapper_state" in
				gone) wait "$pid" 2>/dev/null || true; return 0;;
				reused) return 0;;
				zombie)
					[[ "$focus_wrapper_parent" == "$$" ]] && wait "$pid" 2>/dev/null || true
					;;
				owned) ;;
				*) return 1;;
			esac
			sleep 0.05
		done
		focus_classify_wrapper_identity "$pid" "$saved_start" "$$" "$saved_group"
		holder_status=$?
		[[ "$holder_status" == "0" && "$focus_wrapper_state" == "owned" && "$focus_wrapper_parent" == "$$" ]] || return 1
		kill -KILL "$pid" 2>/dev/null || return 1
		focus_registration_holder_used_kill=1
		for _registration_holder_kill_attempt in $(seq 1 120); do
			focus_classify_wrapper_identity "$pid" "$saved_start" "$$" "$saved_group"
			holder_status=$?
			if [[ "$holder_status" != "0" ]]; then
				case "$focus_wrapper_state" in
					unknown) sleep 0.05; continue;;
					*) return 1;;
				esac
			fi
			case "$focus_wrapper_state" in
				gone) wait "$pid" 2>/dev/null || true; return 0;;
				reused) return 0;;
				zombie)
					[[ "$focus_wrapper_parent" == "$$" ]] && wait "$pid" 2>/dev/null || true
					;;
				owned) ;;
				*) return 1;;
			esac
			sleep 0.05
		done
		return 1
	}
	focus_retire_registration_child_pair() {
		local identity_file="$focus_target_registration_child_identity" pid_file pair_status
		[[ -n "$identity_file" ]] || return 0
		pid_file="${identity_file%.identity}.pid"
		focus_classify_recorded_pair "$pid_file" "$identity_file"
		pair_status=$?
		[[ "$pair_status" == "0" ]] || return 1
		case "$focus_pair_state" in
			none|gone|reused|pending-gone) ;;
			zombie)
				# A holder KILL may have already made the child a zombie. It is
				# not an owned live process anymore, so never KILL it; only
				# reclassify until the parent reaps it or the recorded PID retires.
				focus_wait_recorded_pair_retired "$pid_file" "$identity_file" || return 1
				;;
			owned)
				if [[ "$focus_registration_holder_used_kill" == "1" ]]; then
					focus_wait_recorded_pair_retired "$pid_file" "$identity_file" kill_owned_once "$focus_target_registration_kill_marker" || return 1
				else
					focus_signal_recorded_identity "$identity_file" || return 1
				fi
				;;
			*) return 1;;
		esac
		unlink "$pid_file" || return 1
		unlink "$identity_file" || return 1
		focus_target_registration_child_pid=""
		focus_target_registration_child_identity=""
	}
	focus_target_cleanup() {
		trap '' HUP INT TERM
		local status="$1" cleanup_status=0 current_parent extra_status case_key registration_child_state holder_status child_status registration_cleanup_handled=0
		trap - EXIT
		set +e
		if [[ -n "$focus_target_cleanup_entry_marker" ]]; then
			create_owned_fixture_file "$focus_target_cleanup_entry_marker" "cleanup-entry" || cleanup_status=1
			if [[ -n "$focus_target_cleanup_entry_ack" ]]; then
				for _entry_ack_attempt in $(seq 1 120); do
					[[ -e "$focus_target_cleanup_entry_ack" ]] && break
					sleep 0.01
				done
				[[ -e "$focus_target_cleanup_entry_ack" ]] || cleanup_status=1
			fi
		fi
		if [[ "$focus_target_registration_in_progress" == "1" && -n "$focus_target_registration_case" && -n "$focus_target_process_pid" ]]; then
			registration_cleanup_handled=1
			holder_status=1
			child_status=1
			focus_prepare_registration_child_pair
			child_status=$?
			if [[ -n "$focus_target_process_start" && -n "$focus_target_process_parent" && -n "$focus_target_process_group" ]]; then
				focus_stop_case_wrapper "$focus_target_process_pid" "$focus_target_process_start" "$focus_target_process_parent" "$focus_target_process_group" 0
				holder_status=$?
			else
				if focus_reserve_registration_holder_identity "$focus_target_process_pid"; then
					focus_stop_registration_holder_fallback "$focus_target_process_pid" "$focus_registration_holder_start" "$focus_registration_holder_group"
					holder_status=$?
				fi
			fi
			if [[ "$holder_status" == "0" && -n "$focus_target_registration_child_identity" ]]; then
				focus_retire_registration_child_pair
				child_status=$?
			fi
			if [[ "$holder_status" != "0" || "$child_status" != "0" ]]; then
				cleanup_status=1
			else
				focus_target_clear_process
				focus_target_registration_child_pid=""
			fi
		fi
		if [[ -n "$focus_target_signal_marker" ]]; then
			create_owned_fixture_file "$focus_target_signal_marker" "cleanup-start" || cleanup_status=1
		fi
		if [[ -n "$focus_target_extra_pid" ]]; then
			if [[ "$focus_target_extra_reparentable" == "1" && -n "$focus_target_extra_pair_case" && -f "$outer_identity_focus_root/$focus_target_extra_pair_case/runner.pid" && -f "$outer_identity_focus_root/$focus_target_extra_pair_case/runner.identity" ]]; then
				focus_signal_recorded_identity "$outer_identity_focus_root/$focus_target_extra_pair_case/runner.identity"
				extra_status=$?
			else
				focus_stop_case_wrapper "$focus_target_extra_pid" "$focus_target_extra_start" "$focus_target_extra_parent" "$focus_target_extra_group" 0
				extra_status=$?
				wait "$focus_target_extra_pid" 2>/dev/null || true
			fi
			[[ "$extra_status" == "0" ]] || cleanup_status=1
		fi
		if [[ "$registration_cleanup_handled" != "1" && -n "$focus_target_process_pid" ]]; then
			if [[ -n "$focus_target_process_start" ]]; then
				focus_stop_case_wrapper "$focus_target_process_pid" "$focus_target_process_start" "$focus_target_process_parent" "$focus_target_process_group" 0 || cleanup_status=1
			else
				current_parent="$(process_parent_id "$focus_target_process_pid")"
				if [[ "$current_parent" == "$$" ]]; then
					kill -KILL "$focus_target_process_pid" 2>/dev/null || true
				else
					cleanup_status=1
				fi
			fi
			wait "$focus_target_process_pid" 2>/dev/null || true
		fi
		if [[ -n "$focus_target_signal_sender_pid" ]]; then
			wait "$focus_target_signal_sender_pid" 2>/dev/null || true
		fi
		# Every targeted case uses this same post-process teardown. It is safe to
		# remove a case directory only after its recorded process pairs and
		# handoff/lease/log resources have been identity-checked and retired.
		for case_key in pending-invalid zombie reparent registration-before-signal registration-failure-zombie registration-failure-reparent registration-failure-child-prep registration-failure-holder-fallback registration-failure-child-zombie registration-failure-child-kill-race record-pair pgid tristate normal-success double-signal cleanup-entry-signal forced-failure cleanup-failure-preserve; do
			if [[ -d "$outer_identity_focus_root/$case_key" && ! -L "$outer_identity_focus_root/$case_key" ]]; then
				focus_cleanup_case_recorded_processes "$case_key" || cleanup_status=1
				case "$case_key" in
					pending-invalid|zombie|reparent|registration-before-signal|registration-failure-zombie|registration-failure-reparent|registration-failure-child-prep|registration-failure-holder-fallback|registration-failure-child-zombie|registration-failure-child-kill-race|record-pair|pgid|tristate|double-signal|cleanup-entry-signal|forced-failure|cleanup-failure-preserve)
						focus_cleanup_case_handoff "$case_key" 1 || cleanup_status=1
						;;
					*)
						focus_cleanup_case_handoff "$case_key" || cleanup_status=1
						;;
				 esac
				focus_cleanup_case_child_logs "$case_key" || cleanup_status=1
			fi
		done
		# Preserve the owned diagnostic root whenever any process, pair, lease, or
		# log retirement failed. Deleting it is authorized only after every
		# identity-bound cleanup above has succeeded; this keeps the recovery
		# records available for the sticky rc125 path.
		if [[ "$cleanup_status" == "0" && -n "$focus_target_registration_kill_marker" ]]; then
			if [[ "$focus_target_registration_child_kill_count" != "1" || ! -f "$focus_target_registration_kill_marker" || -L "$focus_target_registration_kill_marker" || "$(<"$focus_target_registration_kill_marker")" != "identity-verified-kill-issued" ]]; then
				cleanup_status=1
			else
				echo "B1e registration child-kill-count=$focus_target_registration_child_kill_count identity-verified-kill=1" >&2
			fi
		fi
		if [[ "$cleanup_status" == "0" ]]; then
			if [[ -d "$outer_identity_focus_root" && ! -L "$outer_identity_focus_root" ]]; then
				if validate_owned_fixture_root "$outer_identity_focus_root"; then
					find "$outer_identity_focus_root" -depth -delete || cleanup_status=1
				else
					cleanup_status=1
				fi
			fi
			[[ ! -e "$outer_identity_focus_root" && ! -L "$outer_identity_focus_root" ]] || cleanup_status=1
		fi
		if [[ "$cleanup_status" != "0" ]]; then
			echo "B1e target cleanup preserved owned root: $outer_identity_focus_root" >&2
			status=125
		fi
		exit "$status"
	}
	focus_targeted_pending_invalid_case() {
		local case_dir="$outer_identity_focus_root/pending-invalid" pid pid_file identity_file pair_status
		mkdir -m 700 "$case_dir"
		pid_file="$case_dir/runner.pid"
		identity_file="$case_dir/runner.identity"
		sleep 30 &
		pid=$!
		focus_target_process_pid="$pid"
		create_owned_fixture_file "$pid_file" "not-a-pid"
		create_owned_fixture_file "$identity_file" "pending"
		focus_cleanup_case_recorded_processes pending-invalid
		pair_status=$?
		[[ "$pair_status" != "0" && ! -e "$case_dir/success" && ! -L "$case_dir/success" ]] || return 1
		kill -0 "$pid" 2>/dev/null || return 1
		unlink "$pid_file" || return 1
		unlink "$identity_file" || return 1
		kill -KILL "$pid" 2>/dev/null || true
		wait "$pid" 2>/dev/null || true
		focus_target_clear_process
		! kill -0 "$pid" 2>/dev/null
	}
	focus_targeted_zombie_case() {
		local case_dir="$outer_identity_focus_root/zombie" holder_pid child_pid child_pid_file pid_file identity_file
		local pair_status zombie_seen=0 child_start child_parent child_group previous_sample="" stable_samples=0 current_sample pending_signal
		mkdir -m 700 "$case_dir"
		child_pid_file="$case_dir/child.pid"
		pid_file="$case_dir/runner.pid"
		identity_file="$case_dir/runner.identity"
		focus_target_registration_in_progress=1
		focus_target_registration_case="zombie"
		python3 - "$child_pid_file" <<'PY' &
import os
import signal
import sys
import time
from pathlib import Path

child_path = Path(sys.argv[1])
child_pid = os.fork()
if child_pid == 0:
    time.sleep(30)
    os._exit(0)
child_path.write_text(str(child_pid) + "\n", encoding="utf-8")

def reap_and_exit(_signum, _frame):
    try:
        os.waitpid(child_pid, 0)
    finally:
        os._exit(0)

signal.signal(signal.SIGTERM, reap_and_exit)
while True:
    time.sleep(1)
PY
		holder_pid=$!
		focus_target_register_process "$holder_pid" || return 1
		for _child_ready_attempt in $(seq 1 120); do
			[[ -s "$child_pid_file" ]] && break
			sleep 0.01
		done
		[[ -s "$child_pid_file" ]] || return 1
		child_pid="$(<"$child_pid_file")"
		[[ "$child_pid" =~ ^[0-9]+$ ]] || return 1
		focus_target_registration_child_pid="$child_pid"
		kill -TERM "$$"
		[[ "$focus_target_pending_signal" == "143" ]] || return 1
		for _child_reserve_attempt in $(seq 1 120); do
			child_start="$(process_start_identity "$child_pid")"
			child_parent="$(process_parent_id "$child_pid")"
			child_group="$(process_group_id "$child_pid")"
			if [[ -n "$child_start" && "$child_parent" == "$holder_pid" && "$child_group" =~ ^[0-9]+$ ]]; then
				current_sample="$child_start|$child_parent|$child_group"
				if [[ "$current_sample" == "$previous_sample" ]]; then
					stable_samples=$((stable_samples + 1))
				else
					previous_sample="$current_sample"
					stable_samples=1
				fi
				[[ "$stable_samples" -ge 2 ]] && break
			else
				previous_sample=""
				stable_samples=0
			fi
			sleep 0.01
		done
		[[ "$stable_samples" -ge 2 ]] || return 1
		focus_target_extra_pid="$child_pid"
		focus_target_extra_start="$child_start"
		focus_target_extra_parent="$child_parent"
		focus_target_extra_group="$child_group"
		create_owned_fixture_file "$pid_file" "$child_pid"
		create_owned_fixture_file "$identity_file" "$child_pid|$child_start|$child_parent|$child_group"
		focus_target_extra_reparentable=1
		focus_target_extra_pair_case="zombie"
		kill -TERM "$child_pid" 2>/dev/null || true
		for _zombie_attempt in $(seq 1 120); do
			focus_classify_recorded_pair "$pid_file" "$identity_file"
			if [[ "$focus_pair_state" == "zombie" ]]; then
				zombie_seen=1
				break
			fi
			[[ "$focus_pair_state" == "gone" ]] && break
			sleep 0.01
		done
		[[ "$zombie_seen" == "1" ]] || return 1
		kill -KILL "$holder_pid" 2>/dev/null || true
		wait "$holder_pid" 2>/dev/null || true
		focus_target_clear_process
		focus_target_registration_in_progress=0
		pending_signal="$focus_target_pending_signal"
		focus_target_pending_signal=0
		[[ "$pending_signal" == "143" ]] || return 1
		return "$pending_signal"
	}
	focus_targeted_record_pair_case() {
		local case_dir="$outer_identity_focus_root/record-pair" pid_file identity_file pid current_start current_parent current_group state pair_status
		mkdir -m 700 "$case_dir"
		pid_file="$case_dir/runner.pid"
		identity_file="$case_dir/runner.identity"
		sleep 30 &
		pid=$!
		focus_target_register_process "$pid" || return 1
		create_owned_fixture_file "$pid_file" "$pid" || return 1
		focus_cleanup_case_recorded_processes record-pair
		pair_status=$?
		[[ "$pair_status" != "0" && ! -e "$case_dir/success" && ! -L "$case_dir/success" ]] || return 1
		current_start="$(process_start_identity "$pid")"
		current_parent="$(process_parent_id "$pid")"
		current_group="$(process_group_id "$pid")"
		state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
		[[ "$current_start" == "$focus_test_start" && "$current_parent" == "$focus_test_parent" && "$current_group" == "$focus_test_group" && "$state" != Z* ]] || return 1
		kill -TERM "$pid" 2>/dev/null || true
		wait "$pid" 2>/dev/null || true
		focus_target_clear_process
		unlink "$pid_file" || return 1
		[[ ! -e "$identity_file" && ! -L "$identity_file" ]] && ! kill -0 "$pid" 2>/dev/null
	}
	focus_targeted_pgid_case() {
		local case_dir="$outer_identity_focus_root/pgid" marker pid wrong_group mismatch_status cleanup_status marker_value state current_start current_parent current_group
		mkdir -m 700 "$case_dir"
		marker="$case_dir/term.count"
		create_owned_fixture_file "$marker" "0"
		(
			trap 'focus_test_marker_value="$(<"$marker")"; write_owned_fixture_file "$marker" "$((focus_test_marker_value + 1))"' HUP INT TERM
			while :; do :; done
		) &
		pid=$!
		focus_target_register_process "$pid" || return 1
		wrong_group=$((focus_test_group + 1))
		focus_stop_case_wrapper "$pid" "$focus_test_start" "$focus_test_parent" "$wrong_group" 0
		mismatch_status=$?
		marker_value="$(<"$marker")"
		state="$(ps -o stat= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
		current_start="$(process_start_identity "$pid")"
		current_parent="$(process_parent_id "$pid")"
		current_group="$(process_group_id "$pid")"
		create_owned_fixture_file "$case_dir/observation" "$mismatch_status|$marker_value|$state|$current_start|$current_parent|$current_group|$focus_test_start|$focus_test_parent|$focus_test_group" || return 1
		if ! [[ "$mismatch_status" == "0" && "$marker_value" == "0" && "$state" != Z* && "$current_start" == "$focus_test_start" && "$current_parent" == "$focus_test_parent" && "$current_group" == "$focus_test_group" ]] || ! kill -0 "$pid" 2>/dev/null; then
			kill -KILL "$pid" 2>/dev/null || true
			wait "$pid" 2>/dev/null || true
			return 1
		fi
		focus_stop_case_wrapper "$pid" "$focus_test_start" "$focus_test_parent" "$focus_test_group" 0
		cleanup_status=$?
		wait "$pid" 2>/dev/null || true
		focus_target_clear_process
		marker_value="$(<"$marker")"
		[[ "$cleanup_status" == "0" && "$marker_value" =~ ^[1-9][0-9]*$ ]] && ! kill -0 "$pid" 2>/dev/null
	}
	focus_targeted_tristate_case() {
		local case_dir="$outer_identity_focus_root/tristate" pid_file identity_file pid bogus_group pair_status current_start current_group
		mkdir -m 700 "$case_dir"
		pid_file="$case_dir/runner.pid"
		identity_file="$case_dir/runner.identity"
		sleep 30 &
		pid=$!
		focus_target_register_process "$pid" || return 1
		create_owned_fixture_file "$pid_file" "$pid" || return 1
		create_owned_fixture_file "$identity_file" "$pid|$focus_test_start|$focus_test_parent|$focus_test_group"
		bogus_group=$((focus_test_group + 1))
		write_owned_fixture_file "$identity_file" "$pid|reused-start|$focus_test_parent|$bogus_group" || return 1
		focus_cleanup_case_recorded_processes tristate
		pair_status=$?
		current_start="$(process_start_identity "$pid")"
		current_group="$(process_group_id "$pid")"
		if ! [[ "$pair_status" == "0" && "$current_start" == "$focus_test_start" && "$current_group" == "$focus_test_group" && ! -e "$case_dir/success" && ! -L "$case_dir/success" ]] || ! kill -0 "$pid" 2>/dev/null; then
			kill -KILL "$pid" 2>/dev/null || true
			wait "$pid" 2>/dev/null || true
			return 1
		fi
		kill -TERM "$pid" 2>/dev/null || true
		wait "$pid" 2>/dev/null || true
		focus_target_clear_process
		! kill -0 "$pid" 2>/dev/null
	}
	focus_targeted_reparent_case() {
		local case_dir="$outer_identity_focus_root/reparent" holder_pid child_pid child_pid_file gate_file pid_file identity_file
		local child_start child_parent child_group previous_sample="" current_sample stable_samples=0 reparented=0 pair_status pending_signal
		mkdir -m 700 "$case_dir"
		child_pid_file="$case_dir/child.pid"
		gate_file="$case_dir/reparent.gate"
		pid_file="$case_dir/runner.pid"
		identity_file="$case_dir/runner.identity"
		focus_target_registration_in_progress=1
		focus_target_registration_case="reparent"
		python3 - "$child_pid_file" "$gate_file" <<'PY' &
import os
import signal
import sys
import time
from pathlib import Path

child_path = Path(sys.argv[1])
gate_path = Path(sys.argv[2])
child_pid = os.fork()
if child_pid == 0:
    time.sleep(30)
    os._exit(0)
child_path.write_text(str(child_pid) + "\n", encoding="utf-8")

def reap_and_exit(_signum, _frame):
    try:
        os.kill(child_pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    try:
        os.waitpid(child_pid, 0)
    finally:
        os._exit(0)

signal.signal(signal.SIGTERM, reap_and_exit)
while not gate_path.exists():
    time.sleep(0.01)
os._exit(0)
PY
		holder_pid=$!
		focus_target_register_process "$holder_pid" || return 1
		for _reparent_ready_attempt in $(seq 1 120); do
			[[ -s "$child_pid_file" ]] && break
			sleep 0.01
		done
		[[ -s "$child_pid_file" ]] || return 1
		child_pid="$(<"$child_pid_file")"
		[[ "$child_pid" =~ ^[0-9]+$ ]] || return 1
		focus_target_registration_child_pid="$child_pid"
		kill -TERM "$$"
		[[ "$focus_target_pending_signal" == "143" ]] || return 1
		for _reparent_reserve_attempt in $(seq 1 120); do
			child_start="$(process_start_identity "$child_pid")"
			child_parent="$(process_parent_id "$child_pid")"
			child_group="$(process_group_id "$child_pid")"
			if [[ -n "$child_start" && "$child_parent" == "$holder_pid" && "$child_group" =~ ^[0-9]+$ ]]; then
				current_sample="$child_start|$child_parent|$child_group"
				if [[ "$current_sample" == "$previous_sample" ]]; then
					stable_samples=$((stable_samples + 1))
				else
					previous_sample="$current_sample"
					stable_samples=1
				fi
				[[ "$stable_samples" -ge 2 ]] && break
			else
				previous_sample=""
				stable_samples=0
			fi
			sleep 0.01
		done
		[[ "$stable_samples" -ge 2 ]] || return 1
		focus_target_extra_pid="$child_pid"
		focus_target_extra_start="$child_start"
		focus_target_extra_parent="$child_parent"
		focus_target_extra_group="$child_group"
		create_owned_fixture_file "$pid_file" "$child_pid"
		create_owned_fixture_file "$identity_file" "$child_pid|$child_start|$child_parent|$child_group"
		focus_target_extra_reparentable=1
		focus_target_extra_pair_case="reparent"
		create_owned_fixture_file "$gate_file" "release"
		wait "$holder_pid" 2>/dev/null || true
		focus_target_clear_process
		for _reparent_observe_attempt in $(seq 1 120); do
			focus_classify_recorded_pair "$pid_file" "$identity_file"
			if [[ "$focus_pair_state" == "owned" && "$focus_pair_parent" != "$holder_pid" ]]; then
				reparented=1
				break
			fi
			[[ "$focus_pair_state" == "reused" || "$focus_pair_state" == "gone" ]] && break
			sleep 0.01
		done
		[[ "$reparented" == "1" ]] || return 1
		focus_target_registration_in_progress=0
		pending_signal="$focus_target_pending_signal"
		focus_target_pending_signal=0
		[[ "$pending_signal" == "143" ]] || return 1
		return "$pending_signal"
	}
	focus_targeted_registration_before_signal_case() {
		local case_dir="$outer_identity_focus_root/registration-before-signal" holder_pid child_pid child_pid_file gate_file pid_file identity_file
		local child_start child_parent child_group previous_sample="" current_sample stable_samples=0
		mkdir -m 700 "$case_dir"
		child_pid_file="$case_dir/child.pid"
		gate_file="$case_dir/registration.gate"
		pid_file="$case_dir/runner.pid"
		identity_file="$case_dir/runner.identity"
		focus_target_registration_in_progress=1
		python3 - "$child_pid_file" "$gate_file" <<'PY' &
import os
import sys
import time
from pathlib import Path

child_path = Path(sys.argv[1])
gate_path = Path(sys.argv[2])
child_pid = os.fork()
if child_pid == 0:
    time.sleep(30)
    os._exit(0)
child_path.write_text(str(child_pid) + "\n", encoding="utf-8")
while not gate_path.exists():
    time.sleep(0.01)
os._exit(0)
PY
		holder_pid=$!
		# Keep the direct-child boundary known before the pair is recorded. If a
		# signal arrives now, the deferred handler lets registration finish.
		focus_target_process_pid="$holder_pid"
		for _registration_ready_attempt in $(seq 1 120); do
			[[ -s "$child_pid_file" ]] && break
			sleep 0.01
		done
		[[ -s "$child_pid_file" ]] || return 1
		child_pid="$(<"$child_pid_file")"
		[[ "$child_pid" =~ ^[0-9]+$ ]] || return 1
		create_owned_fixture_file "$case_dir/registration.signal.sent" "pending" || return 1
		kill -TERM "$$"
		[[ "$focus_target_pending_signal" == "143" ]] || return 1
		focus_target_register_process "$holder_pid" || return 1
		for _registration_reserve_attempt in $(seq 1 120); do
			child_start="$(process_start_identity "$child_pid")"
			child_parent="$(process_parent_id "$child_pid")"
			child_group="$(process_group_id "$child_pid")"
			if [[ -n "$child_start" && "$child_parent" == "$holder_pid" && "$child_group" =~ ^[0-9]+$ ]]; then
				current_sample="$child_start|$child_parent|$child_group"
				if [[ "$current_sample" == "$previous_sample" ]]; then
					stable_samples=$((stable_samples + 1))
				else
					previous_sample="$current_sample"
					stable_samples=1
				fi
				[[ "$stable_samples" -ge 2 ]] && break
			else
				previous_sample=""
				stable_samples=0
			fi
			sleep 0.01
		done
		[[ "$stable_samples" -ge 2 ]] || return 1
		focus_target_extra_pid="$child_pid"
		focus_target_extra_start="$child_start"
		focus_target_extra_parent="$child_parent"
		focus_target_extra_group="$child_group"
		create_owned_fixture_file "$pid_file" "$child_pid" || return 1
		create_owned_fixture_file "$identity_file" "$child_pid|$child_start|$child_parent|$child_group" || return 1
		focus_target_extra_reparentable=1
		focus_target_extra_pair_case="registration-before-signal"
		create_owned_fixture_file "$case_dir/registration.pair.recorded" "registered" || return 1
		create_owned_fixture_file "$gate_file" "release" || return 1
		wait "$holder_pid" 2>/dev/null || true
		focus_target_clear_process
		focus_target_registration_in_progress=0
		[[ "$focus_target_pending_signal" == "143" ]]
		return "$focus_target_pending_signal"
	}
	focus_targeted_registration_failure_case() {
		local case_key="$1" reparent_mode="$2" failure_kind="${3:-none}" case_dir="$outer_identity_focus_root/$1" child_pid_file gate_file holder_pid child_pid registration_status
		mkdir -m 700 "$case_dir"
		child_pid_file="$case_dir/child.pid"
		gate_file="$case_dir/registration.gate"
		focus_target_registration_in_progress=1
		focus_target_registration_case="$case_key"
		python3 - "$child_pid_file" "$gate_file" "$reparent_mode" <<'PY' &
import os
import signal
import sys
import time
from pathlib import Path

child_path = Path(sys.argv[1])
gate_path = Path(sys.argv[2])
reparent_mode = sys.argv[3]
signal.signal(signal.SIGHUP, signal.SIG_IGN)
child_pid = os.fork()
if child_pid == 0:
    if reparent_mode == "2":
        os._exit(0)
    time.sleep(30)
    os._exit(0)
child_path.write_text(str(child_pid) + "\n", encoding="utf-8")

def stop_holder(_signum, _frame):
    if reparent_mode == "1":
        os._exit(0)
    if reparent_mode in {"2", "3"}:
        return
    try:
        os.kill(child_pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    try:
        os.waitpid(child_pid, 0)
    finally:
        os._exit(0)

signal.signal(signal.SIGTERM, stop_holder)
while not gate_path.exists():
    time.sleep(0.01)
PY
		holder_pid=$!
		focus_target_process_pid="$holder_pid"
		for _registration_failure_ready_attempt in $(seq 1 120); do
			[[ -s "$child_pid_file" ]] && break
			sleep 0.01
		done
		[[ -s "$child_pid_file" ]] || return 1
		child_pid="$(<"$child_pid_file")"
		[[ "$child_pid" =~ ^[0-9]+$ ]] || return 1
		if [[ "$failure_kind" == "child-prep" || "$failure_kind" == "holder-fallback" ]]; then
			create_owned_fixture_file "$case_dir/holder.pid" "$holder_pid" || return 1
		fi
		if [[ "$failure_kind" == "holder-fallback" ]]; then
			focus_reserve_registration_holder_identity "$holder_pid" || return 1
			create_owned_fixture_file "$case_dir/holder.observed" "$holder_pid|$focus_registration_holder_start|$$|$focus_registration_holder_group" || return 1
		fi
		focus_target_registration_child_pid="$child_pid"
		focus_target_registration_force_failure=1
		focus_target_register_process "$holder_pid"
		registration_status=$?
		focus_target_registration_force_failure=0
		[[ "$registration_status" != "0" ]] || return 1
		case "$failure_kind" in
			child-prep) focus_target_registration_force_child_pair_failure=1;;
			holder-fallback) focus_target_registration_force_holder_failure=1;;
			child-kill-race)
				focus_target_registration_kill_marker="$case_dir/child.identity-verified-kill"
				;;
			child-zombie|none) ;;
			*) return 1;;
		esac
		return 125
	}
	focus_targeted_double_signal_case() {
		local case_dir="$outer_identity_focus_root/double-signal" marker pid sender
		mkdir -m 700 "$case_dir"
		marker="$case_dir/cleanup.started"
		sleep 30 &
		pid=$!
		focus_target_register_process "$pid" || return 1
		(
			while [[ ! -e "$marker" ]]; do
				sleep 0.01
			done
			kill -TERM "$$"
		) &
		sender=$!
		focus_target_signal_marker="$marker"
		focus_target_signal_sender_pid="$sender"
		kill -TERM "$$"
	}
	focus_targeted_cleanup_entry_signal_case() {
		local case_dir="$outer_identity_focus_root/cleanup-entry-signal" marker entry_marker entry_ack pid sender
		mkdir -m 700 "$case_dir"
		marker="$case_dir/cleanup.started"
		entry_marker="$case_dir/cleanup.entry"
		entry_ack="$case_dir/cleanup.entry.ack"
		sleep 30 &
		pid=$!
		focus_target_register_process "$pid" || return 1
		(
			for _entry_sender_attempt in $(seq 1 240); do
				[[ -e "$entry_marker" ]] && break
				sleep 0.01
			done
			if [[ -e "$entry_marker" ]]; then
				create_owned_fixture_file "$entry_ack" "ack" || exit 1
				kill -TERM "$$"
			fi
		) &
		sender=$!
		focus_target_cleanup_entry_marker="$entry_marker"
		focus_target_cleanup_entry_ack="$entry_ack"
		focus_target_signal_marker="$marker"
		focus_target_signal_sender_pid="$sender"
		kill -TERM "$$"
	}
	focus_targeted_forced_failure_case() {
		local case_dir="$outer_identity_focus_root/forced-failure" pid pid_file identity_file
		mkdir -m 700 "$case_dir"
		pid_file="$case_dir/runner.pid"
		identity_file="$case_dir/runner.identity"
		sleep 30 &
		pid=$!
		focus_target_register_process "$pid" || return 1
		create_owned_fixture_file "$pid_file" "$pid"
		create_owned_fixture_file "$identity_file" "$pid|$focus_test_start|$focus_test_parent|$focus_test_group"
		return 125
	}
	focus_targeted_cleanup_failure_preserve_case() {
		local case_dir="$outer_identity_focus_root/cleanup-failure-preserve" pid pid_file identity_file
		mkdir -m 700 "$case_dir"
		pid_file="$case_dir/runner.pid"
		identity_file="$case_dir/runner.identity"
		sleep 30 &
		pid=$!
		focus_target_register_process "$pid" || return 1
		create_owned_fixture_file "$pid_file" "$pid" || return 1
		# The process is still owned, but the pair is intentionally malformed. The
		# common teardown must stop/reap the process and retain this recovery pair.
		create_owned_fixture_file "$identity_file" "malformed-identity" || return 1
		return 0
	}
	focus_targeted_normal_clear_case() {
		local case_status pid handoff_record
		handoff_record="$outer_identity_focus_root/normal-success/handoff.root"
		TSURI_TITLE_EXTERIOR_FOCUS_ROOT="$outer_identity_focus_root" bash "$0" --outer-runner-normal-success-clear-delete-failure-case &
		pid=$!
		focus_target_register_process "$pid" || return 1
		wait "$pid" 2>/dev/null
		case_status=$?
		focus_target_clear_process
		[[ "$case_status" == "0" && -s "$handoff_record" && "$(<"$handoff_record")" != "pending" ]]
	}
	if [[ -n "${TSURI_TITLE_EXTERIOR_FOCUS_TARGET:-}" ]]; then
		trap 'focus_target_cleanup "$?"' EXIT
		trap 'focus_target_handle_signal 129' HUP
		trap 'focus_target_handle_signal 130' INT
		trap 'focus_target_handle_signal 143' TERM
		set +e
		case "${TSURI_TITLE_EXTERIOR_FOCUS_TARGET}" in
			pending-invalid) focus_targeted_pending_invalid_case;;
			zombie) focus_targeted_zombie_case;;
			reparent) focus_targeted_reparent_case;;
			registration-before-signal) focus_targeted_registration_before_signal_case;;
			registration-failure-zombie) focus_targeted_registration_failure_case registration-failure-zombie 0;;
			registration-failure-reparent) focus_targeted_registration_failure_case registration-failure-reparent 1;;
			registration-failure-child-prep) focus_targeted_registration_failure_case registration-failure-child-prep 0 child-prep;;
			registration-failure-holder-fallback) focus_targeted_registration_failure_case registration-failure-holder-fallback 0 holder-fallback;;
			registration-failure-child-zombie) focus_targeted_registration_failure_case registration-failure-child-zombie 2 child-zombie;;
			registration-failure-child-kill-race) focus_targeted_registration_failure_case registration-failure-child-kill-race 3 child-kill-race;;
			record-pair) focus_targeted_record_pair_case;;
			pgid) focus_targeted_pgid_case;;
			tristate) focus_targeted_tristate_case;;
			double-signal) focus_targeted_double_signal_case;;
			cleanup-entry-signal) focus_targeted_cleanup_entry_signal_case;;
			forced-failure) focus_targeted_forced_failure_case;;
			cleanup-failure-preserve) focus_targeted_cleanup_failure_preserve_case;;
			normal-clear) focus_targeted_normal_clear_case;;
			*) exit 125;;
		esac
		outer_identity_target_status=$?
		set -e
		echo "B1e target=${TSURI_TITLE_EXTERIOR_FOCUS_TARGET} rc=$outer_identity_target_status"
		exit "$outer_identity_target_status"
	fi
	outer_identity_focus_status=0
	set +e
	run_outer_identity_case_bounded --outer-runner-identity-exec-case
	outer_identity_exec_status=$?
	run_outer_identity_case_bounded --outer-runner-empty-snapshot-case
	outer_identity_empty_status=$?
	run_outer_identity_case_bounded --outer-runner-reservation-failure-case
	outer_identity_reservation_status=$?
	run_outer_identity_case_bounded --outer-runner-bookkeeping-failure-case
	outer_identity_bookkeeping_status=$?
	run_outer_identity_case_bounded --outer-runner-timeout-case
	outer_identity_timeout_status=$?
	run_outer_identity_case_bounded --outer-runner-cleanup-delete-failure-case
	outer_identity_delete_failure_status=$?
	set -e
	if [[ "$outer_identity_exec_status" != "143" || "$outer_identity_empty_status" != "143" || "$outer_identity_reservation_status" != "0" || "$outer_identity_bookkeeping_status" != "125" || "$outer_identity_timeout_status" != "125" || "$outer_identity_delete_failure_status" != "0" ]] || ! focus_assert_outer_identity_residue_zero; then
		echo "outer runner identity focus failed: exec=$outer_identity_exec_status empty=$outer_identity_empty_status reservation=$outer_identity_reservation_status bookkeeping=$outer_identity_bookkeeping_status timeout=$outer_identity_timeout_status delete_failure=$outer_identity_delete_failure_status" >&2
		echo "outer runner identity focus preserved owned root for diagnosis: $outer_identity_focus_root" >&2
		outer_identity_focus_status=125
	fi
	if [[ "$outer_identity_focus_status" == "0" && -d "$outer_identity_focus_root" && ! -L "$outer_identity_focus_root" ]]; then
		find "$outer_identity_focus_root" -depth -delete || exit 125
		[[ ! -e "$outer_identity_focus_root" ]] || exit 125
	fi
	[[ "$outer_identity_focus_status" == "0" ]] || exit "$outer_identity_focus_status"
	echo "title_exterior_visual_qa_persist: outer runner identity focus pass exec=$outer_identity_exec_status empty=$outer_identity_empty_status reservation=$outer_identity_reservation_status bookkeeping=$outer_identity_bookkeeping_status timeout=$outer_identity_timeout_status delete_failure=$outer_identity_delete_failure_status"
	exit 0
fi

if [[ "${1:-}" == "--outer-runner-identity-exec-case" && "$#" -eq 1 ]]; then
	outer_identity_case_root="${TSURI_TITLE_EXTERIOR_FOCUS_ROOT:-}"
	validate_owned_fixture_root "$outer_identity_case_root" || exit 125
	outer_identity_case_dir="$outer_identity_case_root/exec"
	mkdir -m 700 "$outer_identity_case_dir"
	outer_identity_case_script="$outer_identity_case_dir/target.py"
	outer_identity_case_ready="$outer_identity_case_dir/ready"
	outer_identity_case_pid="$outer_identity_case_dir/target.pid"
	outer_identity_case_runner_pid="$outer_identity_case_dir/runner.pid"
	outer_identity_case_reservation_ack="$outer_identity_case_dir/reservation.ack"
	outer_identity_case_exec_gate="$outer_identity_case_dir/exec.gate"
	outer_identity_case_exec_observed="$outer_identity_case_dir/exec.observed"
	outer_identity_case_handoff_root="$outer_identity_case_dir/handoff.root"
	outer_identity_case_runner_identity="$outer_identity_case_dir/runner.identity"
	outer_identity_case_target_identity="$outer_identity_case_dir/target.identity"
	create_owned_fixture_file "$outer_identity_case_runner_pid" "pending"
	create_owned_fixture_file "$outer_identity_case_reservation_ack" "pending"
	create_owned_fixture_file "$outer_identity_case_exec_observed" "pending"
	create_owned_fixture_file "$outer_identity_case_handoff_root" "pending"
	create_owned_fixture_file "$outer_identity_case_runner_identity" "pending"
	create_owned_fixture_file "$outer_identity_case_target_identity" "pending"
	cat >"$outer_identity_case_script" <<'PY'
import os
import pathlib
import signal
import sys
import time

ready_path = pathlib.Path(sys.argv[1])
pid_path = pathlib.Path(sys.argv[2])
pid_path.write_text(str(os.getpid()), encoding="utf-8")
ready_path.write_text("ready", encoding="utf-8")
signal.signal(signal.SIGTERM, signal.SIG_IGN)
time.sleep(30)
PY
	outer_identity_case_cleanup() {
		local status="${1:-$?}" cleanup_status=0 ack_value observed_value handoff_root_value
		trap - EXIT HUP INT TERM
		set +e
		if [[ -n "${outer_identity_case_killer:-}" ]]; then
			wait "$outer_identity_case_killer" 2>/dev/null || true
		fi
		if [[ -n "$managed_child_pid" || -n "$managed_lease_path" ]]; then
			terminate_managed_child
			cleanup_status=$?
		fi
		[[ "$cleanup_status" == "0" ]] || status=125
		ack_value="$(<"$outer_identity_case_reservation_ack")"
		observed_value="$(<"$outer_identity_case_exec_observed")"
		handoff_root_value="$(<"$outer_identity_case_handoff_root")"
		[[ "$ack_value" == *persist-title-exterior-runner-shell* || "$ack_value" == *"sh -c"* ]] || status=125
		[[ "$observed_value" == *export_command_runner.py* && "$observed_value" != "pending" ]] || status=125
		[[ -n "$handoff_root_value" && ! -e "$handoff_root_value" ]] || status=125
		if [[ -s "$outer_identity_case_pid" ]]; then
			outer_identity_case_target_pid="$(<"$outer_identity_case_pid")"
			kill -0 "$outer_identity_case_target_pid" 2>/dev/null && status=125
		fi
		[[ -z "$managed_child_pid" && -z "$managed_lease_path" ]] || status=125
		exit "$status"
	}
	trap 'outer_identity_case_cleanup 129' HUP
	trap 'outer_identity_case_cleanup 130' INT
	trap 'outer_identity_case_cleanup 143' TERM
	trap outer_identity_case_cleanup EXIT
	(
		outer_identity_case_runner_value=""
		for _outer_identity_attempt in $(seq 1 250); do
			outer_identity_case_runner_value="$(<"$outer_identity_case_runner_pid")"
			outer_identity_case_observed_value="$(<"$outer_identity_case_exec_observed")"
			if [[ -s "$outer_identity_case_ready" && "$outer_identity_case_runner_value" =~ ^[0-9]+$ && "$outer_identity_case_observed_value" == *export_command_runner.py* ]]; then
				break
			fi
			sleep 0.02
		done
		[[ -s "$outer_identity_case_ready" && "$outer_identity_case_runner_value" =~ ^[0-9]+$ && "$outer_identity_case_observed_value" == *export_command_runner.py* ]] || exit 125
		record_owned_process_identity "$outer_identity_case_pid" "$outer_identity_case_target_identity" || exit 125
		kill -TERM "$$"
	) &
	outer_identity_case_killer=$!
	managed_test_shell_exec=1
	managed_test_runner_pid_record="$outer_identity_case_runner_pid"
	managed_test_runner_identity_record="$outer_identity_case_runner_identity"
	managed_test_reservation_ack="$outer_identity_case_reservation_ack"
	managed_test_exec_gate="$outer_identity_case_exec_gate"
	managed_test_exec_observed="$outer_identity_case_exec_observed"
	managed_test_handoff_root_record="$outer_identity_case_handoff_root"
	set +e
	TSURI_TITLE_EXTERIOR_CHILD_LOG_DIR="$outer_identity_case_dir" \
	TSURI_TITLE_EXTERIOR_CHILD_TIMEOUT_SECONDS=8 \
	run_managed python3 "$outer_identity_case_script" "$outer_identity_case_ready" "$outer_identity_case_pid"
	outer_identity_case_status=$?
	set -e
	# The wrapper-side TERM trap owns terminate_managed_child; the case exits
	# through that trap with the expected signal status after its assertions.
	wait "$outer_identity_case_killer" 2>/dev/null || true
	exit 125
fi

if [[ "${1:-}" == "--outer-runner-empty-snapshot-case" && "$#" -eq 1 ]]; then
	outer_empty_case_root="${TSURI_TITLE_EXTERIOR_FOCUS_ROOT:-}"
	validate_owned_fixture_root "$outer_empty_case_root" || exit 125
	outer_empty_case_dir="$outer_empty_case_root/empty"
	mkdir -m 700 "$outer_empty_case_dir"
	outer_empty_case_script="$outer_empty_case_dir/target.py"
	outer_empty_case_ready="$outer_empty_case_dir/ready"
	outer_empty_case_pid="$outer_empty_case_dir/target.pid"
	outer_empty_case_runner_pid="$outer_empty_case_dir/runner.pid"
	outer_empty_case_handoff_root="$outer_empty_case_dir/handoff.root"
	outer_empty_case_runner_identity="$outer_empty_case_dir/runner.identity"
	outer_empty_case_target_identity="$outer_empty_case_dir/target.identity"
	create_owned_fixture_file "$outer_empty_case_runner_pid" "pending"
	create_owned_fixture_file "$outer_empty_case_handoff_root" "pending"
	create_owned_fixture_file "$outer_empty_case_runner_identity" "pending"
	create_owned_fixture_file "$outer_empty_case_target_identity" "pending"
	cat >"$outer_empty_case_script" <<'PY'
import os
import pathlib
import signal
import sys
import time

pathlib.Path(sys.argv[1]).write_text("ready", encoding="utf-8")
pathlib.Path(sys.argv[2]).write_text(str(os.getpid()), encoding="utf-8")
signal.signal(signal.SIGTERM, signal.SIG_IGN)
time.sleep(30)
PY
	outer_empty_case_cleanup() {
		local status="${1:-$?}" cleanup_status=0 handoff_root_value
		trap - EXIT HUP INT TERM
		set +e
		if [[ -n "${outer_empty_case_killer:-}" ]]; then
			wait "$outer_empty_case_killer" 2>/dev/null || true
		fi
		if [[ -n "$managed_child_pid" || -n "$managed_lease_path" ]]; then
			terminate_managed_child
			cleanup_status=$?
		fi
		[[ "$cleanup_status" == "0" ]] || status=125
		handoff_root_value="$(<"$outer_empty_case_handoff_root")"
		[[ -n "$handoff_root_value" && ! -e "$handoff_root_value" ]] || status=125
		if [[ -s "$outer_empty_case_pid" ]]; then
			outer_empty_case_target_pid="$(<"$outer_empty_case_pid")"
			kill -0 "$outer_empty_case_target_pid" 2>/dev/null && status=125
		fi
		[[ -z "$managed_child_pid" && -z "$managed_lease_path" ]] || status=125
		exit "$status"
	}
	trap 'outer_empty_case_cleanup 129' HUP
	trap 'outer_empty_case_cleanup 130' INT
	trap 'outer_empty_case_cleanup 143' TERM
	trap outer_empty_case_cleanup EXIT
	(
		outer_empty_case_runner_value=""
		for _outer_empty_attempt in $(seq 1 250); do
			outer_empty_case_runner_value="$(<"$outer_empty_case_runner_pid")"
			if [[ -s "$outer_empty_case_ready" && "$outer_empty_case_runner_value" =~ ^[0-9]+$ ]]; then
				break
			fi
			sleep 0.02
		done
		[[ -s "$outer_empty_case_ready" && "$outer_empty_case_runner_value" =~ ^[0-9]+$ ]] || exit 125
		record_owned_process_identity "$outer_empty_case_pid" "$outer_empty_case_target_identity" || exit 125
		kill -TERM "$$"
	) &
	outer_empty_case_killer=$!
	managed_test_shell_exec=1
	managed_test_empty_snapshot=1
	managed_test_runner_pid_record="$outer_empty_case_runner_pid"
	managed_test_runner_identity_record="$outer_empty_case_runner_identity"
	managed_test_handoff_root_record="$outer_empty_case_handoff_root"
	set +e
	TSURI_TITLE_EXTERIOR_CHILD_LOG_DIR="$outer_empty_case_dir" \
	TSURI_TITLE_EXTERIOR_CHILD_TIMEOUT_SECONDS=8 \
	run_managed python3 "$outer_empty_case_script" "$outer_empty_case_ready" "$outer_empty_case_pid"
	outer_empty_case_status=$?
	set -e
	wait "$outer_empty_case_killer" 2>/dev/null || outer_empty_case_status=125
	[[ "$outer_empty_case_status" == "143" ]] || {
		echo "empty snapshot focus expected rc143, got $outer_empty_case_status" >&2
		exit 125
	}
	[[ -s "$outer_empty_case_ready" && -s "$outer_empty_case_pid" ]] || {
		echo "empty snapshot focus did not reach the live runner" >&2
		exit 125
	}
	outer_empty_case_target_pid="$(<"$outer_empty_case_pid")"
	if kill -0 "$outer_empty_case_target_pid" 2>/dev/null; then
		echo "empty snapshot focus left a target process: $outer_empty_case_target_pid" >&2
		exit 125
	fi
	[[ -z "$managed_child_pid" && -z "$managed_lease_path" ]] || {
		echo "empty snapshot focus cleared without reaping managed state" >&2
		exit 125
	}
	trap - EXIT HUP INT TERM
	exit 0
fi

if [[ "${1:-}" == "--outer-runner-reservation-failure-case" && "$#" -eq 1 ]]; then
	outer_reservation_case_root="${TSURI_TITLE_EXTERIOR_FOCUS_ROOT:-}"
	validate_owned_fixture_root "$outer_reservation_case_root" || exit 125
	outer_reservation_case_dir="$outer_reservation_case_root/reservation"
	mkdir -m 700 "$outer_reservation_case_dir"
	outer_reservation_case_runner_pid="$outer_reservation_case_dir/runner.pid"
	outer_reservation_case_target_pid="$outer_reservation_case_dir/target.pid"
	outer_reservation_case_holder_pid="$outer_reservation_case_dir/holder.pid"
	outer_reservation_case_holder_ready="$outer_reservation_case_dir/holder.ready"
	outer_reservation_case_ack="$outer_reservation_case_dir/reservation.ack"
	outer_reservation_case_gate="$outer_reservation_case_dir/reservation.gate"
	outer_reservation_case_handoff_root="$outer_reservation_case_dir/handoff.root"
	outer_reservation_case_runner_identity="$outer_reservation_case_dir/runner.identity"
	outer_reservation_case_target_identity="$outer_reservation_case_dir/target.identity"
	outer_reservation_case_holder_identity="$outer_reservation_case_dir/holder.identity"
	outer_reservation_case_runner_kill="$outer_reservation_case_dir/runner.kill"
	outer_reservation_case_runner_wait="$outer_reservation_case_dir/runner.wait"
	outer_reservation_case_holder_kill="$outer_reservation_case_dir/holder.kill"
	create_owned_fixture_file "$outer_reservation_case_runner_pid" ""
	create_owned_fixture_file "$outer_reservation_case_ack" "pending"
	create_owned_fixture_file "$outer_reservation_case_handoff_root" "pending"
	create_owned_fixture_file "$outer_reservation_case_runner_identity" "pending"
	create_owned_fixture_file "$outer_reservation_case_target_identity" "pending"
	create_owned_fixture_file "$outer_reservation_case_holder_identity" "pending"
	create_owned_fixture_file "$outer_reservation_case_runner_kill" "pending"
	create_owned_fixture_file "$outer_reservation_case_runner_wait" "pending"
	create_owned_fixture_file "$outer_reservation_case_holder_kill" "pending"
	outer_reservation_case_script="$outer_reservation_case_dir/target.py"
	cat >"$outer_reservation_case_script" <<'PY'
import pathlib
import signal
import subprocess
import sys
import time

target_pid_path = pathlib.Path(sys.argv[1])
holder_pid_path = pathlib.Path(sys.argv[2])
holder_ready_path = pathlib.Path(sys.argv[3])
holder_code = (
    "import pathlib,signal,sys,time,os; "
    "pathlib.Path(sys.argv[1]).write_text(str(os.getpid()), encoding='utf-8'); "
    "pathlib.Path(sys.argv[2]).write_text('ready', encoding='utf-8'); "
    "signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(30)"
)
target_pid_path.write_text(str(__import__('os').getpid()), encoding='utf-8')
signal.signal(signal.SIGTERM, signal.SIG_IGN)
subprocess.Popen(
    [sys.executable, "-c", holder_code, str(holder_pid_path), str(holder_ready_path)],
    start_new_session=True,
    close_fds=False,
)
deadline = time.monotonic() + 5
while not holder_ready_path.exists() and time.monotonic() < deadline:
    time.sleep(0.01)
if not holder_ready_path.exists():
    raise SystemExit(125)
time.sleep(30)
PY
	outer_reservation_case_cleanup() {
		local status="${1:-$?}" cleanup_status=0 handoff_root_value
		trap - EXIT HUP INT TERM
		set +e
		if [[ -n "${outer_reservation_case_killer:-}" ]]; then
			wait "$outer_reservation_case_killer" 2>/dev/null || true
		fi
		if [[ -n "$managed_child_pid" || -n "$managed_lease_path" ]]; then
			terminate_managed_child
			cleanup_status=$?
		fi
		[[ "$cleanup_status" == "0" ]] || status=125
		handoff_root_value="$(<"$outer_reservation_case_handoff_root")"
		[[ -n "$handoff_root_value" && ! -e "$handoff_root_value" ]] || status=125
		exit "$status"
	}
	trap 'early_cleanup_persist 129' HUP
	trap 'early_cleanup_persist 130' INT
	trap 'early_cleanup_persist 143' TERM
	trap outer_reservation_case_cleanup EXIT
	(
		for _reservation_focus_attempt in $(seq 1 120); do
			[[ "$(<"$outer_reservation_case_ack")" == "critical-reservation-window" ]] && break
			sleep 0.05
		done
		[[ "$(<"$outer_reservation_case_ack")" == "critical-reservation-window" ]] || exit 125
		record_owned_process_identity "$outer_reservation_case_runner_pid" "$outer_reservation_case_runner_identity" || exit 125
		record_owned_process_identity "$outer_reservation_case_target_pid" "$outer_reservation_case_target_identity" || exit 125
		record_owned_process_identity "$outer_reservation_case_holder_pid" "$outer_reservation_case_holder_identity" || exit 125
		kill -TERM "$$"
		create_owned_fixture_file "$outer_reservation_case_gate" "release"
	) &
	outer_reservation_case_killer=$!
	managed_test_force_reservation_failure=1
	managed_test_runner_pid_record="$outer_reservation_case_runner_pid"
	managed_test_reservation_failure_ack="$outer_reservation_case_ack"
	managed_test_reservation_failure_gate="$outer_reservation_case_gate"
	managed_test_reservation_holder_ready="$outer_reservation_case_holder_ready"
	managed_test_runner_identity_record="$outer_reservation_case_runner_identity"
	managed_test_emergency_runner_kill_record="$outer_reservation_case_runner_kill"
	managed_test_emergency_runner_wait_record="$outer_reservation_case_runner_wait"
	managed_test_emergency_holder_kill_record="$outer_reservation_case_holder_kill"
	managed_test_emergency_runner_attempts=0
	managed_test_emergency_holder_attempts=40
	managed_test_handoff_root_record="$outer_reservation_case_handoff_root"
	set +e
	TSURI_TITLE_EXTERIOR_CHILD_LOG_DIR="$outer_reservation_case_dir" \
	TSURI_TITLE_EXTERIOR_CHILD_TIMEOUT_SECONDS=4 \
	run_managed python3 "$outer_reservation_case_script" "$outer_reservation_case_target_pid" "$outer_reservation_case_holder_pid" "$outer_reservation_case_holder_ready"
	outer_reservation_case_status=$?
	set -e
	wait "$outer_reservation_case_killer" 2>/dev/null || outer_reservation_case_status=125
	[[ "$outer_reservation_case_status" == "125" ]] || {
		 echo "reservation failure focus expected rc125, got $outer_reservation_case_status" >&2
		exit 125
	}
	[[ "$(<"$outer_reservation_case_runner_kill")" == *"$(<"$outer_reservation_case_runner_pid")"* ]] || {
		echo "reservation failure focus did not exercise outer runner fallback KILL" >&2
		exit 125
	}
	[[ "$(<"$outer_reservation_case_runner_wait")" == "bounded-retired" ]] || {
		echo "reservation failure focus waited without bounded retirement proof" >&2
		exit 125
	}
	[[ "$(<"$outer_reservation_case_holder_kill")" == *"$(<"$outer_reservation_case_holder_pid")"* ]] || {
		echo "reservation failure focus did not exercise lease holder KILL-only fallback" >&2
		exit 125
	}
	for _reservation_gone_attempt in $(seq 1 40); do
		kill -0 "$(<"$outer_reservation_case_target_pid")" 2>/dev/null || break
		sleep 0.05
	done
	for _reservation_holder_gone_attempt in $(seq 1 40); do
		kill -0 "$(<"$outer_reservation_case_holder_pid")" 2>/dev/null || break
		sleep 0.05
	done
	! kill -0 "$(<"$outer_reservation_case_target_pid")" 2>/dev/null || exit 125
	! kill -0 "$(<"$outer_reservation_case_holder_pid")" 2>/dev/null || exit 125
	[[ -z "$managed_child_pid" && -z "$managed_lease_path" ]] || {
		echo "reservation failure focus retained direct-child state" >&2
		exit 125
	}
	trap - EXIT HUP INT TERM
	exit 0
fi

if [[ "${1:-}" == "--outer-runner-timeout-case" && "$#" -eq 1 ]]; then
	outer_timeout_case_root="${TSURI_TITLE_EXTERIOR_FOCUS_ROOT:-}"
	validate_owned_fixture_root "$outer_timeout_case_root" || exit 125
	outer_timeout_case_dir="$outer_timeout_case_root/timeout"
	mkdir -m 700 "$outer_timeout_case_dir"
	outer_timeout_case_script="$outer_timeout_case_dir/target.py"
	outer_timeout_case_pid="$outer_timeout_case_dir/target.pid"
	outer_timeout_case_ready="$outer_timeout_case_dir/target.ready"
	outer_timeout_case_runner_pid="$outer_timeout_case_dir/runner.pid"
	outer_timeout_case_runner_identity="$outer_timeout_case_dir/runner.identity"
	outer_timeout_case_target_identity="$outer_timeout_case_dir/target.identity"
	outer_timeout_case_handoff_root="$outer_timeout_case_dir/handoff.root"
	create_owned_fixture_file "$outer_timeout_case_runner_pid" "pending"
	create_owned_fixture_file "$outer_timeout_case_runner_identity" "pending"
	create_owned_fixture_file "$outer_timeout_case_target_identity" "pending"
	create_owned_fixture_file "$outer_timeout_case_handoff_root" "pending"
	cat >"$outer_timeout_case_script" <<'PY'
import os
import pathlib
import signal
import sys
import time

pathlib.Path(sys.argv[1]).write_text(str(os.getpid()), encoding="utf-8")
pathlib.Path(sys.argv[2]).write_text("ready", encoding="utf-8")
signal.signal(signal.SIGTERM, signal.SIG_IGN)
time.sleep(30)
PY
	(
		for _timeout_case_attempt in $(seq 1 250); do
			if [[ -s "$outer_timeout_case_pid" && -s "$outer_timeout_case_runner_identity" && "$(<"$outer_timeout_case_runner_identity")" != "pending" && -s "$outer_timeout_case_ready" ]]; then
				record_owned_process_identity "$outer_timeout_case_pid" "$outer_timeout_case_target_identity" || exit 125
				create_owned_fixture_file "$outer_timeout_case_root/timeout.ready" "ready" || exit 125
				exit 0
			fi
			sleep 0.02
		done
		exit 125
	) &
	outer_timeout_case_recorder=$!
	trap ':' HUP INT TERM
	managed_test_runner_pid_record="$outer_timeout_case_runner_pid"
	managed_test_runner_identity_record="$outer_timeout_case_runner_identity"
	managed_test_handoff_root_record="$outer_timeout_case_handoff_root"
	TSURI_TITLE_EXTERIOR_CHILD_LOG_DIR="$outer_timeout_case_dir" \
	TSURI_TITLE_EXTERIOR_CHILD_TIMEOUT_SECONDS=30 \
	run_managed python3 "$outer_timeout_case_script" "$outer_timeout_case_pid" "$outer_timeout_case_ready"
	outer_timeout_case_status=$?
	wait "$outer_timeout_case_recorder" 2>/dev/null || true
	exit "$outer_timeout_case_status"
fi

if [[ "${1:-}" == "--outer-runner-bookkeeping-failure-case" && "$#" -eq 1 ]]; then
	outer_bookkeeping_case_root="${TSURI_TITLE_EXTERIOR_FOCUS_ROOT:-}"
	validate_owned_fixture_root "$outer_bookkeeping_case_root" || exit 125
	outer_bookkeeping_case_marker="$outer_bookkeeping_case_root/bookkeeping.term.count"
	create_owned_fixture_file "$outer_bookkeeping_case_marker" "0"
	trap 'outer_bookkeeping_case_count="$(<"$outer_bookkeeping_case_marker")"; write_owned_fixture_file "$outer_bookkeeping_case_marker" "$((outer_bookkeeping_case_count + 1))"' HUP INT TERM
	while :; do
		:
	done
fi

if [[ "${1:-}" == "--outer-runner-cleanup-delete-failure-case" && "$#" -eq 1 ]]; then
	outer_delete_failure_case_root="${TSURI_TITLE_EXTERIOR_FOCUS_ROOT:-}"
	validate_owned_fixture_root "$outer_delete_failure_case_root" || exit 125
	outer_delete_failure_case_dir="$outer_delete_failure_case_root/delete-failure"
	mkdir -m 700 "$outer_delete_failure_case_dir"
	outer_delete_failure_case_runner_pid="$outer_delete_failure_case_dir/runner.pid"
	outer_delete_failure_case_runner_identity="$outer_delete_failure_case_dir/runner.identity"
	outer_delete_failure_case_handoff_root="$outer_delete_failure_case_dir/handoff.root"
	outer_delete_failure_case_observed="$outer_delete_failure_case_dir/delete-failure.observed"
	create_owned_fixture_file "$outer_delete_failure_case_runner_pid" "pending"
	create_owned_fixture_file "$outer_delete_failure_case_runner_identity" "pending"
	create_owned_fixture_file "$outer_delete_failure_case_handoff_root" "pending"
	create_owned_fixture_file "$outer_delete_failure_case_observed" "pending"
	managed_test_force_reservation_failure=1
	managed_test_runner_pid_record="$outer_delete_failure_case_runner_pid"
	managed_test_runner_identity_record="$outer_delete_failure_case_runner_identity"
	managed_test_handoff_root_record="$outer_delete_failure_case_handoff_root"
	managed_test_clear_delete_failure=1
	managed_test_clear_delete_observed="$outer_delete_failure_case_observed"
	set +e
	TSURI_TITLE_EXTERIOR_CHILD_LOG_DIR="$outer_delete_failure_case_dir" \
	TSURI_TITLE_EXTERIOR_CHILD_TIMEOUT_SECONDS=4 \
	run_managed python3 -c 'import time; time.sleep(0.2)'
	outer_delete_failure_case_status=$?
	set -e
	[[ "$outer_delete_failure_case_status" == "125" ]] || exit 125
	[[ "$(<"$outer_delete_failure_case_observed")" == "injected-delete-failure" ]] || exit 125
	[[ -n "$managed_child_pid" && -n "$managed_lease_path" ]] || exit 125
	managed_test_clear_delete_failure=0
	clear_managed_child_state || exit 125
	managed_cleanup_required=0
	managed_spawn_in_progress=0
	[[ -z "$managed_child_pid" && -z "$managed_lease_path" ]] || exit 125
	exit 0
fi

if [[ "${1:-}" == "--outer-runner-normal-success-clear-delete-failure-case" && "$#" -eq 1 ]]; then
	outer_normal_clear_root="${TSURI_TITLE_EXTERIOR_FOCUS_ROOT:-}"
	validate_owned_fixture_root "$outer_normal_clear_root" || exit 125
	outer_normal_clear_dir="$outer_normal_clear_root/normal-success"
	mkdir -m 700 "$outer_normal_clear_dir"
	outer_normal_clear_handoff_record="$outer_normal_clear_dir/handoff.root"
	outer_normal_clear_observed="$outer_normal_clear_dir/normal-clear-delete-failure.observed"
	create_owned_fixture_file "$outer_normal_clear_handoff_record" "pending"
	create_owned_fixture_file "$outer_normal_clear_observed" "pending"
	managed_test_force_reservation_failure=0
	managed_test_clear_delete_failure=1
	managed_test_clear_delete_observed="$outer_normal_clear_observed"
	managed_test_runner_pid_record=""
	managed_test_runner_identity_record=""
	managed_test_handoff_root_record="$outer_normal_clear_handoff_record"
	set +e
	TSURI_TITLE_EXTERIOR_CHILD_LOG_DIR="$outer_normal_clear_dir" \
	TSURI_TITLE_EXTERIOR_CHILD_TIMEOUT_SECONDS=4 \
	run_managed python3 -c 'import time; time.sleep(0.2)'
	outer_normal_clear_status=$?
	set -e
	[[ "$outer_normal_clear_status" == "125" ]] || exit 125
	[[ "$(<"$outer_normal_clear_observed")" == "injected-delete-failure" ]] || exit 125
	[[ -n "$managed_child_pid" && -n "$managed_lease_path" && -n "$managed_handoff_root" ]] || exit 125
	managed_test_clear_delete_failure=0
	clear_managed_child_state || exit 125
	managed_cleanup_required=0
	managed_spawn_in_progress=0
	managed_clear_in_progress=0
	[[ -z "$managed_child_pid" && -z "$managed_lease_path" && -z "$managed_handoff_root" ]] || exit 125
	echo "normal-success clear delete-failure focus pass rc=$outer_normal_clear_status"
	exit 0
fi

if [[ "${1:-}" == "--production-detached-focus" && "$#" -eq 1 ]]; then
	# Keep the production detached self-test dispatch connected to the outer
	# runner identity proof without expanding the normal persist path.
	if ! bash "$0" --outer-runner-identity-focus; then
		echo "production detached focus prerequisite outer-runner identity focus failed" >&2
		exit 125
	fi
	production_focus_root="$(mktemp -d /private/tmp/tsuri_title_persist_detached_focus.XXXXXX)"
	production_focus_script="$production_focus_root/double_fork.py"
	production_focus_ready="$production_focus_root/ready"
	production_focus_pid="$production_focus_root/pid"
	production_focus_status=125
	cat >"$production_focus_script" <<'PY'
import os
import signal
import sys
import time
from pathlib import Path

ready_path = Path(sys.argv[1])
pid_path = Path(sys.argv[2])
if os.fork():
    time.sleep(2.5)
    raise SystemExit(0)
os.setsid()
if os.fork():
    os._exit(0)
pid_path.write_text(str(os.getpid()), encoding="utf-8")
ready_path.write_text("ready", encoding="utf-8")
signal.signal(signal.SIGTERM, signal.SIG_IGN)
while True:
    time.sleep(1.0)
PY
	cleanup_production_focus() {
		local exit_status="$?" cleanup_status=0
		trap - EXIT HUP INT TERM
		set +e
		if [[ -n "$managed_child_pid" || -n "$managed_lease_path" ]]; then
			terminate_managed_child
			cleanup_status=$?
		fi
		if [[ "$cleanup_status" != "0" ]]; then
			exit_status=125
			echo "production detached focus cleanup failed; preserving recovery state" >&2
			exit "$exit_status"
		fi
		if [[ -d "$production_focus_root" && ! -L "$production_focus_root" ]]; then
			find "$production_focus_root" -depth -delete
		fi
		exit "$exit_status"
	}
	trap cleanup_production_focus EXIT
	trap 'exit 129' HUP
	trap 'exit 130' INT
	trap 'exit 143' TERM
	set +e
	TSURI_TITLE_EXTERIOR_CHILD_LOG_DIR="$production_focus_root" \
	TSURI_TITLE_EXTERIOR_CHILD_TIMEOUT_SECONDS=5 \
	run_managed python3 "$production_focus_script" "$production_focus_ready" "$production_focus_pid"
	production_focus_status=$?
	set -e
	[[ -s "$production_focus_ready" && -s "$production_focus_pid" ]] || {
		echo "production detached focus did not reach the PPID1 holder" >&2
		exit 125
	}
	[[ "$production_focus_status" == "125" ]] || {
		echo "production detached focus expected rc125, got $production_focus_status" >&2
		exit 1
	}
	for _production_attempt in $(seq 1 100); do
		production_focus_pid_value="$(<"$production_focus_pid")"
		if ! kill -0 "$production_focus_pid_value" 2>/dev/null; then
			break
		fi
		sleep 0.02
	done
	if kill -0 "$production_focus_pid_value" 2>/dev/null; then
		echo "production detached focus left a live PID: $production_focus_pid_value" >&2
		exit 125
	fi
	echo "title_exterior_visual_qa_persist: production detached lease path pass rc=$production_focus_status"
	exit 0
fi

if [[ "${1:-}" == "--term-ownership-graceful-worker" && "$#" -eq 3 ]]; then
	term_worker_root="$2"
	term_worker_trace="$3"
	validate_owned_fixture_root "$term_worker_root" || exit 125
	[[ "$term_worker_trace" == /private/tmp/tsuri_title_b2_signal_trace.* ]] || exit 125
	[[ ! -e "$term_worker_trace" && ! -L "$term_worker_trace" ]] || exit 125
	term_worker_case="$term_worker_root/graceful"
	mkdir -m 700 "$term_worker_case"
	term_worker_script="$term_worker_case/inner.py"
	term_worker_ready="$term_worker_case/inner.ready"
	term_worker_marker="$term_worker_case/inner.term"
	term_worker_pid="$term_worker_case/inner.pid"
	term_worker_inner_identity="$term_worker_case/inner.identity"
	term_worker_handoff_record="$term_worker_case/handoff.root"
	create_owned_fixture_file "$term_worker_handoff_record" "pending"
	create_owned_fixture_file "$term_worker_case/outer.pid" "pending"
	create_owned_fixture_file "$term_worker_case/outer.identity" "pending"
	create_owned_fixture_file "$term_worker_inner_identity" "pending"
	create_owned_fixture_file "$term_worker_trace" "pending"
	cat >"$term_worker_script" <<'PY'
import os
import pathlib
import signal
import sys
import subprocess
import time

ready = pathlib.Path(sys.argv[1])
marker = pathlib.Path(sys.argv[2])
pid_path = pathlib.Path(sys.argv[3])
identity_path = pathlib.Path(sys.argv[4])
wrapper_pid = int(os.environ["TSURI_B2_WRAPPER_PID"])

def ps_value(field):
    return " ".join(subprocess.check_output(["ps", "-o", field + "=", "-p", str(os.getpid())], text=True).split())

def on_term(_signum, _frame):
    marker.write_text("TERM", encoding="utf-8")
    raise SystemExit(0)

signal.signal(signal.SIGTERM, on_term)
pid_path.write_text(str(os.getpid()), encoding="utf-8")
identity_path.write_text(f"{os.getpid()}|{ps_value('lstart')}|{ps_value('ppid')}|{ps_value('pgid')}\n", encoding="utf-8")
ready.write_text("ready", encoding="utf-8")
os.kill(wrapper_pid, signal.SIGTERM)
time.sleep(30)
PY
	managed_test_signal_trace_path="$term_worker_trace"
	managed_test_runner_pid_record="$term_worker_case/outer.pid"
	managed_test_runner_identity_record="$term_worker_case/outer.identity"
	managed_test_handoff_root_record="$term_worker_handoff_record"
	managed_test_outer_wait_record="$term_worker_case/outer.waited"
	create_owned_fixture_file "$managed_test_outer_wait_record" "pending"
	export TSURI_B2_WRAPPER_PID="$$"
	set +e
	TSURI_TITLE_EXTERIOR_CHILD_LOG_DIR="$term_worker_case" \
	TSURI_TITLE_EXTERIOR_CHILD_TIMEOUT_SECONDS=8 \
	run_managed python3 "$term_worker_script" "$term_worker_ready" "$term_worker_marker" "$term_worker_pid" "$term_worker_inner_identity"
	term_worker_status="$?"
	set -e
	write_managed_signal_trace || exit 125
	[[ "$term_worker_status" == "143" ]] || exit 125
	[[ -s "$term_worker_ready" && -s "$term_worker_marker" && -s "$term_worker_pid" ]] || exit 125
	[[ "$(<"$managed_test_outer_wait_record")" == "waited" ]] || exit 125
	IFS='|' read -r term_worker_outer_saved_pid term_worker_outer_saved_start term_worker_outer_saved_parent term_worker_outer_saved_group <"$term_worker_case/outer.identity"
	IFS='|' read -r term_worker_inner_saved_pid term_worker_inner_saved_start term_worker_inner_saved_parent term_worker_inner_saved_group <"$term_worker_inner_identity"
	managed_identity_pair_retired "$term_worker_outer_saved_pid" "$term_worker_outer_saved_start" "$term_worker_outer_saved_group" || { echo "graceful worker outer pair not retired: $term_worker_outer_saved_pid|$term_worker_outer_saved_start|$term_worker_outer_saved_group" >&2; exit 125; }
	managed_identity_pair_retired "$term_worker_inner_saved_pid" "$term_worker_inner_saved_start" "$term_worker_inner_saved_group" || { echo "graceful worker inner pair not retired: $term_worker_inner_saved_pid|$term_worker_inner_saved_start|$term_worker_inner_saved_group" >&2; exit 125; }
	exit "$term_worker_status"
fi

if [[ "${1:-}" == "--term-ownership-fallback-worker" && ( "$#" -eq 3 || "$#" -eq 4 ) ]]; then
	term_worker_root="$2"
	term_worker_trace="$3"
	term_worker_mode="${4:-normal}"
	[[ "$term_worker_mode" == "normal" || "$term_worker_mode" == "immutable" ]] || exit 125
	validate_owned_fixture_root "$term_worker_root" || exit 125
	[[ "$term_worker_trace" == /private/tmp/tsuri_title_b2_signal_trace.* ]] || exit 125
	[[ ! -e "$term_worker_trace" && ! -L "$term_worker_trace" ]] || exit 125
	term_worker_case="$term_worker_root/fallback"
	mkdir -m 700 "$term_worker_case"
	term_worker_script="$term_worker_case/outer.py"
	term_worker_ready="$term_worker_case/outer.ready"
	term_worker_outer_pid="$term_worker_case/outer.pid"
	term_worker_inner_pid="$term_worker_case/inner.pid"
	term_worker_outer_identity="$term_worker_case/outer.identity"
	term_worker_inner_identity="$term_worker_case/inner.identity"
	term_worker_outer_term="$term_worker_case/outer.term"
	term_worker_inner_term="$term_worker_case/inner.term"
	term_worker_lease="$term_worker_case/owner.lease"
	term_worker_identity_replaced="$term_worker_case/identity.replaced"
	term_worker_decoy_pid_file="$term_worker_case/decoy.pid"
	term_worker_decoy_identity="$term_worker_case/decoy.identity"
	term_worker_decoy_marker="$term_worker_case/decoy.term"
	term_worker_decoy_script="$term_worker_case/decoy.py"
	[[ "$term_worker_outer_pid" == "$term_worker_case/outer.pid" && "$term_worker_inner_pid" == "$term_worker_case/inner.pid" && "$term_worker_outer_identity" == "$term_worker_case/outer.identity" && "$term_worker_inner_identity" == "$term_worker_case/inner.identity" && "$term_worker_decoy_pid_file" == "$term_worker_case/decoy.pid" && "$term_worker_decoy_identity" == "$term_worker_case/decoy.identity" && "$term_worker_decoy_marker" == "$term_worker_case/decoy.term" ]] || exit 125
	term_worker_outer_saved_pid=""
	term_worker_outer_saved_start=""
	term_worker_outer_saved_parent=""
	term_worker_outer_saved_group=""
	term_worker_inner_saved_pid=""
	term_worker_inner_saved_start=""
	term_worker_inner_saved_parent=""
	term_worker_inner_saved_group=""
	term_worker_decoy_saved_pid=""
	term_worker_decoy_saved_start=""
	term_worker_decoy_saved_parent=""
	term_worker_decoy_saved_group=""
	create_managed_lease "$term_worker_lease" || exit 125
	create_owned_fixture_file "$term_worker_trace" "pending"
	create_owned_fixture_file "$term_worker_outer_pid" "pending"
	create_owned_fixture_file "$term_worker_inner_pid" "pending"
	create_owned_fixture_file "$term_worker_outer_identity" "pending"
	create_owned_fixture_file "$term_worker_inner_identity" "pending"
	create_owned_fixture_file "$term_worker_outer_term" "0"
	create_owned_fixture_file "$term_worker_inner_term" "0"
	term_worker_set_saved_pair() {
		local slot="$1" pid="$2" start="$3" parent="$4" group="$5"
		case "$slot" in
			outer)
				term_worker_outer_saved_pid="$pid"
				term_worker_outer_saved_start="$start"
				term_worker_outer_saved_parent="$parent"
				term_worker_outer_saved_group="$group";;
			inner)
				term_worker_inner_saved_pid="$pid"
				term_worker_inner_saved_start="$start"
				term_worker_inner_saved_parent="$parent"
				term_worker_inner_saved_group="$group";;
			decoy)
				term_worker_decoy_saved_pid="$pid"
				term_worker_decoy_saved_start="$start"
				term_worker_decoy_saved_parent="$parent"
				term_worker_decoy_saved_group="$group";;
			*) return 1;;
		esac
	}
	term_worker_reserve_pair() {
		local pid_file="$1" identity_file="$2" expected_parent="$3" slot="$4" pid start parent group sample previous="" stable=0 existing existing_pid existing_start existing_parent existing_group
		case "$slot" in
			outer) [[ -n "$term_worker_outer_saved_pid" ]] && return 0;;
			inner) [[ -n "$term_worker_inner_saved_pid" ]] && return 0;;
			decoy) [[ -n "$term_worker_decoy_saved_pid" ]] && return 0;;
			*) return 1;;
		esac
		[[ -s "$pid_file" ]] || return 1
		pid="$(<"$pid_file")"
		[[ "$pid" =~ ^[0-9]+$ ]] || return 1
		if [[ -s "$identity_file" && "$(<"$identity_file")" != "pending" ]]; then
			IFS='|' read -r existing_pid existing_start existing_parent existing_group <"$identity_file"
			[[ "$existing_pid" == "$pid" && -n "$existing_start" && "$existing_parent" =~ ^[0-9]+$ && "$existing_group" =~ ^[0-9]+$ ]] || return 1
			term_worker_set_saved_pair "$slot" "$existing_pid" "$existing_start" "$existing_parent" "$existing_group"
			return $?
		fi
		for _term_worker_reserve_attempt in $(seq 1 80); do
			start="$(process_start_identity "$pid")"
			parent="$(process_parent_id "$pid")"
			group="$(process_group_id "$pid")"
			if [[ -n "$start" && "$group" =~ ^[0-9]+$ && ( "$parent" == "$expected_parent" || "$parent" == "1" ) ]]; then
				sample="$start|$parent|$group"
				if [[ "$sample" == "$previous" ]]; then
					stable=$((stable + 1))
				else
					previous="$sample"
					stable=1
				fi
				if [[ "$stable" -ge 2 ]]; then
					write_owned_fixture_file "$identity_file" "$pid|$start|$parent|$group" || return 1
					term_worker_set_saved_pair "$slot" "$pid" "$start" "$parent" "$group" || return 1
					return 0
				fi
			else
				previous=""
				stable=0
			fi
			sleep 0.01
		done
		return 1
	}
	term_worker_cleanup_saved_pair() {
		local pid="$1" start="$2" parent="$3" group="$4" current_start current_parent current_group
		[[ "$pid" =~ ^[0-9]+$ && -n "$start" && "$group" =~ ^[0-9]+$ ]] || return 1
		managed_identity_pair_retired "$pid" "$start" "$group" && return 0
		current_start="$(process_start_identity "$pid")"
		current_parent="$(process_parent_id "$pid")"
		current_group="$(process_group_id "$pid")"
		[[ "$current_start" == "$start" && "$current_group" == "$group" && ( "$current_parent" == "$parent" || "$current_parent" == "1" ) ]] || return 1
		kill -KILL "$pid" 2>/dev/null || true
		managed_identity_pair_retired "$pid" "$start" "$group" || return 1
		if [[ "$pid" == "${managed_child_pid:-}" ]]; then
			wait "$pid" 2>/dev/null || true
		fi
	}
	term_worker_cleanup() {
		trap '' HUP INT TERM
		local status="$1" term_worker_decoy_state
		set +e
		term_worker_cleanup_saved_pair "$term_worker_inner_saved_pid" "$term_worker_inner_saved_start" "$term_worker_inner_saved_parent" "$term_worker_inner_saved_group" || status=125
		term_worker_cleanup_saved_pair "$term_worker_outer_saved_pid" "$term_worker_outer_saved_start" "$term_worker_outer_saved_parent" "$term_worker_outer_saved_group" || status=125
		if [[ "$term_worker_mode" == "immutable" ]]; then
			term_worker_decoy_state="$(ps -o stat= -p "$term_worker_decoy_saved_pid" 2>/dev/null | tr -d ' ' || true)"
			if ! kill -0 "$term_worker_decoy_saved_pid" 2>/dev/null || [[ -z "$term_worker_decoy_state" || "$term_worker_decoy_state" == Z* || "$(<"$term_worker_decoy_marker")" != "0" ]]; then
				status=125
			else
				if term_worker_cleanup_saved_pair "$term_worker_decoy_saved_pid" "$term_worker_decoy_saved_start" "$term_worker_decoy_saved_parent" "$term_worker_decoy_saved_group" && managed_identity_pair_retired "$term_worker_decoy_saved_pid" "$term_worker_decoy_saved_start" "$term_worker_decoy_saved_group"; then
					wait "$term_worker_decoy_saved_pid" 2>/dev/null || true
				else
					status=125
				fi
			fi
			if [[ "$status" == "0" ]]; then
				echo "title_exterior_visual_qa_persist: identity immutable focus pass replaced=1 signal=0"
			fi
		fi
		exec 9<&- 2>/dev/null || true
		set -e
		exit "$status"
	}
	trap 'term_worker_cleanup "$?"' EXIT
	exec 9<"$term_worker_lease"
	cat >"$term_worker_script" <<'PY'
import os
import signal
import sys
import time
from pathlib import Path

outer_pid_path = Path(sys.argv[1])
inner_pid_path = Path(sys.argv[2])
ready_path = Path(sys.argv[3])
outer_term_path = Path(sys.argv[4])
inner_term_path = Path(sys.argv[5])

def on_inner_term(_signum, _frame):
    inner_term_path.write_text("TERM", encoding="utf-8")

inner_pid = os.fork()
if inner_pid == 0:
    signal.signal(signal.SIGTERM, on_inner_term)
    inner_pid_path.write_text(str(os.getpid()), encoding="utf-8")
    while True:
        time.sleep(1)

outer_pid_path.write_text(str(os.getpid()), encoding="utf-8")
def on_outer_term(_signum, _frame):
    outer_term_path.write_text("TERM", encoding="utf-8")

signal.signal(signal.SIGTERM, on_outer_term)
ready_path.write_text("ready", encoding="utf-8")
inner_reaped = False
while True:
    if not inner_reaped:
        try:
            waited, _status = os.waitpid(inner_pid, os.WNOHANG)
            inner_reaped = waited == inner_pid
        except ChildProcessError:
            inner_reaped = True
    time.sleep(0.01)
PY
	managed_test_signal_trace_path="$term_worker_trace"
	managed_test_outer_wait_record="$term_worker_case/outer.waited"
	create_owned_fixture_file "$managed_test_outer_wait_record" "pending"
	managed_lease_path="$term_worker_lease"
	managed_direct_root_fixture=1
	python3 "$term_worker_script" "$term_worker_outer_pid" "$term_worker_inner_pid" "$term_worker_ready" "$term_worker_outer_term" "$term_worker_inner_term" &
	managed_child_pid="$!"
	term_worker_outer_pid_value="$managed_child_pid"
	write_owned_fixture_file "$term_worker_outer_pid" "$managed_child_pid" || exit 125
	term_worker_reserve_pair "$term_worker_outer_pid" "$term_worker_outer_identity" "$$" outer || exit 125
	for _term_worker_attempt in $(seq 1 120); do
		[[ -s "$term_worker_ready" && -s "$term_worker_inner_pid" ]] && break
		sleep 0.02
	done
	[[ -s "$term_worker_ready" && -s "$term_worker_inner_pid" ]] || exit 125
	managed_child_start="$(process_start_identity "$managed_child_pid")"
	managed_child_parent="$(process_parent_id "$managed_child_pid")"
	managed_child_group="$(process_group_id "$managed_child_pid")"
	managed_child_command="$(process_command_identity "$managed_child_pid")"
	[[ -n "$managed_child_start" && "$managed_child_parent" == "$$" && "$managed_child_group" =~ ^[0-9]+$ ]] || exit 125
	term_worker_reserve_pair "$term_worker_inner_pid" "$term_worker_inner_identity" "$term_worker_outer_pid_value" inner || exit 125
	if [[ "$term_worker_mode" == "immutable" ]]; then
		create_owned_fixture_file "$term_worker_decoy_pid_file" "pending"
		create_owned_fixture_file "$term_worker_decoy_identity" "pending"
		create_owned_fixture_file "$term_worker_decoy_marker" "0"
		create_owned_fixture_file "$term_worker_identity_replaced" "pending"
		cat >"$term_worker_decoy_script" <<'PY'
import signal
import sys
import time
from pathlib import Path

marker = Path(sys.argv[1])
def on_term(_signum, _frame):
    marker.write_text("TERM", encoding="utf-8")
    raise SystemExit(0)

signal.signal(signal.SIGTERM, on_term)
time.sleep(30)
PY
		python3 "$term_worker_decoy_script" "$term_worker_decoy_marker" &
		term_worker_decoy_pid="$!"
		write_owned_fixture_file "$term_worker_decoy_pid_file" "$term_worker_decoy_pid" || exit 125
		term_worker_reserve_pair "$term_worker_decoy_pid_file" "$term_worker_decoy_identity" "$$" decoy || exit 125
		write_owned_fixture_file "$term_worker_outer_pid" "$term_worker_decoy_pid" || exit 125
		write_owned_fixture_file "$term_worker_outer_identity" "$term_worker_decoy_pid|$term_worker_decoy_saved_start|$term_worker_decoy_saved_parent|$term_worker_decoy_saved_group" || exit 125
		write_owned_fixture_file "$term_worker_identity_replaced" "outer-record-replaced-with-decoy" || exit 125
		exit 0
	fi
	collect_managed_descendants
	collect_managed_lease_processes || exit 125
	PERSIST_RUNNER_CLEANUP_WAIT_ATTEMPTS=4
	set +e
	terminate_managed_child
	term_worker_status="$?"
	set -e
	write_managed_signal_trace || exit 125
	exec 9<&-
	[[ "$term_worker_status" == "0" ]] || exit 125
	[[ "$(<"$managed_test_outer_wait_record")" == "waited" ]] || exit 125
	IFS='|' read -r term_worker_outer_observed_pid term_worker_outer_observed_start term_worker_outer_observed_parent term_worker_outer_observed_group <"$term_worker_outer_identity"
	IFS='|' read -r term_worker_inner_observed_pid term_worker_inner_observed_start term_worker_inner_observed_parent term_worker_inner_observed_group <"$term_worker_inner_identity"
	[[ "$term_worker_outer_observed_pid" == "$term_worker_outer_saved_pid" && "$term_worker_outer_observed_start" == "$term_worker_outer_saved_start" && "$term_worker_outer_observed_parent" == "$term_worker_outer_saved_parent" && "$term_worker_outer_observed_group" == "$term_worker_outer_saved_group" ]] || exit 125
	[[ "$term_worker_inner_observed_pid" == "$term_worker_inner_saved_pid" && "$term_worker_inner_observed_start" == "$term_worker_inner_saved_start" && "$term_worker_inner_observed_parent" == "$term_worker_inner_saved_parent" && "$term_worker_inner_observed_group" == "$term_worker_inner_saved_group" ]] || exit 125
	managed_identity_pair_retired "$term_worker_outer_saved_pid" "$term_worker_outer_saved_start" "$term_worker_outer_saved_group" || exit 125
	managed_identity_pair_retired "$term_worker_inner_saved_pid" "$term_worker_inner_saved_start" "$term_worker_inner_saved_group" || exit 125
	[[ -z "$managed_child_pid" && -z "$managed_lease_path" ]] || exit 125
	trap - EXIT HUP INT TERM
	exit 0
fi

if [[ "${1:-}" == "--term-ownership-focus" && "$#" -eq 1 ]]; then
	term_focus_root="$(mktemp -d /private/tmp/tsuri_title_persist_term_ownership_focus.XXXXXX)"
	validate_owned_fixture_root "$term_focus_root" || exit 125
	term_focus_trace_graceful_tmp="$(mktemp /private/tmp/tsuri_title_b2_signal_trace.XXXXXX)"
	term_focus_trace_fallback_tmp="$(mktemp /private/tmp/tsuri_title_b2_signal_trace.XXXXXX)"
	term_focus_trace_graceful="$term_focus_trace_graceful_tmp"
	term_focus_trace_fallback="$term_focus_trace_fallback_tmp"
	unlink "$term_focus_trace_graceful_tmp"
	unlink "$term_focus_trace_fallback_tmp"
	term_focus_cleanup() {
		local status="$?" cleanup_status=0
		trap - EXIT HUP INT TERM
		for term_focus_trace in "$term_focus_trace_graceful" "$term_focus_trace_fallback"; do
			if [[ -e "$term_focus_trace" || -L "$term_focus_trace" ]]; then
				[[ ! -L "$term_focus_trace" ]] || cleanup_status=1
				unlink "$term_focus_trace" || cleanup_status=1
			fi
		done
		if [[ -d "$term_focus_root" && ! -L "$term_focus_root" ]]; then
			find "$term_focus_root" -depth -delete || cleanup_status=1
		fi
		[[ "$cleanup_status" == "0" ]] || status=125
		exit "$status"
	}
	trap term_focus_cleanup EXIT
	set +e
	"$0" --term-ownership-graceful-worker "$term_focus_root" "$term_focus_trace_graceful" >"$term_focus_root/graceful.worker.log" 2>&1
	term_focus_graceful_status="$?"
	"$0" --term-ownership-fallback-worker "$term_focus_root" "$term_focus_trace_fallback" >"$term_focus_root/fallback.worker.log" 2>&1
	term_focus_fallback_status="$?"
	set -e
	cat "$term_focus_root/graceful.worker.log" "$term_focus_root/fallback.worker.log"
	[[ "$term_focus_graceful_status" == "143" ]] || exit 125
	[[ "$term_focus_fallback_status" == "0" ]] || exit 125
	for term_focus_record in "$term_focus_root/graceful/inner.pid" "$term_focus_root/graceful/outer.pid" "$term_focus_root/graceful/outer.identity" "$term_focus_root/graceful/inner.identity" "$term_focus_root/fallback/outer.pid" "$term_focus_root/fallback/inner.pid" "$term_focus_root/fallback/outer.identity" "$term_focus_root/fallback/inner.identity"; do
		[[ -s "$term_focus_record" ]] || { echo "term focus missing record: $term_focus_record" >&2; find "$term_focus_root" -maxdepth 3 -type f -print >&2; exit 125; }
	done
	term_focus_graceful_inner_pid="$(<"$term_focus_root/graceful/inner.pid")"
	term_focus_graceful_outer_pid="$(<"$term_focus_root/graceful/outer.pid")"
	term_focus_fallback_outer_pid="$(<"$term_focus_root/fallback/outer.pid")"
	term_focus_fallback_inner_pid="$(<"$term_focus_root/fallback/inner.pid")"
	IFS='|' read -r term_focus_graceful_identity_pid term_focus_graceful_start term_focus_graceful_parent term_focus_graceful_group <"$term_focus_root/graceful/outer.identity"
	IFS='|' read -r term_focus_graceful_inner_identity_pid term_focus_graceful_inner_start term_focus_graceful_inner_parent term_focus_graceful_inner_group <"$term_focus_root/graceful/inner.identity"
	IFS='|' read -r term_focus_fallback_outer_identity_pid term_focus_fallback_outer_start term_focus_fallback_outer_parent term_focus_fallback_outer_group <"$term_focus_root/fallback/outer.identity"
	IFS='|' read -r term_focus_fallback_inner_identity_pid term_focus_fallback_inner_start term_focus_fallback_inner_parent term_focus_fallback_inner_group <"$term_focus_root/fallback/inner.identity"
	[[ "$term_focus_graceful_identity_pid" == "$term_focus_graceful_outer_pid" && -n "$term_focus_graceful_start" ]] || exit 125
	[[ "$term_focus_graceful_inner_identity_pid" == "$term_focus_graceful_inner_pid" && -n "$term_focus_graceful_inner_start" ]] || exit 125
	[[ "$term_focus_fallback_outer_identity_pid" == "$term_focus_fallback_outer_pid" && -n "$term_focus_fallback_outer_start" ]] || exit 125
	[[ "$term_focus_fallback_inner_identity_pid" == "$term_focus_fallback_inner_pid" && -n "$term_focus_fallback_inner_start" ]] || exit 125
	managed_identity_pair_retired "$term_focus_graceful_outer_pid" "$term_focus_graceful_start" "$term_focus_graceful_group" || { echo "term focus graceful outer pair was not retired" >&2; exit 125; }
	managed_identity_pair_retired "$term_focus_graceful_inner_pid" "$term_focus_graceful_inner_start" "$term_focus_graceful_inner_group" || { echo "term focus graceful inner pair was not retired" >&2; exit 125; }
	managed_identity_pair_retired "$term_focus_fallback_outer_pid" "$term_focus_fallback_outer_start" "$term_focus_fallback_outer_group" || { echo "term focus fallback outer pair was not retired" >&2; exit 125; }
	managed_identity_pair_retired "$term_focus_fallback_inner_pid" "$term_focus_fallback_inner_start" "$term_focus_fallback_inner_group" || { echo "term focus fallback inner pair was not retired" >&2; exit 125; }
	[[ "$(<"$term_focus_root/graceful/inner.term")" == "TERM" ]] || exit 125
	[[ "$(<"$term_focus_root/graceful/outer.waited")" == "waited" ]] || exit 125
	[[ -f "$term_focus_trace_graceful" && ! -L "$term_focus_trace_graceful" ]] || exit 125
	[[ "$(stat -f '%Su' "$term_focus_trace_graceful")" == "$(id -un)" ]] || exit 125
	term_focus_graceful_expected="$(printf 'TERM|%s|%s' "$term_focus_graceful_outer_pid" "$term_focus_graceful_start")"
	[[ "$(<"$term_focus_trace_graceful")" == "$term_focus_graceful_expected" ]] || { echo "term focus graceful trace mismatch: $(<"$term_focus_trace_graceful") expected=$term_focus_graceful_expected" >&2; exit 125; }
	[[ -f "$term_focus_trace_fallback" && ! -L "$term_focus_trace_fallback" ]] || exit 125
	[[ "$(<"$term_focus_root/fallback/outer.term")" == "TERM" ]] || exit 125
	[[ "$(<"$term_focus_root/fallback/inner.term")" == "0" ]] || exit 125
	[[ "$(<"$term_focus_root/fallback/outer.waited")" == "waited" ]] || exit 125
	term_focus_fallback_expected="$(printf 'TERM|%s|%s\nKILL|%s|%s\nKILL|%s|%s' \
		"$term_focus_fallback_outer_pid" "$term_focus_fallback_outer_start" \
		"$term_focus_fallback_inner_pid" "$term_focus_fallback_inner_start" \
		"$term_focus_fallback_outer_pid" "$term_focus_fallback_outer_start")"
	[[ "$(<"$term_focus_trace_fallback")" == "$term_focus_fallback_expected" ]] || { echo "term focus fallback trace mismatch: $(<"$term_focus_trace_fallback") expected=$term_focus_fallback_expected" >&2; exit 125; }
	[[ ! -e "$term_focus_root/fallback/owner.lease" ]] || exit 125
	echo "title_exterior_visual_qa_persist: term ownership focus pass graceful=143 fallback=0 trace=exact"
	trap - EXIT HUP INT TERM
	term_focus_cleanup 0
fi

if [[ "${1:-}" == "--term-ownership-negative-focus" && ( "$#" -eq 1 || "$#" -eq 2 ) ]]; then
	term_negative_root="$(mktemp -d /private/tmp/tsuri_title_persist_term_negative_focus.XXXXXX)"
	term_negative_result_path="${2:-}"
	if [[ -n "$term_negative_result_path" ]]; then
		[[ "$term_negative_result_path" == /private/tmp/tsuri_title_lease_negative_root.* && -f "$term_negative_result_path" && ! -L "$term_negative_result_path" ]] || exit 125
	fi
	validate_owned_fixture_root "$term_negative_root" || exit 125
	term_negative_pids=()
	term_negative_starts=()
	term_negative_parents=()
	term_negative_groups=()
	term_negative_register() {
		term_negative_pids+=("$1")
		term_negative_starts+=("$2")
		term_negative_parents+=("$3")
		term_negative_groups+=("$4")
	}
	term_negative_cleanup() {
		trap '' HUP INT TERM
		local status="$1" index pid start parent group current_start current_parent current_group
		set +e
		for index in "${!term_negative_pids[@]}"; do
			pid="${term_negative_pids[$index]}"
			start="${term_negative_starts[$index]}"
			parent="${term_negative_parents[$index]}"
			group="${term_negative_groups[$index]}"
			[[ "$pid" =~ ^[0-9]+$ && -n "$start" ]] || { status=125; continue; }
			if ! managed_identity_pair_retired "$pid" "$start" "$group"; then
				current_start="$(process_start_identity "$pid")"
				current_parent="$(process_parent_id "$pid")"
				current_group="$(process_group_id "$pid")"
				if [[ "$current_start" != "$start" || "$current_group" != "$group" || ( "$current_parent" != "$parent" && "$current_parent" != "1" ) ]]; then
					status=125
					continue
				fi
				kill -KILL "$pid" 2>/dev/null || true
				if managed_identity_pair_retired "$pid" "$start" "$group"; then
					wait "$pid" 2>/dev/null || true
				else
					status=125
				fi
			fi
		done
		if [[ -n "$term_negative_result_path" ]]; then
			write_owned_fixture_file "$term_negative_result_path" "$term_negative_root" || status=125
		fi
		if [[ "$status" == "0" && -d "$term_negative_root" && ! -L "$term_negative_root" ]]; then
			find "$term_negative_root" -depth -delete || status=125
		fi
		if [[ "$status" == "0" && -e "$term_negative_root" ]]; then
			status=125
		fi
		set -e
		exit "$status"
	}
	trap 'term_negative_cleanup "$?"' EXIT

	# (a) A lease holder that reparented to launchd is still owned only when the
	# fresh lease FD scan and start/command/PGID identity all agree.
	term_negative_reparent_root="$term_negative_root/reparent"
	mkdir -m 700 "$term_negative_reparent_root"
	term_negative_reparent_lease="$term_negative_reparent_root/owner.lease"
	term_negative_reparent_pid="$term_negative_reparent_root/holder.pid"
	term_negative_reparent_ready="$term_negative_reparent_root/ready"
	create_managed_lease "$term_negative_reparent_lease" || exit 125
	exec 9<"$term_negative_reparent_lease"
	cat >"$term_negative_reparent_root/holder.py" <<'PY'
import os
import signal
import sys
import time
from pathlib import Path

pid_path = Path(sys.argv[1])
ready_path = Path(sys.argv[2])
child = os.fork()
if child == 0:
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    pid_path.write_text(str(os.getpid()), encoding="utf-8")
    ready_path.write_text("ready", encoding="utf-8")
    time.sleep(30)
    raise SystemExit(0)
for _ in range(100):
    if ready_path.exists():
        os._exit(0)
    time.sleep(0.01)
os._exit(125)
PY
	python3 "$term_negative_reparent_root/holder.py" "$term_negative_reparent_pid" "$term_negative_reparent_ready" &
	term_negative_reparent_parent="$!"
	for _term_negative_attempt in $(seq 1 120); do
		[[ -s "$term_negative_reparent_ready" ]] && break
		sleep 0.01
	done
	wait "$term_negative_reparent_parent" 2>/dev/null || true
	term_negative_reparent_pid_value="$(<"$term_negative_reparent_pid")"
	term_negative_reparent_start="$(process_start_identity "$term_negative_reparent_pid_value")"
	term_negative_reparent_parent_value="$(process_parent_id "$term_negative_reparent_pid_value")"
	term_negative_reparent_group="$(process_group_id "$term_negative_reparent_pid_value")"
	[[ "$term_negative_reparent_pid_value" =~ ^[0-9]+$ && "$term_negative_reparent_parent_value" == "1" && -n "$term_negative_reparent_start" && "$term_negative_reparent_group" =~ ^[0-9]+$ ]] || exit 125
	term_negative_register "$term_negative_reparent_pid_value" "$term_negative_reparent_start" "$term_negative_reparent_parent_value" "$term_negative_reparent_group"
	managed_child_pid=""
	managed_direct_root_fixture=1
	managed_lease_path="$term_negative_reparent_lease"
	PERSIST_RUNNER_CLEANUP_WAIT_ATTEMPTS=4
	collect_managed_lease_processes || exit 125
	set +e
	terminate_managed_child
	term_negative_reparent_status="$?"
	set -e
	[[ "$term_negative_reparent_status" == "0" ]] || exit 125
	managed_identity_pair_retired "$term_negative_reparent_pid_value" "$term_negative_reparent_start" "$term_negative_reparent_group" || exit 125
	[[ ! -e "$term_negative_reparent_lease" && -z "$managed_lease_path" ]] || exit 125
	exec 9<&-
	managed_direct_root_fixture=0

	# (b) A failed final reclassification must leave the active ledger empty and
	# must not signal the still-live PID. The fixture owner then restores the
	# exact pair before its one cleanup KILL.
	term_negative_reclass_root="$term_negative_root/reclass"
	mkdir -m 700 "$term_negative_reclass_root"
	python3 -c 'import time; time.sleep(30)' &
	term_negative_reclass_pid="$!"
	term_negative_reclass_start="$(process_start_identity "$term_negative_reclass_pid")"
	term_negative_reclass_parent="$(process_parent_id "$term_negative_reclass_pid")"
	term_negative_reclass_group="$(process_group_id "$term_negative_reclass_pid")"
	term_negative_reclass_command="$(process_command_identity "$term_negative_reclass_pid")"
	term_negative_register "$term_negative_reclass_pid" "$term_negative_reclass_start" "$term_negative_reclass_parent" "$term_negative_reclass_group"
	managed_child_pid="$term_negative_reclass_pid"
	managed_child_start="$term_negative_reclass_start"
	managed_child_parent="$term_negative_reclass_parent"
	managed_child_group="$term_negative_reclass_group"
	managed_child_command="$term_negative_reclass_command"
	managed_direct_root_fixture=1
	reset_managed_snapshot_registry
	snapshot_managed_process "$term_negative_reclass_pid"
	term_negative_reclass_trace="$term_negative_reclass_root/trace"
	term_negative_reclass_trace_seed="SEED|$term_negative_reclass_pid|$term_negative_reclass_start"
	create_owned_fixture_file "$term_negative_reclass_trace" "$term_negative_reclass_trace_seed"
	managed_trace_phases=(SEED)
	managed_trace_pids=("$term_negative_reclass_pid")
	managed_trace_starts=("$term_negative_reclass_start")
	term_negative_reclass_trace_phases_before=("${managed_trace_phases[@]}")
	term_negative_reclass_trace_pids_before=("${managed_trace_pids[@]}")
	term_negative_reclass_trace_starts_before=("${managed_trace_starts[@]}")
	managed_cleanup_failure=0
	managed_test_final_reclass_failure=1
	set +e
	signal_verified_snapshot_process_once KILL 0
	term_negative_reclass_signal_status="$?"
	set -e
	[[ "$term_negative_reclass_signal_status" != "0" && "${#managed_signal_pids[@]}" == "0" ]] || exit 125
	[[ "$managed_cleanup_failure" == "1" ]] || exit 125
	[[ "$(<"$term_negative_reclass_trace")" == "$term_negative_reclass_trace_seed" ]] || exit 125
	[[ "${#managed_trace_phases[@]}" == "1" && "${managed_trace_phases[0]}" == "SEED" && "${managed_trace_pids[0]}" == "$term_negative_reclass_pid" && "${managed_trace_starts[0]}" == "$term_negative_reclass_start" ]] || exit 125
	[[ "$(process_start_identity "$term_negative_reclass_pid")" == "$term_negative_reclass_start" && "$(process_parent_id "$term_negative_reclass_pid")" == "$term_negative_reclass_parent" && "$(process_group_id "$term_negative_reclass_pid")" == "$term_negative_reclass_group" && "$(ps -o stat= -p "$term_negative_reclass_pid" 2>/dev/null | tr -d ' ')" != Z* ]] || exit 125
	kill -KILL "$term_negative_reclass_pid" 2>/dev/null || exit 125
	if managed_identity_pair_retired "$term_negative_reclass_pid" "$term_negative_reclass_start" "$term_negative_reclass_group"; then
		wait "$term_negative_reclass_pid" 2>/dev/null || true
	else
		exit 125
	fi
	clear_managed_child_state || exit 125
	[[ "$(<"$term_negative_reclass_trace")" == "$term_negative_reclass_trace_seed" ]] || exit 125
	[[ "${#managed_trace_phases[@]}" == "${#term_negative_reclass_trace_phases_before[@]}" && "${#managed_trace_pids[@]}" == "${#term_negative_reclass_trace_pids_before[@]}" && "${#managed_trace_starts[@]}" == "${#term_negative_reclass_trace_starts_before[@]}" ]] || exit 125
	for _term_negative_trace_index in "${!term_negative_reclass_trace_phases_before[@]}"; do
		[[ "${managed_trace_phases[$_term_negative_trace_index]}" == "${term_negative_reclass_trace_phases_before[$_term_negative_trace_index]}" && "${managed_trace_pids[$_term_negative_trace_index]}" == "${term_negative_reclass_trace_pids_before[$_term_negative_trace_index]}" && "${managed_trace_starts[$_term_negative_trace_index]}" == "${term_negative_reclass_trace_starts_before[$_term_negative_trace_index]}" ]] || exit 125
	done
	[[ "${#managed_signal_pids[@]}" == "0" && "${#managed_signal_starts[@]}" == "0" && "${#managed_signal_phases[@]}" == "0" ]] || exit 125
	reset_managed_signal_trace
	[[ "${#managed_trace_pids[@]}" == "0" && "${#managed_trace_starts[@]}" == "0" && "${#managed_trace_phases[@]}" == "0" ]] || exit 125
	managed_direct_root_fixture=0

	# (c) A real run_managed pending signal with failed ownership is normalized to
	# 125, never to the requested 143. This hook is set only by this selector.
	term_negative_signal_root="$term_negative_root/signal-failure"
	mkdir -m 700 "$term_negative_signal_root"
	term_negative_signal_script="$term_negative_signal_root/child.py"
	cat >"$term_negative_signal_script" <<'PY'
import os
import signal
import time

time.sleep(2.5)
os.kill(int(os.environ["TSURI_B2_WRAPPER_PID"]), signal.SIGTERM)
time.sleep(3)
PY
	managed_test_force_signal_failure=1
	export TSURI_B2_WRAPPER_PID="$$"
	set +e
	TSURI_TITLE_EXTERIOR_CHILD_LOG_DIR="$term_negative_signal_root" \
	TSURI_TITLE_EXTERIOR_CHILD_TIMEOUT_SECONDS=6 \
	run_managed python3 "$term_negative_signal_script"
	term_negative_signal_status="$?"
	set -e
	managed_test_force_signal_failure=0
	[[ "$term_negative_signal_status" == "125" && "$managed_cleanup_failure" == "1" ]] || exit 125
	clear_managed_child_state || exit 125
	managed_signal_pending=0

	# (d) Clearing the active ledger must not poison a new resource with the same
	# identity key; the audit trace is deliberately independent and reset only at
	# the next run boundary.
	managed_signal_phases=(TERM)
	managed_signal_pids=(12345)
	managed_signal_starts=(same-start)
	clear_managed_child_state || exit 125
	managed_signal_ledger_contains TERM 12345 same-start && exit 125 || true
	managed_signal_ledger_register TERM 12345 same-start
	managed_signal_ledger_contains TERM 12345 same-start || exit 125
	reset_managed_signal_ledger
	echo "title_exterior_visual_qa_persist: term ownership negative focus pass ppid1=reaped reclass=unregistered(rc125)=no-signal trace-preserved signal_failure=125 ledger=reset"
	trap - EXIT HUP INT TERM
	term_negative_cleanup 0
fi

if [[ "${1:-}" == "--graceful-term-focus" && "$#" -eq 1 ]]; then
	graceful_focus_root="$(mktemp -d /private/tmp/tsuri_title_persist_graceful_term_focus.XXXXXX)"
	graceful_focus_script="$graceful_focus_root/graceful_term.py"
	graceful_focus_marker="$graceful_focus_root/handled"
	graceful_focus_status=125
	cat >"$graceful_focus_script" <<'PY'
import pathlib
import signal
import sys
import time

marker = pathlib.Path(sys.argv[1])

def on_term(_signum, _frame):
    marker.write_text("handled", encoding="utf-8")
    raise SystemExit(0)

signal.signal(signal.SIGTERM, on_term)
time.sleep(30)
PY
	cleanup_graceful_focus() {
		if [[ -d "$graceful_focus_root" && ! -L "$graceful_focus_root" ]]; then
			find "$graceful_focus_root" -depth -delete
		fi
	}
	trap cleanup_graceful_focus EXIT
	set +e
	TSURI_TITLE_EXTERIOR_CHILD_TIMEOUT_SECONDS=0.3 \
		run_managed python3 "$graceful_focus_script" "$graceful_focus_marker"
	graceful_focus_status=$?
	set -e
	[[ "$graceful_focus_status" == "124" ]] || {
		echo "graceful TERM focus expected rc124, got $graceful_focus_status" >&2
		exit 1
	}
	[[ -s "$graceful_focus_marker" ]] || {
		echo "graceful TERM handler did not execute before runner grace expired" >&2
		exit 1
	}
	echo "title_exterior_visual_qa_persist: graceful TERM handler pass rc=$graceful_focus_status"
	exit 0
fi

if [[ "${1:-}" == "--same-session-close-fds-focus" && "$#" -eq 1 ]]; then
	same_session_focus_root="$(mktemp -d /private/tmp/tsuri_title_persist_same_session_focus.XXXXXX)"
	same_session_focus_script="$same_session_focus_root/close_fds_child.py"
	same_session_focus_pid="$same_session_focus_root/pid"
	same_session_focus_grandchild_pid="$same_session_focus_root/grandchild.pid"
	same_session_focus_status=125
	cat >"$same_session_focus_script" <<'PY'
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

pid_path = Path(sys.argv[1])
grandchild_pid_path = pid_path.with_name("grandchild.pid")
# This is the trusted stdio-inheriting daemon path. A daemon that deliberately
# closes stdout/stderr is outside the secondary-lease contract.
grandchild_code = (
    "import signal,time; "
    "signal.signal(signal.SIGTERM, signal.SIG_IGN); "
    "time.sleep(30)"
)
child = subprocess.Popen(
    [
        sys.executable,
        "-c",
        (
            "import pathlib,signal,subprocess,sys,time; "
            "signal.signal(signal.SIGTERM, signal.SIG_IGN); "
            "time.sleep(1); "
            f"grandchild=subprocess.Popen([sys.executable,'-c',{grandchild_code!r}], close_fds=True); "
            f"pathlib.Path({str(grandchild_pid_path)!r}).write_text(str(grandchild.pid), encoding='utf-8'); "
            "time.sleep(30)"
        ),
    ],
    close_fds=True,
    start_new_session=True,
)
pid_path.write_text(str(child.pid), encoding="utf-8")
time.sleep(2.5)
PY
	cleanup_same_session_focus() {
		local exit_status="$?" cleanup_status=0
		trap - EXIT HUP INT TERM
		set +e
		if [[ -n "$managed_child_pid" || -n "$managed_lease_path" ]]; then
			terminate_managed_child
			cleanup_status=$?
		fi
		if [[ "$cleanup_status" != "0" ]]; then
			exit_status=125
			echo "same-session close_fds focus cleanup failed; preserving recovery state" >&2
			exit "$exit_status"
		fi
		if [[ -d "$same_session_focus_root" && ! -L "$same_session_focus_root" ]]; then
			find "$same_session_focus_root" -depth -delete
		fi
		exit "$exit_status"
	}
	trap cleanup_same_session_focus EXIT
	trap 'exit 129' HUP
	trap 'exit 130' INT
	trap 'exit 143' TERM
	set +e
	TSURI_TITLE_EXTERIOR_CHILD_LOG_DIR="$same_session_focus_root" \
	TSURI_TITLE_EXTERIOR_CHILD_TIMEOUT_SECONDS=5 \
	TSURI_EXPORT_COMMAND_RUNNER_TEST_SAME_SESSION_CLOSE_FDS=1 \
	run_managed python3 "$same_session_focus_script" "$same_session_focus_pid"
	same_session_focus_status=$?
	set -e
	[[ -s "$same_session_focus_pid" ]] || {
		echo "same-session close_fds focus did not publish child PID" >&2
		exit 125
	}
	[[ -s "$same_session_focus_grandchild_pid" ]] || {
		echo "same-session close_fds focus did not publish late grandchild PID" >&2
		exit 125
	}
	same_session_focus_pid_value="$(<"$same_session_focus_pid")"
	same_session_focus_grandchild_pid_value="$(<"$same_session_focus_grandchild_pid")"
	[[ "$same_session_focus_status" == "125" ]] || {
		echo "same-session close_fds focus expected rc125, got $same_session_focus_status" >&2
		exit 1
	}
	for _same_session_attempt in $(seq 1 100); do
		if ! kill -0 "$same_session_focus_pid_value" 2>/dev/null; then
			break
		fi
		sleep 0.02
	done
	if kill -0 "$same_session_focus_pid_value" 2>/dev/null; then
		echo "same-session close_fds focus left a live PID: $same_session_focus_pid_value" >&2
		exit 125
	fi
	if kill -0 "$same_session_focus_grandchild_pid_value" 2>/dev/null; then
		echo "same-session close_fds focus left a live late grandchild PID: $same_session_focus_grandchild_pid_value" >&2
		exit 125
	fi
	echo "title_exterior_visual_qa_persist: same-session close_fds path pass rc=$same_session_focus_status"
	exit 0
fi

if [[ "${1:-}" == "--late-descendant-focus" && "$#" -eq 1 ]]; then
	# Narrow test-only selector. It never enters evidence publish and uses only
	# its own /private/tmp sandbox to exercise owned ancestry, live same-PGID
	# unverified failure, and an already-gone process.
	focus_root="$(mktemp -d /private/tmp/tsuri_title_persist_late_focus.XXXXXX)"
	focus_root_record="${TSURI_TITLE_EXTERIOR_FOCUS_ROOT_RECORD:-}"
	[[ -n "$focus_root_record" && -f "$focus_root_record" && ! -L "$focus_root_record" ]] || {
		echo "late-descendant focus requires an owned regular root record" >&2
		exit 125
	}
	focus_record_parent="$(cd "${focus_root_record%/*}" 2>/dev/null && pwd -P)"
	focus_record_base="${focus_root_record##*/}"
	[[ "$focus_record_parent" == "/private/tmp" && "$focus_record_base" =~ ^tsuri_title_[A-Za-z0-9._-]+$ && "$(stat -f '%Su' "$focus_root_record" 2>/dev/null || true)" == "$(id -un)" ]] || {
		echo "late-descendant focus root record is not an owned /private/tmp regular file" >&2
		exit 125
	}
	focus_record_inode="$(stat -f '%i' "$focus_root_record")"
	python3 - "$focus_root_record" "$focus_record_inode" "$focus_root" <<'PY'
import os
import sys

path, expected_inode, root = sys.argv[1:]
flags = os.O_WRONLY | getattr(os, "O_NOFOLLOW", 0)
fd = os.open(path, flags)
try:
    current = os.fstat(fd)
    if str(current.st_ino) != expected_inode or current.st_uid != os.getuid():
        raise SystemExit("focus root record identity changed")
    os.ftruncate(fd, 0)
    os.write(fd, (root + "\n").encode())
finally:
    os.close(fd)
PY
	focus_pids=()
	focus_starts=()
	focus_groups=()
	focus_parents=()
	focus_commands=()
	focus_register_owned() {
		local pid="$1"
		focus_pids+=("$pid")
		focus_starts+=("$(process_start_identity "$pid")")
		focus_groups+=("$(process_group_id "$pid")")
		focus_parents+=("$(process_parent_id "$pid")")
		focus_commands+=("$(process_command_identity "$pid")")
	}
	focus_cleanup() {
		local saved="${1:-$?}" pid index current_start current_group current_parent current_command
		trap - EXIT HUP INT TERM
		for index in "${!focus_pids[@]}"; do
			pid="${focus_pids[$index]}"
			if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
				current_start="$(process_start_identity "$pid")"
				current_group="$(process_group_id "$pid")"
				current_parent="$(process_parent_id "$pid")"
				current_command="$(process_command_identity "$pid")"
				if [[ "$current_start" != "${focus_starts[$index]}" || "$current_group" != "${focus_groups[$index]}" || "$current_parent" != "${focus_parents[$index]}" || "$current_command" != "${focus_commands[$index]}" ]]; then
					echo "focused cleanup refused PID reuse signal: $pid" >&2
					saved=125
					continue
				fi
				kill -KILL "$pid" 2>/dev/null || true
				wait "$pid" 2>/dev/null || true
			fi
		done
		if [[ "$saved" == "0" ]]; then
			find "$focus_root" -depth -delete
		else
			echo "focused cleanup retained sandbox for diagnosis: $focus_root" >&2
		fi
		exit "$saved"
	}
	trap 'focus_cleanup 129' HUP
	trap 'focus_cleanup 130' INT
	trap 'focus_cleanup 143' TERM
	trap focus_cleanup EXIT
	printf 'focus-root=%s\n' "$focus_root"
	focus_kill_owned() {
		local pid="$1" start="$2" group="$3" parent="$4" command="$5"
		[[ "$(process_start_identity "$pid")" == "$start" ]] || return 1
		[[ "$(process_group_id "$pid")" == "$group" ]] || return 1
		[[ "$(process_parent_id "$pid")" == "$parent" ]] || return 1
		[[ "$(process_command_identity "$pid")" == "$command" ]] || return 1
		kill -KILL "$pid" 2>/dev/null || true
		wait "$pid" 2>/dev/null || true
		! kill -0 "$pid" 2>/dev/null
	}
	focus_kill_saved_snapshot() {
		local index="$1" pid="${managed_snapshot_pids[$1]}"
		snapshot_process_identity_is_owned "$index" || return 1
		kill -KILL "$pid" 2>/dev/null || true
		for _focus_kill_wait in $(seq 1 100); do
			kill -0 "$pid" 2>/dev/null || return 0
			sleep 0.01
		done
		return 1
	}
	cat >"$focus_root/owned_tree.py" <<'PY'
import os, sys, time
os.setpgid(0, os.getpid())
child = os.fork()
if child == 0:
    open(sys.argv[1], "w", encoding="utf-8").write(str(os.getpid()))
    time.sleep(30)
else:
    open(sys.argv[1] + ".parent", "w", encoding="utf-8").write(str(os.getpid()))
    time.sleep(30)
PY
	cat >"$focus_root/group_leader.py" <<'PY'
import os, sys, time
os.setpgid(0, os.getpid())
open(sys.argv[1], "w", encoding="utf-8").write(str(os.getpid()))
time.sleep(float(sys.argv[2]) if len(sys.argv) > 2 else 30)
PY
	cat >"$focus_root/group_sibling.py" <<'PY'
import os, sys, time
os.setpgid(0, int(sys.argv[1]))
time.sleep(30)
PY

	# (a) Saved parent/child ancestry is collected and safely reaped.
	python3 "$focus_root/owned_tree.py" "$focus_root/owned_child.pid" &
	owned_parent=$!
	focus_register_owned "$owned_parent"
	for _ in $(seq 1 100); do [[ -s "$focus_root/owned_child.pid" ]] && break; sleep 0.01; done
	owned_child="$(<"$focus_root/owned_child.pid")"
	focus_register_owned "$owned_child"
	managed_child_pid="$owned_parent"
	managed_child_start="$(process_start_identity "$owned_parent")"
	managed_child_parent="$(process_parent_id "$owned_parent")"
	managed_child_group="$(process_group_id "$owned_parent")"
	managed_child_command="$(process_command_identity "$owned_parent")"
	collect_managed_descendants
	[[ "${#managed_snapshot_pids[@]}" -ge 2 ]] || { echo "focused owned ancestry was not collected" >&2; exit 1; }
	owned_child_index="$(snapshot_index_for_pid "$owned_child" || true)"
	[[ "$owned_child_index" =~ ^[0-9]+$ ]] || { echo "focused owned child was not snapshotted" >&2; exit 1; }
	owned_parent_start="$managed_child_start"
	owned_parent_group="$managed_child_group"
	owned_parent_parent="$managed_child_parent"
	owned_parent_command="$managed_child_command"
	focus_kill_owned "$owned_parent" "$owned_parent_start" "$owned_parent_group" "$owned_parent_parent" "$owned_parent_command" || { echo "focused owned parent identity changed" >&2; exit 1; }
	for _ in $(seq 1 100); do [[ "$(process_parent_id "$owned_child")" == "1" ]] && break; sleep 0.01; done
	[[ "$(process_parent_id "$owned_child")" == "1" ]] || { echo "focused owned child did not reparent" >&2; exit 1; }
	set +e
	collect_managed_late_descendants
	late_reparent_status=$?
	set -e
	[[ "$late_reparent_status" == "0" ]] || { echo "focused registered reparented child became unverified" >&2; exit 1; }
	snapshot_process_identity_is_owned "$owned_child_index" || { echo "focused registered reparented child lost saved identity proof" >&2; exit 1; }
	focus_kill_saved_snapshot "$owned_child_index" || { echo "focused owned descendant identity-safe reap failed" >&2; exit 1; }
	clear_managed_child_state || exit 1
	focus_pids=()
	focus_starts=()
	focus_groups=()
	focus_parents=()
	focus_commands=()

	# (b) A live sibling in the permitted command PGID is not owned. It must
	# remain alive and un-signaled while cleanup becomes rc125/fail-closed.
	python3 "$focus_root/group_leader.py" "$focus_root/group_ready" &
	managed_child_pid=$!
	focus_register_owned "$managed_child_pid"
	for _ in $(seq 1 100); do [[ -s "$focus_root/group_ready" ]] && break; sleep 0.01; done
	managed_child_start="$(process_start_identity "$managed_child_pid")"
	managed_child_parent="$(process_parent_id "$managed_child_pid")"
	managed_child_group="$(process_group_id "$managed_child_pid")"
	managed_child_command="$(process_command_identity "$managed_child_pid")"
	python3 "$focus_root/group_sibling.py" "$managed_child_group" &
	sibling_pid=$!
	focus_register_owned "$sibling_pid"
	for _ in $(seq 1 100); do [[ "$(process_group_id "$sibling_pid")" == "$managed_child_group" ]] && break; sleep 0.01; done
	sibling_start="$(process_start_identity "$sibling_pid")"
	sibling_parent="$(process_parent_id "$sibling_pid")"
	sibling_group="$(process_group_id "$sibling_pid")"
	sibling_command="$(process_command_identity "$sibling_pid")"
	set +e
	collect_managed_late_descendants
	late_status=$?
	set -e
	[[ "$late_status" == "2" && "$managed_late_unverified" == "1" ]] || { echo "focused same-PGID unverified process was not fail-closed" >&2; exit 1; }
	[[ "${#managed_snapshot_pids[@]}" == "1" && "${managed_snapshot_pids[0]}" == "$managed_child_pid" ]] || { echo "focused unverified process entered registry" >&2; exit 1; }
	kill -0 "$sibling_pid" 2>/dev/null || { echo "focused sibling vanished before no-signal check" >&2; exit 1; }
	set +e
	terminate_managed_child
	terminate_status=$?
	set -e
	echo "focused unverified cleanup rc=$terminate_status"
	[[ "$terminate_status" != "0" ]] || { echo "focused unverified cleanup unexpectedly succeeded" >&2; exit 1; }
	kill -0 "$sibling_pid" 2>/dev/null || { echo "focused unverified sibling was signaled" >&2; exit 1; }
	focus_kill_owned "$managed_child_pid" "$managed_child_start" "$managed_child_group" "$managed_child_parent" "$managed_child_command" || { echo "focused managed leader identity changed" >&2; exit 1; }
	focus_kill_owned "$sibling_pid" "$sibling_start" "$sibling_group" "$sibling_parent" "$sibling_command" || { echo "focused sibling identity changed" >&2; exit 1; }
	clear_managed_child_state || exit 1
	focus_pids=()
	focus_starts=()
	focus_groups=()
	focus_parents=()
	focus_commands=()

	# (c) A saved process group with no live members is success, not unverified.
	python3 "$focus_root/group_leader.py" "$focus_root/gone_ready" 0.05 &
	gone_pid=$!
	focus_register_owned "$gone_pid"
	for _ in $(seq 1 100); do [[ -s "$focus_root/gone_ready" ]] && break; sleep 0.01; done
	managed_child_pid="$gone_pid"
	managed_child_group="$(process_group_id "$gone_pid")"
	wait "$gone_pid" 2>/dev/null || true
	set +e
	collect_managed_late_descendants
	gone_status=$?
	set -e
	[[ "$gone_status" == "0" && "$managed_late_unverified" == "0" ]] || { echo "focused gone process was misclassified" >&2; exit 1; }
	focus_pids=()
	focus_starts=()
	focus_groups=()
	focus_parents=()
	focus_commands=()
	echo "title_exterior_visual_qa_persist: focused late-descendant tri-state pass"
	exit 0
fi

if [[ "${1:-}" == "--pid-reuse-negative" ]]; then
	reuse_test_dir="${TSURI_TITLE_EXTERIOR_PID_REUSE_TEST_DIR:-$(mktemp -d /private/tmp/tsuri_title_persist_pid_reuse_run.XXXXXX)}"
	validate_owned_fixture_root "$reuse_test_dir" || {
		echo "PID reuse fixture test directory must be an owned physical /private/tmp/tsuri_* root: $reuse_test_dir" >&2
		exit 125
	}
	reuse_marker="$(mktemp "$reuse_test_dir/tsuri_title_persist_pid_reuse_marker.XXXXXX")"
	reuse_pid_file="$(mktemp "$reuse_test_dir/tsuri_title_persist_pid_reuse_pid.XXXXXX")"
	reuse_script="$(mktemp "$reuse_test_dir/tsuri_title_persist_pid_reuse_script.XXXXXX")"
	reuse_test_dir_canonical="$(cd "$reuse_test_dir" && pwd -P)"
	reuse_identity_ready="$reuse_test_dir_canonical/.${reuse_script##*/}.identity_ready"
	reuse_identity_ready_created=0
	reuse_identity_ready_inode=""
	reuse_identity_ready_owner=""
	reuse_identity_ready_pending=""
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
	if [[ "${TSURI_TITLE_EXTERIOR_PID_REUSE_PREEXISTING_GATE:-0}" == "regular" ]]; then
		create_owned_fixture_file "$reuse_identity_ready" 'preexisting gate fixture'
	elif [[ "${TSURI_TITLE_EXTERIOR_PID_REUSE_PREEXISTING_GATE:-0}" == "symlink" ]]; then
		reuse_gate_target="$reuse_test_dir_canonical/preexisting_gate_target"
		create_owned_fixture_file "$reuse_gate_target" 'preexisting gate target'
		ln -s "$reuse_gate_target" "$reuse_identity_ready"
	fi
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
			for reuse_tmp in "$reuse_marker" "$reuse_pid_file" "$reuse_script"; do
				if [[ "$reuse_tmp" != "$reuse_identity_ready" && -e "$reuse_tmp" && ! -L "$reuse_tmp" ]]; then
					unlink "$reuse_tmp"
				fi
			 done
			for reuse_gate in "$reuse_identity_ready" "$reuse_identity_ready_pending"; do
				if [[ "$reuse_identity_ready_created" == "1" && -n "$reuse_gate" && -f "$reuse_gate" && ! -L "$reuse_gate" ]]; then
					current_gate_parent="$(cd "${reuse_gate%/*}" && pwd -P 2>/dev/null || true)"
					current_gate_inode="$(stat -f '%i' "$reuse_gate" 2>/dev/null || true)"
					current_gate_owner="$(stat -f '%Su' "$reuse_gate" 2>/dev/null || true)"
					if [[ "$current_gate_parent" == "$reuse_test_dir_canonical" && "$current_gate_inode" == "$reuse_identity_ready_inode" && "$current_gate_owner" == "$reuse_identity_ready_owner" && "$current_gate_owner" == "$(id -un)" ]]; then
						unlink "$reuse_gate"
					fi
				fi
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
	if [[ "$reuse_early_term" == "1" && ( -e "$reuse_identity_ready" || -L "$reuse_identity_ready" ) ]]; then
		echo "PID reuse identity gate was pre-existing; refusing to adopt or remove it" >&2
		exit 125
	fi
	# Hold signals during the only unsafe window: before the direct child has
	# a complete PID/start/command/pgid/ppid snapshot.
	trap '' HUP INT TERM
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
		reuse_identity_ready_pending="$(mktemp "$reuse_test_dir_canonical/.${reuse_script##*/}.identity_ready_pending.XXXXXX")"
		reuse_identity_ready_inode="$(stat -f '%i' "$reuse_identity_ready_pending")"
		reuse_identity_ready_owner="$(stat -f '%Su' "$reuse_identity_ready_pending")"
		reuse_identity_ready_created=1
		if ! ln "$reuse_identity_ready_pending" "$reuse_identity_ready" 2>/dev/null; then
			echo "PID reuse identity gate could not be published exclusively" >&2
			exit 125
		fi
		unlink "$reuse_identity_ready_pending"
		while kill -0 "$reuse_child_pid" 2>/dev/null; do sleep 0.05; done
		echo "PID reuse identity negative early TERM unexpectedly returned" >&2
		exit 1
	fi
	write_owned_fixture_file "$reuse_pid_file" "$reuse_child_pid"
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

if [[ "${1:-}" == "--identity-mismatch-negative" ]]; then
	identity_test_root="${TSURI_TITLE_EXTERIOR_IDENTITY_MISMATCH_TEST_DIR:-$(mktemp -d /private/tmp/tsuri_title_exterior_identity_mismatch.XXXXXX)}"
	validate_owned_fixture_root "$identity_test_root" || {
		echo "identity mismatch fixture root must be an owned physical /private/tmp/tsuri_* root: $identity_test_root" >&2
		exit 125
	}
	identity_recovery_root="$identity_test_root/recovery"
	mkdir "$identity_recovery_root"
	identity_child_log="$identity_recovery_root/child.log"
	identity_backup_marker="$identity_recovery_root/backup.marker"
	create_owned_fixture_file "$identity_child_log" 'child diagnostic retained'
	create_owned_fixture_file "$identity_backup_marker" 'recovery backup retained'
	identity_test_child_pid=""
	identity_test_child_start=""
	identity_test_child_command=""
	identity_test_child_group=""
	identity_test_child_parent=""
	cleanup_identity_mismatch_fixture() {
		local exit_status="$?" current_parent current_start current_command current_group
		trap - EXIT
		trap '' INT TERM
		set +e
		if [[ -n "$identity_test_child_pid" ]] && kill -0 "$identity_test_child_pid" 2>/dev/null; then
			current_parent="$(process_parent_id "$identity_test_child_pid")"
			current_start="$(process_start_identity "$identity_test_child_pid")"
			current_command="$(process_command_identity "$identity_test_child_pid")"
			current_group="$(process_group_id "$identity_test_child_pid")"
			if [[ "$current_start" == "$identity_test_child_start" && "$current_command" == "$identity_test_child_command" && "$current_group" == "$identity_test_child_group" && ("$current_parent" == "$identity_test_child_parent" || "$current_parent" == "1") ]]; then
				kill -KILL "$identity_test_child_pid" 2>/dev/null || true
				wait "$identity_test_child_pid" 2>/dev/null || true
			else
				echo "identity mismatch fixture cleanup refused an unverified child" >&2
				exit_status=125
			fi
		fi
		exit "$exit_status"
	}
	trap cleanup_identity_mismatch_fixture EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM
	managed_direct_root_fixture=1
	/bin/sleep 60 &
	managed_child_pid=$!
	identity_test_child_pid="$managed_child_pid"
	identity_test_child_start="$(process_start_identity "$managed_child_pid")"
	identity_test_child_command="$(process_command_identity "$managed_child_pid")"
	identity_test_child_group="$(process_group_id "$managed_child_pid")"
	identity_test_child_parent="$(process_parent_id "$managed_child_pid")"
	managed_child_log="$identity_child_log"
	collect_managed_descendants
	[[ "${#managed_snapshot_pids[@]}" == "1" && "${managed_snapshot_pids[0]}" == "$managed_child_pid" ]] || {
		echo "identity mismatch fixture could not snapshot direct child" >&2
		exit 125
	}
	identity_saved_start="${managed_snapshot_starts[0]}"
	managed_snapshot_starts[0]="forced-unverified-start-identity"
	export TSURI_TITLE_EXTERIOR_TEST_FORCE_IDENTITY_MISMATCH=1
	if terminate_managed_child; then
		echo "identity mismatch fixture unexpectedly reported cleanup success" >&2
		exit 1
	fi
	unset TSURI_TITLE_EXTERIOR_TEST_FORCE_IDENTITY_MISMATCH
	kill -0 "$identity_test_child_pid" 2>/dev/null || {
		echo "identity mismatch fixture did not preserve the live unverified process" >&2
		exit 1
	}
	[[ -s "$identity_child_log" && -s "$identity_backup_marker" ]] || {
		echo "identity mismatch fixture did not preserve recovery diagnostics" >&2
		exit 1
	}
	printf 'live identity mismatch refused kill\n' >"$identity_recovery_root/observed.marker"
	managed_snapshot_starts[0]="$identity_saved_start"
	kill -KILL "$managed_child_pid" 2>/dev/null || true
	wait "$managed_child_pid" 2>/dev/null || true
	identity_test_child_pid=""
	managed_child_log=""
	clear_managed_child_state || exit 125
	managed_direct_root_fixture=0
	trap - EXIT INT TERM
	echo "title_exterior_visual_qa_persist: identity mismatch tri-state refused cleanup (expected rc125)"
	exit 125
fi

cleanup_persist_qa() {
	local exit_status="$?"
	local restore_failed=0 process_cleanup_failed=0
	trap - EXIT
	trap '' HUP INT TERM
	set +e
	if ! terminate_managed_child; then
		exit_status=125
		process_cleanup_failed=1
	fi
	if [[ "$process_cleanup_failed" != "1" ]]; then
		if [[ -n "$boot_home" && -d "$boot_home" ]]; then
			rm -rf "$boot_home"
		fi
		if [[ -n "$boot_output" && -e "$boot_output" ]]; then
			unlink "$boot_output"
		fi
		if [[ -n "$boot_log" && -e "$boot_log" ]]; then
			unlink "$boot_log"
		fi
	else
		echo "persist cleanup failed; preserving boot capture artifacts for diagnosis" >&2
	fi
	if [[ "$process_cleanup_failed" != "1" && "$persist_committed" != "1" && "$persist_backup_ready" == "1" && -n "$persist_backup_root" && -d "$persist_backup_root" ]]; then
	    if ! restore_persist_evidence; then
	      exit_status=125
	      restore_failed=1
	      echo "persist evidence restore failed; preserving recovery backup root: $persist_backup_root" >&2
	    fi
	fi
	if [[ "$process_cleanup_failed" != "1" && "$restore_failed" != "1" && -n "$persist_backup_root" && -d "$persist_backup_root" ]]; then
		find "$persist_backup_root" -depth -delete
	elif [[ "$process_cleanup_failed" == "1" && -n "$persist_backup_root" && -d "$persist_backup_root" ]]; then
		echo "persist cleanup failed; preserving recovery backup root: $persist_backup_root" >&2
	fi
	if ! cleanup_restore_barrier_marker; then
		exit_status=125
	fi
	release_title_exterior_evidence_lock
	trap - HUP INT TERM
	exit "$exit_status"
}
trap cleanup_persist_qa EXIT
persist_signal() {
	local signal_name="$1"
	case "$signal_name" in
		HUP) managed_signal_pending=129 ;;
		INT) managed_signal_pending=130 ;;
		TERM) managed_signal_pending=143 ;;
		*) managed_signal_pending=125 ;;
	esac
	if [[ "$managed_test_force_signal_failure" == "1" ]]; then
		# Selector-only fault injection: preserve the pending signal and let the
		# real run_managed owner classify the deliberately invalid identity.
		managed_cleanup_failure=1
		managed_keep_state=1
		return 0
	fi
	if [[ "$managed_wait_in_progress" == "1" ]]; then
		if [[ -n "$managed_child_pid" ]] && ! signal_verified_outer_runner_once TERM; then
			echo "persist signal refused TERM for an unverified runner identity" >&2
			managed_signal_pending=125
			managed_keep_state=1
			managed_cleanup_failure=1
		fi
		return 0
	fi
	if [[ "$managed_spawn_in_progress" == "1" || "$managed_clear_in_progress" == "1" ]]; then
		return 0
	fi
	exit "$managed_signal_pending"
}
trap 'persist_signal HUP' HUP
trap 'persist_signal INT' INT
trap 'persist_signal TERM' TERM

# Contract-only persist cleanup negative: a lease holder may occupy snapshot
# index 0, but it must never authorize a signal to a mismatched runner PID.
if [[ "${1:-}" == "--runner-lease-index0-negative" ]]; then
	runner_lease_focus_root="$(mktemp -d /private/tmp/tsuri_title_persist_runner_lease_index0.XXXXXX)"
	runner_lease_focus_path="$runner_lease_focus_root/owner.lease"
	runner_lease_focus_runner=""
	runner_lease_focus_holder=""
	cleanup_runner_lease_index0_focus() {
		local status="$?"
		trap - EXIT HUP INT TERM
		if [[ -n "$runner_lease_focus_runner" ]] && managed_runner_live "$runner_lease_focus_runner" && [[ -n "${runner_lease_focus_runner_start:-}" ]] && [[ "$(process_start_identity "$runner_lease_focus_runner")" == "$runner_lease_focus_runner_start" ]]; then
			kill -KILL "$runner_lease_focus_runner" 2>/dev/null || true
			wait "$runner_lease_focus_runner" 2>/dev/null || true
		fi
		if [[ -n "$runner_lease_focus_holder" ]] && kill -0 "$runner_lease_focus_holder" 2>/dev/null && [[ "$(process_start_identity "$runner_lease_focus_holder")" == "${runner_lease_focus_holder_start:-}" ]]; then
			kill -KILL "$runner_lease_focus_holder" 2>/dev/null || true
			wait "$runner_lease_focus_holder" 2>/dev/null || true
		fi
		exec 9<&- 2>/dev/null || true
		[[ -d "$runner_lease_focus_root" && ! -L "$runner_lease_focus_root" ]] && find "$runner_lease_focus_root" -depth -delete
		exit "$status"
	}
	trap cleanup_runner_lease_index0_focus EXIT HUP INT TERM
	create_managed_lease "$runner_lease_focus_path" || exit 125
	managed_lease_path="$runner_lease_focus_path"
	exec 9<"$managed_lease_path"
	/bin/sleep 60 &
	runner_lease_focus_holder=$!
	runner_lease_focus_holder_start="$(process_start_identity "$runner_lease_focus_holder")"
	/bin/sleep 60 &
	runner_lease_focus_runner=$!
	runner_lease_focus_runner_start="$(process_start_identity "$runner_lease_focus_runner")"
	managed_child_pid="$runner_lease_focus_runner"
	managed_child_start="$runner_lease_focus_runner_start"
	managed_child_parent="$(process_parent_id "$runner_lease_focus_runner")"
	managed_child_group="$(process_group_id "$runner_lease_focus_runner")"
	managed_child_command="$(process_command_identity "$runner_lease_focus_runner")"
	managed_lease_holder_pids="$(scan_managed_lease_holders)"
	collect_managed_lease_processes || exit 125
	[[ "${managed_snapshot_pids[0]:-}" == "$runner_lease_focus_holder" ]] || {
		echo "runner lease index-0 fixture did not place the lease holder first" >&2
		exit 125
	}
	managed_child_start="forced-runner-start-reuse"
	set +e
	terminate_managed_child
	runner_lease_cleanup_status=$?
	set -e
	[[ "$runner_lease_cleanup_status" == "1" ]] || {
		echo "runner identity mismatch unexpectedly permitted cleanup: $runner_lease_cleanup_status" >&2
		exit 125
	}
	managed_runner_live "$runner_lease_focus_runner" || {
		echo "runner identity mismatch killed or reaped the runner" >&2
		exit 125
	}
	kill -0 "$runner_lease_focus_holder" 2>/dev/null || {
		echo "runner identity mismatch signaled the lease holder" >&2
		exit 125
	}
	echo "title_exterior_visual_qa_persist: lease index-0 runner identity refused signal pass rc=1"
	exit 0
fi

# Contract-only direct-runner identity contract. Start/group/parent mismatches
# remain fail-closed; command is mutable diagnostic data across exec and must
# not trigger TERM/KILL while the saved ownership tuple remains live.
if [[ "${TSURI_PERSIST_CONTRACT_MODE:-}" == "runner_identity_contract" ]]; then
	managed_runner_identity_test_pid=""
	cleanup_runner_identity_test() {
		local status="$?"
		trap - EXIT HUP INT TERM
		if [[ -n "$managed_runner_identity_test_pid" ]] && kill -0 "$managed_runner_identity_test_pid" 2>/dev/null; then
			kill -KILL "$managed_runner_identity_test_pid" 2>/dev/null || true
			wait "$managed_runner_identity_test_pid" 2>/dev/null || true
		fi
		exit "$status"
	}
	trap cleanup_runner_identity_test EXIT HUP INT TERM
	/bin/sleep 60 &
	managed_runner_identity_test_pid=$!
	managed_child_pid="$managed_runner_identity_test_pid"
	managed_child_start="$(process_start_identity "$managed_child_pid")"
	managed_child_parent="$(process_parent_id "$managed_child_pid")"
	managed_child_group="$(process_group_id "$managed_child_pid")"
	managed_child_command="$(process_command_identity "$managed_child_pid")"
	[[ -n "$managed_child_start" && -n "$managed_child_parent" && -n "$managed_child_group" && -n "$managed_child_command" ]] || exit 125
	saved_runner_start="$managed_child_start"
	saved_runner_parent="$managed_child_parent"
	saved_runner_group="$managed_child_group"
	saved_runner_command="$managed_child_command"
	managed_child_start="runner-start-mismatch"
	managed_runner_identity_matches "$managed_child_pid" && { echo "runner start mismatch was accepted" >&2; exit 1; }
	managed_child_start="$saved_runner_start"
	managed_child_parent="runner-parent-mismatch"
	managed_runner_identity_matches "$managed_child_pid" && { echo "runner parent mismatch was accepted" >&2; exit 1; }
	managed_child_parent="$saved_runner_parent"
	managed_child_group="runner-group-mismatch"
	managed_runner_identity_matches "$managed_child_pid" && { echo "runner group mismatch was accepted" >&2; exit 1; }
	managed_child_group="$saved_runner_group"
	managed_child_command="runner-command-transition"
	managed_runner_identity_matches "$managed_child_pid" || { echo "runner command transition was rejected" >&2; exit 1; }
	managed_runner_live "$managed_child_pid" || { echo "runner command transition lost live child" >&2; exit 1; }
	echo "title_exterior_visual_qa_persist: runner command transition accepted; TERM/KILL deferred until identity restore"
	managed_child_command="$saved_runner_command"
	managed_runner_identity_matches "$managed_child_pid" || { echo "saved runner identity was rejected" >&2; exit 1; }
	echo "title_exterior_visual_qa_persist: runner identity mismatch refused TERM/KILL pass"
	exit 0
fi

# Contract-only path: exercise the real persist cleanup trap when a live child
# has an unverifiable identity.  The recovery artifacts are supplied by the
# fixture so the production cleanup must retain them and release only its own
# lock; it must not silently restore or delete canonical evidence.
if [[ "${TSURI_PERSIST_CONTRACT_MODE:-}" == "identity_mismatch_cleanup" ]]; then
	identity_cleanup_root="${TSURI_PERSIST_CONTRACT_ROOT:?}"
	[[ -d "$identity_cleanup_root" && ! -L "$identity_cleanup_root" ]] || exit 125
	identity_cleanup_root="$(cd "$identity_cleanup_root" && pwd -P)"
	case "$identity_cleanup_root" in /private/tmp/tsuri_title_*) ;; *) echo "identity cleanup root is outside private tmp" >&2; exit 125;; esac
	[[ "$(stat -f '%Su' "$identity_cleanup_root")" == "$(id -un)" ]] || exit 125
	identity_cleanup_home="$identity_cleanup_root/boot_home"
	boot_output="$identity_cleanup_root/boot_output"
	boot_log="$identity_cleanup_root/boot_log"
	persist_backup_root="$identity_cleanup_root/backup"
	managed_child_log="$identity_cleanup_root/child.log"
	identity_cleanup_pid_file="$identity_cleanup_root/child.pid"
if ! python3 - "$identity_cleanup_root" <<'PY'
import os
import sys
from pathlib import Path
root = Path(sys.argv[1])
for dirname in ("boot_home", "backup"):
    path = root / dirname
    if path.exists() or path.is_symlink():
        raise SystemExit(f"identity cleanup fixture path already exists: {path}")
    path.mkdir(mode=0o700)
for name, data in (("boot_output", b"boot output retained\n"), ("boot_log", b"boot log retained\n"), ("child.log", b"child diagnostic retained\n"), ("backup/marker", b"backup retained\n")):
    path = root / name
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    fd = os.open(path, flags, 0o600)
    with os.fdopen(fd, "wb") as stream:
        stream.write(data)
PY
	then
		echo "identity cleanup recovery root contains a pre-existing or unsafe entry" >&2
		# Setup failed before production owned the paths. Do not let the EXIT
		# cleanup interpret a pre-existing entry as a disposable artifact.
		boot_home=""
		boot_output=""
		boot_log=""
		persist_backup_root=""
		managed_child_log=""
		exit 125
	fi
	identity_cleanup_home="$identity_cleanup_root/boot_home"
	boot_home="$identity_cleanup_home"
	persist_backup_ready=1
	acquire_title_exterior_evidence_lock
	export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_HELD=1
	export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_PID"
	export TSURI_TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN="$TITLE_EXTERIOR_EVIDENCE_LOCK_OWNER_TOKEN"
	managed_direct_root_fixture=1
	/bin/sleep 60 &
	managed_child_pid=$!
	python3 - "$identity_cleanup_pid_file" "$managed_child_pid" <<'PY'
import os, sys
path, pid = sys.argv[1:]
flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL
if hasattr(os, "O_NOFOLLOW"):
    flags |= os.O_NOFOLLOW
fd = os.open(path, flags, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as stream:
    stream.write(pid + "\n")
PY
	collect_managed_descendants
	[[ "${#managed_snapshot_pids[@]}" -ge 1 ]] || exit 125
	managed_snapshot_starts[0]='forced-unverified-start-identity'
	export TSURI_TITLE_EXTERIOR_TEST_FORCE_IDENTITY_MISMATCH=1
	exit 1
fi

fixture_lock_root="${TSURI_TITLE_EXTERIOR_ISOLATED_FIXTURE_ROOT:-$ROOT}"
if [[ "$TITLE_EXTERIOR_EVIDENCE_LOCK_DIR" != "/private/tmp/tsuri_title_exterior_evidence_publish.lock" ]] && ! title_exterior_is_owned_fixture_worktree "$ROOT" "$fixture_lock_root"; then
	echo "canonical repository persist cannot override the production evidence lock path" >&2
	exit 125
fi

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
snapshot_title_exterior_evidence_lock || {
	echo "persist could not snapshot evidence lock identity" >&2
	exit 125
}
assert_inherited_publish_lock() {
	lock_matches_snapshot || {
		echo "persist publish refused: evidence lock owner/token/inode is no longer valid" >&2
		return 1
	}
}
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
assert_inherited_publish_lock
run_managed "$ROOT/tools/title_exterior_boot_publish.sh" \
  "$boot_output" "$ROOT/docs/qa/evidence/title/2026-07-27_u04_boot_splash_runtime.png"
assert_inherited_publish_lock
run_managed python3 "$ROOT/tools/build_title_exterior_product_evidence.py" "$ROOT/docs/qa/evidence/title"
persist_committed=1
