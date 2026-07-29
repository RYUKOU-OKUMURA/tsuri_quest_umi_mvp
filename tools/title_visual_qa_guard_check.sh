#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUNNER="$ROOT/tools/title_visual_qa.sh"
COMMAND_RUNNER="$ROOT/tools/export_command_runner.py"
PRIVATE_TMP="/private/tmp"
RUN_PREFIX="${TSURI_TITLE_GUARD_RUN_PREFIX:-tsuri_title_guard}"
COMMAND_TIMEOUT_SECONDS="${TSURI_TITLE_GUARD_COMMAND_TIMEOUT_SECONDS:-60}"
TERM_GRACE_SECONDS="${TSURI_TITLE_GUARD_TERM_GRACE_SECONDS:-1}"
REAP_MARGIN_SECONDS="${TSURI_TITLE_GUARD_REAP_MARGIN_SECONDS:-1}"
TEST_MODE="${TSURI_TITLE_GUARD_TEST_MODE:-}"
TEST_HOOK_DIR="${TSURI_TITLE_GUARD_TEST_HOOK_DIR:-}"
TEST_BARRIER_KIND="${TSURI_TITLE_GUARD_TEST_BARRIER_KIND:-none}"
TEST_IDENTITY_NEGATIVE_FIELD="${TSURI_TITLE_GUARD_TEST_IDENTITY_NEGATIVE_FIELD:-}"
TEST_LIVENESS_NEGATIVE="${TSURI_TITLE_GUARD_TEST_LIVENESS_NEGATIVE:-}"
TEST_FORCE_DESCENDANT_NONCONVERGENCE="${TSURI_TITLE_GUARD_TEST_FORCE_DESCENDANT_NONCONVERGENCE:-0}"
TEST_FORCE_DESCENDANT_NONCONVERGENCE_USED=0
TEST_BARRIER_WAIT_ATTEMPTS=1500
TEST_WAIT_BARRIER_DONE=0

if [[ "$RUN_PREFIX" != tsuri_title_* || "$RUN_PREFIX" == *[!A-Za-z0-9_-]* ]]; then
  echo "TSURI_TITLE_GUARD_RUN_PREFIXはtsuri_title_で始まる英数字・_・-だけを受け付けます。" >&2
  exit 2
fi
python3 "$COMMAND_RUNNER" validate \
  "command_timeout=$COMMAND_TIMEOUT_SECONDS" \
  "term_grace=$TERM_GRACE_SECONDS" \
  "reap_margin=$REAP_MARGIN_SECONDS"
REAP_WAIT_ATTEMPTS="$(python3 - "$TERM_GRACE_SECONDS" "$REAP_MARGIN_SECONDS" <<'PY'
import math
import sys

seconds = float(sys.argv[1]) + float(sys.argv[2])
print(max(1, math.ceil(seconds / 0.02)))
PY
)"
WAIT_REFRESH_ATTEMPTS="$(python3 - "$COMMAND_TIMEOUT_SECONDS" "$TERM_GRACE_SECONDS" "$REAP_MARGIN_SECONDS" <<'PY'
import math
import sys

seconds = float(sys.argv[1]) + float(sys.argv[2]) + float(sys.argv[3]) + 1.0
print(max(1, math.ceil(seconds / 0.02)))
PY
)"
if [[ ! -d "$PRIVATE_TMP" || -L "$PRIVATE_TMP" ]]; then
  echo "/private/tmpが安全なdirectoryではありません。" >&2
  exit 2
fi

RUN_ROOT=""
RUN_ROOT_ID=""
OWNER_LEASE_PATH=""
OWNER_LEASE_ID=""
OWNER_CONTROL_LEASE_PATH=""
OWNER_CONTROL_LEASE_ID=""
SYMLINK_PATH=""
SYMLINK_PATH_ID=""
SYMLINK_BOOTSTRAP_ID=""
SYMLINK_PATH_TARGET=""
ACTIVE_RUNNER_PID=""
ACTIVE_RUNNER_START_IDENTITY=""
ACTIVE_RUNNER_COMMAND=""
ACTIVE_RUNNER_PARENT_PID=""
ACTIVE_RUNNER_PROCESS_GROUP=""
ACTIVE_RUNNER_DESCENDANT_PIDS=()
ACTIVE_RUNNER_DESCENDANT_START_IDENTITIES=()
ACTIVE_RUNNER_DESCENDANT_COMMANDS=()
ACTIVE_RUNNER_DESCENDANT_PARENT_PIDS=()
ACTIVE_RUNNER_DESCENDANT_PROCESS_GROUPS=()
ACTIVE_RUNNER_DESCENDANT_LEASE_DERIVED=()
RUNNER_SPAWN_IN_PROGRESS=0
RUNNER_WAIT_IN_PROGRESS=0
RUNNER_WAIT_COMPLETED=0
RUNNER_WAIT_COMPLETED_STATUS=0
PENDING_GUARD_SIGNAL=""
PENDING_GUARD_EXIT_CODE=""
GUARD_INITIALIZATION_IN_PROGRESS=1
RUNNER_CLEANUP_FAILED=0
TEST_HOOK_DIR_ID=""
TEST_HOOK_PARENT_ID=""
TEST_HOOK_PARENT_NAME=""
TEST_HOOK_NAME=""
TEST_HOOK_VALIDATED=0
TEST_BARRIER_READY_ID=""
TEST_BARRIER_RELEASE_ID=""
TEST_SIGNAL_MARKER_ID=""
TEST_IDENTITY_NEGATIVE_MARKER_ID=""
TEST_IDENTITY_NEGATIVE_DONE=0
TEST_IDENTITY_BARRIER_DONE=0

path_identity() {
  local target="$1"
  if [[ "$(uname -s)" == "Darwin" ]]; then
    stat -f '%d:%i' "$target"
  else
    stat -c '%d:%i' "$target"
  fi
}

path_lstat_identity() {
  python3 - "$1" <<'PY'
import os
import sys

entry_stat = os.lstat(sys.argv[1])
print(f"{entry_stat.st_dev}:{entry_stat.st_ino}")
PY
}

remove_owned_symlink() {
  local target="$1"
  local expected_target="${2:-}"
  if [[ ! -e "$target" && ! -L "$target" ]]; then
    return 0
  fi
  if [[ -d "$target" && ! -L "$target" ]]; then
    if [[ -n "$SYMLINK_BOOTSTRAP_ID" && "$(path_identity "$target")" == "$SYMLINK_BOOTSTRAP_ID" ]]; then
      rmdir -- "$target"
      return 0
    fi
    echo "所有していないsymlink bootstrap cleanup対象を拒否しました: $target" >&2
    return 125
  fi
  if [[ ! -L "$target" || -z "$SYMLINK_PATH_ID" || -z "$expected_target" ]]; then
    echo "所有していないsymlink cleanup対象を拒否しました: $target" >&2
    return 125
  fi
  local parent
  parent="$(dirname "$target")"
  if [[ "$parent" != "$PRIVATE_TMP" ]]; then
    echo "symlink cleanup対象の実parentが/private/tmpではありません: $target" >&2
    return 125
  fi
  python3 - "$PRIVATE_TMP" "$(basename "$target")" "$expected_target" "$SYMLINK_PATH_ID" <<'PY'
import os
import stat
import sys

parent_path, entry_name, expected_target, expected_identity = sys.argv[1:]
expected_dev, expected_ino = (int(part) for part in expected_identity.split(":", 1))
directory_flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
parent_fd = os.open(parent_path, directory_flags)
try:
    entry_stat = os.stat(entry_name, dir_fd=parent_fd, follow_symlinks=False)
    if not stat.S_ISLNK(entry_stat.st_mode) or entry_stat.st_uid != os.getuid():
        raise RuntimeError("symlink owner/type mismatch")
    if (entry_stat.st_dev, entry_stat.st_ino) != (expected_dev, expected_ino):
        raise RuntimeError("symlink identity changed")
    if os.readlink(entry_name, dir_fd=parent_fd) != expected_target:
        raise RuntimeError("symlink target changed")
    latest_stat = os.stat(entry_name, dir_fd=parent_fd, follow_symlinks=False)
    if (latest_stat.st_dev, latest_stat.st_ino) != (expected_dev, expected_ino):
        raise RuntimeError("symlink path changed before unlink")
    os.unlink(entry_name, dir_fd=parent_fd)
except (FileNotFoundError, NotADirectoryError, OSError, RuntimeError) as error:
    print(f"symlink cleanupを安全側で中止しました: {error}", file=sys.stderr)
    raise SystemExit(125)
finally:
    os.close(parent_fd)
PY
}

remove_owned_root() {
  local target="$1"
  local expected_identity="$2"
  if [[ ! -e "$target" && ! -L "$target" ]]; then
    return 0
  fi
  if [[ -L "$target" ]]; then
    echo "run root差し替えを検出したためリンク先を辿らずcleanupを拒否しました: $target" >&2
    return 125
  fi
  if [[ ! -d "$target" ]]; then
    echo "所有していないrun rootのcleanup対象を拒否しました: $target" >&2
    return 125
  fi
  local parent actual_identity
  parent="$(dirname "$target")"
  if [[ "$parent" != "$PRIVATE_TMP" ]]; then
    echo "run rootの実parentが/private/tmpではありません: $target" >&2
    return 125
  fi
  actual_identity="$(path_identity "$target")"
  if [[ "$actual_identity" != "$expected_identity" ]]; then
    echo "run rootのinode差し替えを検出したためcleanupを拒否しました: $target" >&2
    return 125
  fi
  python3 - "$PRIVATE_TMP" "$(basename "$target")" "$expected_identity" <<'PY'
import os
import stat
import sys

parent_path, entry_name, expected_identity = sys.argv[1:]
expected_dev, expected_ino = (int(part) for part in expected_identity.split(":", 1))
directory_flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)

def identity_from_stat(stat_result):
    return stat_result.st_dev, stat_result.st_ino

def remove_contents(directory_fd):
    for child_name in os.listdir(directory_fd):
        child_stat = os.stat(child_name, dir_fd=directory_fd, follow_symlinks=False)
        if stat.S_ISDIR(child_stat.st_mode):
            child_fd = os.open(child_name, directory_flags, dir_fd=directory_fd)
            try:
                if identity_from_stat(os.fstat(child_fd)) != identity_from_stat(child_stat):
                    raise RuntimeError(f"directory identity changed: {child_name}")
                remove_contents(child_fd)
            finally:
                os.close(child_fd)
            latest_stat = os.stat(child_name, dir_fd=directory_fd, follow_symlinks=False)
            if identity_from_stat(latest_stat) != identity_from_stat(child_stat):
                raise RuntimeError(f"directory path changed: {child_name}")
            os.rmdir(child_name, dir_fd=directory_fd)
        else:
            os.unlink(child_name, dir_fd=directory_fd)

parent_fd = os.open(parent_path, directory_flags)
try:
    target_fd = os.open(entry_name, directory_flags, dir_fd=parent_fd)
    try:
        target_stat = os.fstat(target_fd)
        if (target_stat.st_dev, target_stat.st_ino) != (expected_dev, expected_ino):
            raise RuntimeError("run root identity changed before fd cleanup")
        remove_contents(target_fd)
    finally:
        os.close(target_fd)
    latest_target_stat = os.stat(entry_name, dir_fd=parent_fd, follow_symlinks=False)
    if (latest_target_stat.st_dev, latest_target_stat.st_ino) != (expected_dev, expected_ino):
        raise RuntimeError("run root path changed before rmdir")
    os.rmdir(entry_name, dir_fd=parent_fd)
except (FileNotFoundError, NotADirectoryError, OSError, RuntimeError) as error:
    print(f"run root fd cleanupを安全側で中止しました: {error}", file=sys.stderr)
    raise SystemExit(125)
finally:
    os.close(parent_fd)
PY
}

terminate_active_runner() {
  local process_id="${1:-}"
  local forced_kill=0
  local wait_status=0
  if [[ -z "$process_id" ]]; then
    if ! terminate_active_runner_descendants; then
      RUNNER_CLEANUP_FAILED=1
      return 125
    fi
    return 0
  fi
  if [[ "$process_id" != "$ACTIVE_RUNNER_PID" ]]; then
    echo "active runnerのPID照合に失敗したためsignalを拒否しました: $process_id" >&2
    RUNNER_CLEANUP_FAILED=1
    return 125
  fi
  if [[ "$RUNNER_WAIT_COMPLETED" == "1" && "$process_id" == "$ACTIVE_RUNNER_PID" ]]; then
    wait_status="$RUNNER_WAIT_COMPLETED_STATUS"
    if kill -0 "$process_id" 2>/dev/null; then
      if ! active_runner_matches "$process_id"; then
        echo "wait完了記録後にactive runnerのidentityが変化したため再waitを拒否しました: $process_id" >&2
        RUNNER_CLEANUP_FAILED=1
        return 125
      fi
      # waitがsignalで中断されただけなら、completedを信用せず、所有者であるこのguardが一度だけ回収する。
      RUNNER_WAIT_COMPLETED=0
    else
      if ! terminate_active_runner_descendants; then
        RUNNER_CLEANUP_FAILED=1
        return 125
      fi
      clear_active_runner
      case "$wait_status" in
        0|124|129|130|143) return 0 ;;
        *)
          RUNNER_CLEANUP_FAILED=1
          return 125
          ;;
      esac
    fi
  fi
  if kill -0 "$process_id" 2>/dev/null; then
    local runner_liveness
    runner_liveness="$(process_liveness_state "$process_id")"
    if [[ "$runner_liveness" == "unknown" ]]; then
      echo "active runnerのlivenessがunknownのためsignalを拒否しました: $process_id" >&2
      RUNNER_CLEANUP_FAILED=1
      return 125
    fi
    if ! active_runner_matches "$process_id"; then
      echo "active runnerのstart identity/command/PPID/PGID照合に失敗したためsignalを拒否しました: $process_id" >&2
      RUNNER_CLEANUP_FAILED=1
      return 125
    fi
    if ! discover_all_active_runner_descendants; then
      RUNNER_CLEANUP_FAILED=1
      return 125
    fi
    kill -TERM "$process_id" 2>/dev/null || true
    local attempt=0
    local identity_changed=0
    local process_gone=0
    while (( attempt < REAP_WAIT_ATTEMPTS )); do
      if ! kill -0 "$process_id" 2>/dev/null; then
        process_gone=1
        break
      fi
      local process_liveness
      process_liveness="$(process_liveness_state "$process_id")"
      case "$process_liveness" in
        gone|zombie)
          process_gone=1
          break
          ;;
        unknown)
          echo "active runnerのlivenessがunknownのため追加signalを拒否しました: $process_id" >&2
          RUNNER_CLEANUP_FAILED=1
          return 125
          ;;
      esac
      if ! active_runner_matches "$process_id"; then
        process_liveness="$(process_liveness_state "$process_id")"
        if [[ "$process_liveness" == "gone" || "$process_liveness" == "zombie" ]]; then
          process_gone=1
          break
        fi
        if [[ "$process_liveness" == "unknown" ]]; then
          echo "active runnerのcleanup中にlivenessがunknownになったため追加signalを拒否しました: $process_id" >&2
          RUNNER_CLEANUP_FAILED=1
          return 125
        fi
        if [[ "$(process_state "$process_id" 2>/dev/null || true)" == Z* ]]; then
          echo "active runnerはTERM後にzombie化したため追加signalを拒否しました: $process_id" >&2
          identity_changed=1
          break
        fi
        echo "active runnerのcleanup中にidentityが変化したため追加signalを拒否しました: pid=$process_id start=$(process_start_identity "$process_id" 2>/dev/null || true) command=$(process_command "$process_id" 2>/dev/null || true) ppid=$(process_parent_pid "$process_id" 2>/dev/null || true) pgid=$(process_group_id "$process_id" 2>/dev/null || true) state=$(process_state "$process_id" 2>/dev/null || true)" >&2
        RUNNER_CLEANUP_FAILED=1
        return 125
      fi
      sleep 0.02
      ((attempt += 1))
    done
    if [[ "$identity_changed" == "0" && "$process_gone" == "0" ]] && kill -0 "$process_id" 2>/dev/null; then
      if ! active_runner_matches "$process_id"; then
        echo "active runnerのKILL前identity照合に失敗したためsignalを拒否しました: $process_id" >&2
        RUNNER_CLEANUP_FAILED=1
        return 125
      fi
      echo "active runnerが設定grace+reap margin内に終了しなかったためKILL後もcleanup失敗扱いにします: $process_id" >&2
      kill -KILL "$process_id" 2>/dev/null || true
      forced_kill=1
    fi
  fi
  if wait "$process_id" 2>/dev/null; then
    wait_status=0
  else
    wait_status=$?
  fi
  if ! terminate_active_runner_descendants; then
    RUNNER_CLEANUP_FAILED=1
    echo "active runner配下のregistered descendant cleanupが未完了です。" >&2
    return 125
  fi
  clear_active_runner
  case "$wait_status" in
    0|124|129|130|143)
      if [[ "$forced_kill" == "1" ]]; then
        RUNNER_CLEANUP_FAILED=1
        echo "active runnerがKILL後もcleanup完了扱いになりませんでした: wait_status=$wait_status" >&2
        return 125
      fi
      ;;
    *)
      RUNNER_CLEANUP_FAILED=1
      echo "active runnerのwait statusがcleanup契約外です: wait_status=$wait_status" >&2
      return 125
      ;;
  esac
}

clear_active_runner() {
  ACTIVE_RUNNER_PID=""
  ACTIVE_RUNNER_START_IDENTITY=""
  ACTIVE_RUNNER_COMMAND=""
  ACTIVE_RUNNER_PARENT_PID=""
  ACTIVE_RUNNER_PROCESS_GROUP=""
}

clear_active_runner_descendants() {
  ACTIVE_RUNNER_DESCENDANT_PIDS=()
  ACTIVE_RUNNER_DESCENDANT_START_IDENTITIES=()
  ACTIVE_RUNNER_DESCENDANT_COMMANDS=()
  ACTIVE_RUNNER_DESCENDANT_PARENT_PIDS=()
  ACTIVE_RUNNER_DESCENDANT_PROCESS_GROUPS=()
  ACTIVE_RUNNER_DESCENDANT_LEASE_DERIVED=()
}

active_runner_descendant_index() {
  local process_id="$1"
  local index
  for index in "${!ACTIVE_RUNNER_DESCENDANT_PIDS[@]}"; do
    if [[ "${ACTIVE_RUNNER_DESCENDANT_PIDS[$index]}" == "$process_id" ]]; then
      printf '%s\n' "$index"
      return 0
    fi
  done
  return 1
}

active_runner_descendant_refresh_command() {
  local index="$1"
  local process_id="${ACTIVE_RUNNER_DESCENDANT_PIDS[$index]:-}"
  local expected_start="${ACTIVE_RUNNER_DESCENDANT_START_IDENTITIES[$index]:-}"
  local expected_group="${ACTIVE_RUNNER_DESCENDANT_PROCESS_GROUPS[$index]:-}"
  local current_start current_group current_command settled_start settled_group settled_command
  if [[ ! "$index" =~ ^[0-9]+$ || -z "$process_id" || -z "$expected_start" || -z "$expected_group" ]]; then
    return 1
  fi
  current_start="$(process_start_identity "$process_id" 2>/dev/null || true)"
  current_group="$(process_group_id "$process_id" 2>/dev/null || true)"
  current_command="$(process_command "$process_id" 2>/dev/null || true)"
  if [[ -z "$current_start" || "$current_start" != "$expected_start" || -z "$current_group" || "$current_group" != "$expected_group" || -z "$current_command" ]]; then
    return 1
  fi
  if [[ "$current_command" == "${ACTIVE_RUNNER_DESCENDANT_COMMANDS[$index]:-}" ]]; then
    return 0
  fi
  # env/bash/Godotのexec遷移はPID・起動時刻・PGIDが不変なら同一所有processとして確定する。
  sleep 0.02
  settled_start="$(process_start_identity "$process_id" 2>/dev/null || true)"
  settled_group="$(process_group_id "$process_id" 2>/dev/null || true)"
  settled_command="$(process_command "$process_id" 2>/dev/null || true)"
  if [[ -z "$settled_start" || "$settled_start" != "$expected_start" || -z "$settled_group" || "$settled_group" != "$expected_group" || -z "$settled_command" ]]; then
    return 1
  fi
  ACTIVE_RUNNER_DESCENDANT_COMMANDS[$index]="$settled_command"
  return 0
}

active_runner_descendant_matches() {
  local index="$1"
  local process_id="${ACTIVE_RUNNER_DESCENDANT_PIDS[$index]:-}"
  local current_parent current_state
  if [[ ! "$index" =~ ^[0-9]+$ || -z "$process_id" ]]; then
    return 1
  fi
  if [[ "$(process_start_identity "$process_id" 2>/dev/null || true)" != "${ACTIVE_RUNNER_DESCENDANT_START_IDENTITIES[$index]:-}" ]]; then
    return 1
  fi
  current_state="$(process_state "$process_id" 2>/dev/null || true)"
  if [[ -z "$current_state" ]]; then
    return 125
  fi
  if [[ "$current_state" != Z* ]]; then
    if ! active_runner_descendant_refresh_command "$index"; then
      return 1
    fi
  fi
  current_parent="$(process_parent_pid "$process_id" 2>/dev/null || true)"
  if [[ "$current_parent" != "${ACTIVE_RUNNER_DESCENDANT_PARENT_PIDS[$index]:-}" ]]; then
    if [[ "$current_parent" != "1" ]]; then
      return 1
    fi
    local parent_live_status=0
    active_runner_descendant_parent_live "${ACTIVE_RUNNER_DESCENDANT_PARENT_PIDS[$index]}" || parent_live_status=$?
    if [[ "$parent_live_status" -eq 0 ]]; then
      return 1
    fi
    if [[ "$parent_live_status" -eq 125 ]]; then
      return 125
    fi
  fi
  if [[ "$(process_group_id "$process_id" 2>/dev/null || true)" != "${ACTIVE_RUNNER_DESCENDANT_PROCESS_GROUPS[$index]:-}" ]]; then
    return 1
  fi
  return 0
}

active_runner_descendant_parent_live() {
  local parent_pid="$1"
  local index
  local parent_state
  if ! kill -0 "$parent_pid" 2>/dev/null; then
    return 1
  fi
  parent_state="$(process_state "$parent_pid" 2>/dev/null || true)"
  if [[ -z "$parent_state" ]]; then
    return 125
  fi
  if [[ "$parent_state" == Z* ]]; then
    return 1
  fi
  if [[ "$parent_pid" == "$ACTIVE_RUNNER_PID" ]]; then
    if ! active_runner_matches "$parent_pid"; then
      return 125
    fi
    return 0
  fi
  for index in "${!ACTIVE_RUNNER_DESCENDANT_PIDS[@]}"; do
    if [[ "${ACTIVE_RUNNER_DESCENDANT_PIDS[$index]}" == "$parent_pid" ]]; then
      if ! active_runner_descendant_matches "$index"; then
        return 125
      fi
      return 0
    fi
  done
  return 125
}

record_active_runner_descendant() {
  local process_id="$1"
  local expected_parent="$2"
  local lease_derived="${3:-0}"
  local start_identity command parent_pid process_group process_state_value existing_index identity_attempt
  local settled_start settled_command settled_parent settled_group
  if [[ -z "$process_id" || -z "$expected_parent" ]]; then
    return 1
  fi
  start_identity=""
  command=""
  parent_pid=""
  process_group=""
  process_state_value=""
  for (( identity_attempt = 0; identity_attempt < 6; identity_attempt += 1 )); do
    if ! kill -0 "$process_id" 2>/dev/null; then
      return 0
    fi
    process_state_value="$(process_state "$process_id" 2>/dev/null || true)"
    if [[ "$process_state_value" == Z* ]]; then
      return 0
    fi
    start_identity="$(process_start_identity "$process_id" 2>/dev/null || true)"
    command="$(process_command "$process_id" 2>/dev/null || true)"
    parent_pid="$(process_parent_pid "$process_id" 2>/dev/null || true)"
    process_group="$(process_group_id "$process_id" 2>/dev/null || true)"
    if [[ -n "$start_identity" && -n "$command" && -n "$parent_pid" && -n "$process_group" ]]; then
      break
    fi
    sleep 0.01
  done
  if [[ -z "$process_state_value" ]]; then
    if ! kill -0 "$process_id" 2>/dev/null; then
      return 0
    fi
    return 125
  fi
  if [[ -z "$start_identity" && -z "$command" && -z "$parent_pid" && -z "$process_group" ]]; then
    if [[ "$process_state_value" == Z* ]] || ! kill -0 "$process_id" 2>/dev/null; then
      return 0
    fi
    return 125
  fi
  if [[ -z "$start_identity" || -z "$command" || -z "$parent_pid" || -z "$process_group" ]]; then
    return 125
  fi
  if existing_index="$(active_runner_descendant_index "$process_id" 2>/dev/null)"; then
    if ! active_runner_descendant_matches "$existing_index"; then
      if process_is_gone_or_zombie "$process_id"; then
        return 0
      fi
      return 125
    fi
    return 0
  fi
  sleep 0.02
  settled_start="$(process_start_identity "$process_id" 2>/dev/null || true)"
  settled_command="$(process_command "$process_id" 2>/dev/null || true)"
  settled_parent="$(process_parent_pid "$process_id" 2>/dev/null || true)"
  settled_group="$(process_group_id "$process_id" 2>/dev/null || true)"
  if [[ -z "$settled_start" || -z "$settled_command" || -z "$settled_parent" || -z "$settled_group" ]]; then
    if process_is_gone_or_zombie "$process_id"; then
      return 0
    fi
    return 125
  fi
  if [[ "$settled_start" != "$start_identity" ]]; then
    return 125
  fi
  start_identity="$settled_start"
  command="$settled_command"
  parent_pid="$settled_parent"
  process_group="$settled_group"
  if [[ "$parent_pid" != "$expected_parent" ]]; then
    local current_start current_command current_state current_attempt
    current_start=""
    current_command=""
    current_state=""
    for (( current_attempt = 0; current_attempt < 3; current_attempt += 1 )); do
      current_start="$(process_start_identity "$process_id" 2>/dev/null || true)"
      current_command="$(process_command "$process_id" 2>/dev/null || true)"
      current_state="$(process_state "$process_id" 2>/dev/null || true)"
      if [[ -n "$current_start" || -n "$current_command" || -n "$current_state" ]]; then
        break
      fi
      sleep 0.01
    done
    if [[ -z "$current_start" && -z "$current_command" && -z "$current_state" ]]; then
      if ! kill -0 "$process_id" 2>/dev/null; then
        return 0
      fi
      return 125
    fi
    if [[ -z "$parent_pid" && "$current_state" == Z* ]]; then
      return 0
    fi
    if ! kill -0 "$process_id" 2>/dev/null; then
      return 0
    fi
    if [[ "$parent_pid" == "1" ]]; then
      local parent_live_status=0
      active_runner_descendant_parent_live "$expected_parent" || parent_live_status=$?
      if [[ "$parent_live_status" -eq 1 ]]; then
        ACTIVE_RUNNER_DESCENDANT_PIDS+=("$process_id")
        ACTIVE_RUNNER_DESCENDANT_START_IDENTITIES+=("$start_identity")
        ACTIVE_RUNNER_DESCENDANT_COMMANDS+=("$command")
        ACTIVE_RUNNER_DESCENDANT_PARENT_PIDS+=("$expected_parent")
        ACTIVE_RUNNER_DESCENDANT_PROCESS_GROUPS+=("$process_group")
        ACTIVE_RUNNER_DESCENDANT_LEASE_DERIVED+=("$lease_derived")
        return 0
      fi
    fi
    return 125
  fi
  ACTIVE_RUNNER_DESCENDANT_PIDS+=("$process_id")
  ACTIVE_RUNNER_DESCENDANT_START_IDENTITIES+=("$start_identity")
  ACTIVE_RUNNER_DESCENDANT_COMMANDS+=("$command")
  ACTIVE_RUNNER_DESCENDANT_PARENT_PIDS+=("$parent_pid")
  ACTIVE_RUNNER_DESCENDANT_PROCESS_GROUPS+=("$process_group")
  ACTIVE_RUNNER_DESCENDANT_LEASE_DERIVED+=("$lease_derived")
  return 0
}

discover_active_runner_descendants() {
  local parent_pid="$1"
  local children child_pid child_command ps_status=0
  if [[ -z "$parent_pid" ]]; then
    return 0
  fi
  children="$(ps -ww -Ao pid=,ppid=,command= | awk -v parent="$parent_pid" '$2 == parent {print $1 "|" substr($0, index($0, $3))}')" || ps_status=$?
  if [[ "$ps_status" -ne 0 ]]; then
    echo "runner descendantのprocess一覧取得に失敗しました: parent=$parent_pid status=$ps_status" >&2
    return 125
  fi
  while IFS='|' read -r child_pid child_command; do
    if [[ -z "$child_pid" || -z "$child_command" ]]; then
      continue
    fi
    if ! record_active_runner_descendant "$child_pid" "$parent_pid"; then
      echo "runner descendantのidentity照合に失敗しました: child=$child_pid expected_parent=$parent_pid current_parent=$(process_parent_pid "$child_pid" 2>/dev/null || true) start=$(process_start_identity "$child_pid" 2>/dev/null || true) command=$(process_command "$child_pid" 2>/dev/null || true) pgid=$(process_group_id "$child_pid" 2>/dev/null || true) state=$(process_state "$child_pid" 2>/dev/null || true)" >&2
      return 125
    fi
  done <<<"$children"
  return 0
}

discover_all_active_runner_descendants() {
  local attempt index parent_pid stable_passes=0
  local previous_signature="__unset__" current_signature signature_status=0 force_nonconvergence=0
  if [[ "$TEST_MODE" == "contract" && "$TEST_HOOK_VALIDATED" == "1" && "$TEST_FORCE_DESCENDANT_NONCONVERGENCE" == "1" && "$TEST_FORCE_DESCENDANT_NONCONVERGENCE_USED" == "0" ]]; then
    force_nonconvergence=1
    TEST_FORCE_DESCENDANT_NONCONVERGENCE_USED=1
  fi
  for (( attempt = 0; attempt < 100; attempt += 1 )); do
    if ! discover_owned_lease_processes; then
      echo "owned lease scannerのhandshakeに失敗しました。" >&2
      return 125
    fi
    if ! discover_active_runner_descendants "$ACTIVE_RUNNER_PID"; then
      echo "runner直下descendantのhandshakeに失敗しました。" >&2
      return 125
    fi
    for index in "${!ACTIVE_RUNNER_DESCENDANT_PIDS[@]}"; do
      parent_pid="${ACTIVE_RUNNER_DESCENDANT_PIDS[$index]}"
      if ! discover_active_runner_descendants "$parent_pid"; then
        echo "runner descendant配下のhandshakeに失敗しました: parent=$parent_pid" >&2
        return 125
      fi
    done
    current_signature="$(for index in "${!ACTIVE_RUNNER_DESCENDANT_PIDS[@]}"; do
      printf '%s|%s|%s|%s|%s\n' \
        "${ACTIVE_RUNNER_DESCENDANT_PIDS[$index]}" \
        "${ACTIVE_RUNNER_DESCENDANT_START_IDENTITIES[$index]}" \
        "${ACTIVE_RUNNER_DESCENDANT_PARENT_PIDS[$index]}" \
        "${ACTIVE_RUNNER_DESCENDANT_PROCESS_GROUPS[$index]}" \
        "${ACTIVE_RUNNER_DESCENDANT_COMMANDS[$index]}"
    done | LC_ALL=C sort)" || signature_status=$?
    if [[ "$signature_status" -ne 0 ]]; then
      echo "runner descendant tree signatureのsortに失敗しました: status=$signature_status" >&2
      return 125
    fi
    if [[ "$force_nonconvergence" == "1" ]]; then
      current_signature="${current_signature}|forced-nonconvergence-${attempt}"
    fi
    if [[ "$current_signature" == "$previous_signature" ]]; then
      ((stable_passes += 1))
    else
      previous_signature="$current_signature"
      stable_passes=1
    fi
    if (( stable_passes >= 6 )); then
      return 0
    fi
    sleep 0.02
  done
  echo "runner descendant treeが設定された試行回数内に安定しませんでした（100試行）。run root cleanupを保留します。" >&2
  return 125
}

refresh_active_runner_descendants_once() {
  local index parent_pid initial_count
  if ! discover_owned_lease_processes; then
    echo "owned lease scannerのrefreshに失敗しました。" >&2
    return 125
  fi
  if ! discover_active_runner_descendants "$ACTIVE_RUNNER_PID"; then
    return 125
  fi
  initial_count="${#ACTIVE_RUNNER_DESCENDANT_PIDS[@]}"
  for (( index = 0; index < initial_count; index += 1 )); do
    parent_pid="${ACTIVE_RUNNER_DESCENDANT_PIDS[$index]}"
    if ! discover_active_runner_descendants "$parent_pid"; then
      return 125
    fi
  done
  return 0
}

terminate_active_runner_descendants() {
  local index process_id process_group attempt remaining=0 lease_status=0 process_liveness=""
  if ! discover_all_active_runner_descendants; then
    echo "registered descendantの安定snapshotまたはidentity照合に失敗しました。" >&2
    return 125
  fi
  for index in "${!ACTIVE_RUNNER_DESCENDANT_PIDS[@]}"; do
    process_id="${ACTIVE_RUNNER_DESCENDANT_PIDS[$index]}"
    if kill -0 "$process_id" 2>/dev/null; then
      process_liveness="$(process_liveness_state "$process_id")"
      if [[ "$process_liveness" == "unknown" ]]; then
        echo "runner descendantのlivenessがunknownのためsignalを拒否しました: $process_id" >&2
        return 125
      fi
      if [[ "$process_liveness" == "gone" || "$process_liveness" == "zombie" ]]; then
        continue
      fi
      if [[ "${ACTIVE_RUNNER_DESCENDANT_LEASE_DERIVED[$index]:-0}" == "1" ]]; then
        lease_status=0
        verify_owned_lease_process "$process_id" || lease_status=$?
        case "$lease_status" in
          0) ;;
          1)
            echo "lease-derived descendantがsignal前にleaseを失ったためsignalを拒否しました: $process_id" >&2
            return 125
            ;;
          *)
            return 125
            ;;
        esac
      fi
      if ! active_runner_descendant_matches "$index"; then
        echo "runner descendantのstart identity/command/PPID/PGID照合に失敗したためsignalを拒否しました: $process_id" >&2
        return 125
      fi
      process_group="${ACTIVE_RUNNER_DESCENDANT_PROCESS_GROUPS[$index]}"
      if [[ "${ACTIVE_RUNNER_DESCENDANT_LEASE_DERIVED[$index]:-0}" != "1" && "$process_group" == "$process_id" ]]; then
        kill -TERM -- -"$process_group" 2>/dev/null || true
      else
        kill -TERM "$process_id" 2>/dev/null || true
      fi
    fi
  done
  for (( attempt = 0; attempt < REAP_WAIT_ATTEMPTS; attempt += 1 )); do
    if ! refresh_active_runner_descendants_once; then
      return 125
    fi
    remaining=0
    for index in "${!ACTIVE_RUNNER_DESCENDANT_PIDS[@]}"; do
      process_id="${ACTIVE_RUNNER_DESCENDANT_PIDS[$index]}"
      if kill -0 "$process_id" 2>/dev/null; then
        process_liveness="$(process_liveness_state "$process_id")"
        if [[ "$process_liveness" == "unknown" ]]; then
          echo "runner descendant cleanup中のlivenessがunknownのためsignalを拒否しました: $process_id" >&2
          return 125
        fi
        if [[ "$process_liveness" == "gone" || "$process_liveness" == "zombie" ]]; then
          continue
        fi
        if ! active_runner_descendant_matches "$index"; then
          echo "runner descendant cleanup中にidentityが変化したため追加signalを拒否しました: $process_id" >&2
          return 125
        fi
        remaining=1
      fi
    done
    if [[ "$remaining" == "0" ]]; then
      clear_active_runner_descendants
      return 0
    fi
    sleep 0.02
  done
  for index in "${!ACTIVE_RUNNER_DESCENDANT_PIDS[@]}"; do
    process_id="${ACTIVE_RUNNER_DESCENDANT_PIDS[$index]}"
    if kill -0 "$process_id" 2>/dev/null; then
      if [[ "${ACTIVE_RUNNER_DESCENDANT_LEASE_DERIVED[$index]:-0}" == "1" ]]; then
        lease_status=0
        verify_owned_lease_process "$process_id" || lease_status=$?
        case "$lease_status" in
          0) ;;
          1)
            process_liveness="$(process_liveness_state "$process_id")"
            if [[ "$process_liveness" == "gone" || "$process_liveness" == "zombie" ]]; then
              continue
            fi
            echo "lease-derived descendantのKILL前にleaseが失われたためsignalを拒否しました: $process_id" >&2
            return 125
            ;;
          *)
            return 125
            ;;
        esac
      fi
      if ! active_runner_descendant_matches "$index"; then
        echo "runner descendantのKILL前identity照合に失敗しました: $process_id" >&2
        return 125
      fi
      process_group="${ACTIVE_RUNNER_DESCENDANT_PROCESS_GROUPS[$index]}"
      if [[ "${ACTIVE_RUNNER_DESCENDANT_LEASE_DERIVED[$index]:-0}" != "1" && "$process_group" == "$process_id" ]]; then
        kill -KILL -- -"$process_group" 2>/dev/null || true
      else
        kill -KILL "$process_id" 2>/dev/null || true
      fi
    fi
  done
  for (( attempt = 0; attempt < REAP_WAIT_ATTEMPTS; attempt += 1 )); do
    if ! refresh_active_runner_descendants_once; then
      return 125
    fi
    remaining=0
    for index in "${!ACTIVE_RUNNER_DESCENDANT_PIDS[@]}"; do
      process_id="${ACTIVE_RUNNER_DESCENDANT_PIDS[$index]}"
      if kill -0 "$process_id" 2>/dev/null; then
        process_liveness="$(process_liveness_state "$process_id")"
        if [[ "$process_liveness" == "unknown" ]]; then
          echo "runner descendant KILL後のlivenessがunknownのためcleanupを拒否しました: $process_id" >&2
          return 125
        fi
        if [[ "$process_liveness" == "gone" || "$process_liveness" == "zombie" ]]; then
          continue
        fi
        if ! active_runner_descendant_matches "$index"; then
          echo "runner descendant KILL後のidentity照合に失敗しました: $process_id start=$(process_start_identity "$process_id" 2>/dev/null || true) expected_start=${ACTIVE_RUNNER_DESCENDANT_START_IDENTITIES[$index]:-} command=$(process_command "$process_id" 2>/dev/null || true) expected_command=${ACTIVE_RUNNER_DESCENDANT_COMMANDS[$index]:-} ppid=$(process_parent_pid "$process_id" 2>/dev/null || true) expected_ppid=${ACTIVE_RUNNER_DESCENDANT_PARENT_PIDS[$index]:-} pgid=$(process_group_id "$process_id" 2>/dev/null || true) expected_pgid=${ACTIVE_RUNNER_DESCENDANT_PROCESS_GROUPS[$index]:-} state=$(process_state "$process_id" 2>/dev/null || true)" >&2
          return 125
        fi
        remaining=1
      fi
    done
    if [[ "$remaining" == "0" ]]; then
      clear_active_runner_descendants
      return 0
    fi
    sleep 0.02
  done
  echo "runner descendant/process group cleanupが設定grace+reap margin後も完了しませんでした。" >&2
  return 125
}

process_start_identity() {
  ps -ww -p "$1" -o lstart= | sed 's/^[[:space:]]*//'
}

process_command() {
  local raw_command suffix
  raw_command="$(ps -ww -p "$1" -o command= | sed 's/^[[:space:]]*//')"
  if [[ "$raw_command" == *"$ROOT/tools/export_command_runner.py "* ]]; then
    suffix="${raw_command#*"$ROOT/tools/export_command_runner.py"}"
    printf 'tools/export_command_runner.py%s\n' "$suffix"
  else
    printf '%s\n' "$raw_command"
  fi
}

process_parent_pid() {
  ps -ww -p "$1" -o ppid= | tr -d '[:space:]'
}

process_group_id() {
  ps -ww -p "$1" -o pgid= | tr -d '[:space:]'
}

process_state() {
  if [[ "$TEST_MODE" == "contract" && -n "$TEST_LIVENESS_NEGATIVE" && -n "$ACTIVE_RUNNER_PID" && "$1" == "$ACTIVE_RUNNER_PID" && "$TEST_LIVENESS_NEGATIVE" == "state_empty" ]]; then
    return 0
  fi
  ps -ww -p "$1" -o state= | tr -d '[:space:]'
}

process_liveness_state() {
  local process_id="$1"
  local state
  if ! kill -0 "$process_id" 2>/dev/null; then
    printf 'gone\n'
    return 0
  fi
  if [[ "$TEST_MODE" == "contract" && -n "$TEST_LIVENESS_NEGATIVE" && -n "$ACTIVE_RUNNER_PID" && "$process_id" == "$ACTIVE_RUNNER_PID" && ( "$TEST_LIVENESS_NEGATIVE" == "metadata_empty" || "$TEST_LIVENESS_NEGATIVE" == "ps_failure" ) ]]; then
    printf 'unknown\n'
    return 0
  fi
  state="$(process_state "$process_id" 2>/dev/null || true)"
  if [[ "$state" == Z* ]]; then
    printf 'zombie\n'
  elif [[ -n "$state" ]]; then
    printf 'live\n'
  else
    printf 'unknown\n'
  fi
}

OWNER_SCAN_TICK=0

verify_owned_lease_process() {
  local process_id="$1"
  python3 - "$process_id" "$OWNER_LEASE_PATH" "$OWNER_LEASE_ID" <<'PY'
import os
import stat
import subprocess
import sys

pid, path, identity = sys.argv[1:]
def candidate_churn():
    try:
        os.kill(int(pid), 0)
    except ProcessLookupError:
        raise SystemExit(1)
    except PermissionError:
        raise SystemExit(125)
    except OSError:
        raise SystemExit(125)
    raise SystemExit(1)

def parse_records(stdout):
    required = set("pufDitn")
    records = []
    current = None
    for line in stdout.splitlines():
        if not line or line[0] not in required:
            raise ValueError("malformed lsof field")
        key, value = line[0], line[1:]
        if key == "p":
            if current is not None:
                records.append(current)
            current = {"p": value}
        elif current is None or key in current:
            raise ValueError("malformed lsof record")
        else:
            current[key] = value
    if current is not None:
        records.append(current)
    for record in records:
        if set(record) != required:
            raise ValueError("incomplete lsof record")
    return records

try:
    expected = tuple(int(part) for part in identity.split(":", 1))
    value = os.stat(path, follow_symlinks=False)
    if value.st_uid != os.getuid() or not stat.S_ISREG(value.st_mode) or (value.st_dev, value.st_ino) != expected:
        raise SystemExit(125)
    if sys.platform.startswith("linux"):
        fd_path = f"/proc/{pid}/fd/9"
        try:
            fd_target = os.readlink(fd_path)
        except FileNotFoundError:
            candidate_churn()
        except PermissionError:
            raise SystemExit(125)
        except OSError:
            raise SystemExit(125)
        if fd_target != path:
            candidate_churn()
        try:
            fd_stat = os.stat(fd_path, follow_symlinks=True)
        except FileNotFoundError:
            candidate_churn()
        except PermissionError:
            raise SystemExit(125)
        except OSError:
            raise SystemExit(125)
        if fd_stat.st_uid != os.getuid() or not stat.S_ISREG(fd_stat.st_mode) or (fd_stat.st_dev, fd_stat.st_ino) != expected:
            candidate_churn()
    elif sys.platform == "darwin":
        result = subprocess.run(
            ["/usr/sbin/lsof", "-a", "-n", "-l", "-F", "pufDitn", "-p", pid, "-d", "9", path],
            check=False, capture_output=True, text=True, timeout=1.0,
        )
        if result.stderr.strip() or result.returncode not in (0, 1):
            raise SystemExit(125)
        records = parse_records(result.stdout)
        if not records:
            candidate_churn()
        if any(record.get("p") != pid for record in records):
            raise ValueError("unexpected lsof pid")
        if len(records) != 1:
            raise ValueError("ambiguous lsof holder")
        fields = records[0]
        device = fields["D"]
        expected_device = str(expected[0])
        if not (fields["u"] == str(os.getuid()) and fields["t"] == "REG" and
                fields["f"].rstrip("rwu") == "9" and fields["i"] == str(expected[1]) and
                fields["n"] == path and device in (expected_device, hex(expected[0]))):
            candidate_churn()
    else:
        raise SystemExit(125)
except (OSError, ValueError, subprocess.SubprocessError):
    raise SystemExit(125)
PY
}

remove_active_runner_descendant() {
  local index="$1"
  if [[ ! "$index" =~ ^[0-9]+$ || "$index" -ge "${#ACTIVE_RUNNER_DESCENDANT_PIDS[@]}" ]]; then
    return 1
  fi
  unset "ACTIVE_RUNNER_DESCENDANT_PIDS[$index]"
  unset "ACTIVE_RUNNER_DESCENDANT_START_IDENTITIES[$index]"
  unset "ACTIVE_RUNNER_DESCENDANT_COMMANDS[$index]"
  unset "ACTIVE_RUNNER_DESCENDANT_PARENT_PIDS[$index]"
  unset "ACTIVE_RUNNER_DESCENDANT_PROCESS_GROUPS[$index]"
  unset "ACTIVE_RUNNER_DESCENDANT_LEASE_DERIVED[$index]"
  ACTIVE_RUNNER_DESCENDANT_PIDS=("${ACTIVE_RUNNER_DESCENDANT_PIDS[@]}")
  ACTIVE_RUNNER_DESCENDANT_START_IDENTITIES=("${ACTIVE_RUNNER_DESCENDANT_START_IDENTITIES[@]}")
  ACTIVE_RUNNER_DESCENDANT_COMMANDS=("${ACTIVE_RUNNER_DESCENDANT_COMMANDS[@]}")
  ACTIVE_RUNNER_DESCENDANT_PARENT_PIDS=("${ACTIVE_RUNNER_DESCENDANT_PARENT_PIDS[@]}")
  ACTIVE_RUNNER_DESCENDANT_PROCESS_GROUPS=("${ACTIVE_RUNNER_DESCENDANT_PROCESS_GROUPS[@]}")
  ACTIVE_RUNNER_DESCENDANT_LEASE_DERIVED=("${ACTIVE_RUNNER_DESCENDANT_LEASE_DERIVED[@]}")
  return 0
}

discover_owned_lease_processes() {
  local owner_pids pid parent_pid existing_index
  local verify_status=0
  if [[ -z "$OWNER_LEASE_PATH" || -L "$OWNER_LEASE_PATH" || ! -f "$OWNER_LEASE_PATH" || -z "$OWNER_LEASE_ID" || -z "$OWNER_CONTROL_LEASE_PATH" || -L "$OWNER_CONTROL_LEASE_PATH" || ! -f "$OWNER_CONTROL_LEASE_PATH" || -z "$OWNER_CONTROL_LEASE_ID" ]]; then
    return 125
  fi
  if (( OWNER_SCAN_TICK % 5 != 0 )); then
    ((OWNER_SCAN_TICK += 1))
    return 0
  fi
  OWNER_SCAN_TICK=1
  if ! owner_pids="$(python3 - "$OWNER_LEASE_PATH" "$OWNER_LEASE_ID" "$OWNER_CONTROL_LEASE_PATH" "$OWNER_CONTROL_LEASE_ID" <<'PY'
import os
import stat
import subprocess
import sys

lease_path, lease_identity, control_path, control_identity = sys.argv[1:]
def valid(path, identity):
    expected = tuple(int(part) for part in identity.split(":", 1))
    value = os.stat(path, follow_symlinks=False)
    return value.st_uid == os.getuid() and stat.S_ISREG(value.st_mode) and (value.st_dev, value.st_ino) == expected
if not valid(lease_path, lease_identity) or not valid(control_path, control_identity):
    raise SystemExit(125)
if sys.platform.startswith("linux"):
    for entry in os.listdir("/proc"):
        if not entry.isdigit():
            continue
        try:
            if os.stat(f"/proc/{entry}", follow_symlinks=False).st_uid != os.getuid():
                continue
            fd_path = f"/proc/{entry}/fd/9"
            if os.readlink(fd_path) != lease_path:
                continue
            fd_stat = os.stat(fd_path, follow_symlinks=True)
            if fd_stat.st_uid != os.getuid() or not stat.S_ISREG(fd_stat.st_mode):
                raise OSError
            if (fd_stat.st_dev, fd_stat.st_ino) != tuple(int(part) for part in lease_identity.split(":", 1)):
                raise OSError
            print(entry)
        except FileNotFoundError:
            try: os.kill(int(entry), 0)
            except ProcessLookupError: continue
            raise SystemExit(125)
        except PermissionError:
            try: os.kill(int(entry), 0)
            except ProcessLookupError: continue
            raise SystemExit(125)
        except OSError:
            raise SystemExit(125)
elif sys.platform == "darwin":
    lsof_path = "/usr/sbin/lsof"
    control_fd = os.open(control_path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
    def parse_records(result, path, expected_identity, require_fd):
        if result.returncode not in (0, 1) or result.stderr.strip():
            print(f"lsof取得失敗 path={path} rc={result.returncode} stderr={result.stderr!r}", file=sys.stderr)
            raise SystemExit(125)
        expected_ino = expected_identity.split(":", 1)[1]
        records = []
        current = None
        def flush():
            if current is None:
                return
            fd = current.get("f", "")
            device = current.get("D", "")
            if (current.get("p", "").isdigit() and current.get("u") == str(os.getuid()) and
                    current.get("t") == "REG" and current.get("i") == expected_ino and
                    current.get("n") == path and (device == expected_identity.split(":", 1)[0] or device == hex(int(expected_identity.split(":", 1)[0]))) and
                    (not require_fd or fd.rstrip("rwu") == "9")):
                records.append(current["p"])
        for line in result.stdout.splitlines():
            if not line or line[0] not in "pufDitn":
                raise SystemExit(125)
            if line[0] == "p":
                flush()
                current = {"p": line[1:]}
            elif current is None:
                raise SystemExit(125)
            else:
                current[line[0]] = line[1:]
        flush()
        return records
    try:
        result = subprocess.run([lsof_path, "-a", "-n", "-l", "-F", "pufDitn", control_path], check=False, capture_output=True, text=True, timeout=1.0)
        control_records = parse_records(result, control_path, control_identity, False)
        if str(os.getpid()) not in control_records:
            print(f"control lease holder不在 pid={os.getpid()} records={control_records}", file=sys.stderr)
            raise SystemExit(125)
        result = subprocess.run([lsof_path, "-a", "-n", "-l", "-F", "pufDitn", lease_path], check=False, capture_output=True, text=True, timeout=1.0)
        for pid in parse_records(result, lease_path, lease_identity, True):
            print(pid)
    finally:
        os.close(control_fd)
else:
    raise SystemExit(125)
PY
) 2>"$RUN_ROOT/scanner.err")"; then
    echo "owned lease fileの再収集に失敗しました: lease=$OWNER_LEASE_PATH:$OWNER_LEASE_ID control=$OWNER_CONTROL_LEASE_PATH:$OWNER_CONTROL_LEASE_ID" >&2
    if [[ -f "$RUN_ROOT/scanner.err" ]]; then cat "$RUN_ROOT/scanner.err" >&2; fi
    return 125
  fi
  if ! python3 - "$OWNER_LEASE_PATH" "$OWNER_LEASE_ID" "$OWNER_CONTROL_LEASE_PATH" "$OWNER_CONTROL_LEASE_ID" <<'PY'
import os, stat, sys
for path, identity in zip(sys.argv[1::2], sys.argv[2::2]):
    expected = tuple(int(part) for part in identity.split(":", 1))
    value = os.stat(path, follow_symlinks=False)
    if value.st_uid != os.getuid() or not stat.S_ISREG(value.st_mode) or (value.st_dev, value.st_ino) != expected:
        raise SystemExit(125)
PY
  then
    echo "owned lease scan後のpath identity再確認に失敗しました。" >&2
    return 125
  fi
  while IFS= read -r pid; do
    if [[ -z "$pid" || "$pid" == "$ACTIVE_RUNNER_PID" || "$pid" == "$$" ]]; then continue; fi
    parent_pid="$(process_parent_pid "$pid" 2>/dev/null || true)"
    if [[ -z "$parent_pid" ]]; then
      if kill -0 "$pid" 2>/dev/null; then return 125; fi
      continue
    fi
    if ! record_active_runner_descendant "$pid" "$parent_pid" 1; then return 125; fi
    if ! kill -0 "$pid" 2>/dev/null; then
      continue
    fi
    verify_status=0
    verify_owned_lease_process "$pid" || verify_status=$?
    case "$verify_status" in
      0) ;;
      1)
        existing_index=""
        if existing_index="$(active_runner_descendant_index "$pid" 2>/dev/null)"; then
          if ! remove_active_runner_descendant "$existing_index"; then
            return 125
          fi
        fi
        continue
        ;;
      *)
        return 125
        ;;
    esac
    if ! existing_index="$(active_runner_descendant_index "$pid")" || ! active_runner_descendant_matches "$existing_index"; then return 125; fi
    ACTIVE_RUNNER_DESCENDANT_LEASE_DERIVED[$existing_index]=1
  done <<<"$owner_pids"
  return 0
}

process_is_gone_or_zombie() {
  local process_id="$1"
  case "$(process_liveness_state "$process_id")" in
    gone|zombie) return 0 ;;
    live) return 1 ;;
    unknown) return 125 ;;
  esac
}

test_hook_validate() {
  if [[ -z "$TEST_MODE" ]]; then
    if [[ "$TEST_HOOK_DIR" != "" || "$TEST_BARRIER_KIND" != "none" ]]; then
      return 1
    fi
    return 0
  fi
  if [[ "$TEST_MODE" != "contract" || ( "$TEST_BARRIER_KIND" != "init" && "$TEST_BARRIER_KIND" != "spawn" && "$TEST_BARRIER_KIND" != "identity" && "$TEST_BARRIER_KIND" != "after_wait" && "$TEST_BARRIER_KIND" != "wait" && "$TEST_BARRIER_KIND" != "root_created_before_id" && "$TEST_BARRIER_KIND" != "none" ) ]]; then
    return 1
  fi
  if [[ -z "$TEST_HOOK_DIR" || ! -d "$TEST_HOOK_DIR" || -L "$TEST_HOOK_DIR" ]]; then
    return 1
  fi
  local hook_parent hook_grandparent
  hook_parent="$(dirname "$TEST_HOOK_DIR")"
  hook_grandparent="$(dirname "$hook_parent")"
  if [[ "$hook_grandparent" != "$PRIVATE_TMP" || -L "$hook_parent" || "$(basename "$hook_parent")" != tsuri_title_* || "$(basename "$TEST_HOOK_DIR")" != tsuri_title_guard_hook.* ]]; then
    return 1
  fi
  TEST_HOOK_PARENT_NAME="$(basename "$hook_parent")"
  TEST_HOOK_NAME="$(basename "$TEST_HOOK_DIR")"
  local hook_identity
  if ! hook_identity="$(python3 - "$PRIVATE_TMP" "$TEST_HOOK_PARENT_NAME" "$TEST_HOOK_NAME" <<'PY'
import os
import sys

private_tmp, parent_name, hook_name = sys.argv[1:]
directory_flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
private_fd = os.open(private_tmp, directory_flags)
try:
    parent_fd = os.open(parent_name, directory_flags, dir_fd=private_fd)
    try:
        parent_stat = os.fstat(parent_fd)
        if parent_stat.st_uid != os.getuid():
            raise RuntimeError("hook parent owner mismatch")
        directory_fd = os.open(hook_name, directory_flags, dir_fd=parent_fd)
        try:
            directory_stat = os.fstat(directory_fd)
            if directory_stat.st_uid != os.getuid():
                raise RuntimeError("hook directory owner mismatch")
            if os.listdir(directory_fd):
                raise RuntimeError("hook directory must be empty before contract run")
            print(f"{parent_stat.st_dev}:{parent_stat.st_ino}|{directory_stat.st_dev}:{directory_stat.st_ino}")
        finally:
            os.close(directory_fd)
    finally:
        os.close(parent_fd)
finally:
    os.close(private_fd)
PY
  )"; then
    return 1
  fi
  if [[ "$hook_identity" != *'|'* ]]; then
    return 1
  fi
  TEST_HOOK_PARENT_ID="${hook_identity%%|*}"
  TEST_HOOK_DIR_ID="${hook_identity#*|}"
  if [[ -z "$TEST_HOOK_PARENT_ID" || -z "$TEST_HOOK_DIR_ID" ]]; then
    return 1
  fi
}

test_hook_create_entry() {
  local entry_name="$1"
  python3 - "$PRIVATE_TMP" "$TEST_HOOK_PARENT_NAME" "$TEST_HOOK_NAME" "$TEST_HOOK_PARENT_ID" "$TEST_HOOK_DIR_ID" "$entry_name" <<'PY'
import os
import stat
import sys

private_tmp, parent_name, hook_name, expected_parent_identity, expected_hook_identity, entry_name = sys.argv[1:]
expected_parent_dev, expected_parent_ino = (int(part) for part in expected_parent_identity.split(":", 1))
expected_hook_dev, expected_hook_ino = (int(part) for part in expected_hook_identity.split(":", 1))
if "/" in entry_name or entry_name in ("", ".", ".."):
    raise SystemExit("invalid hook entry name")
directory_flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
private_fd = os.open(private_tmp, directory_flags)
try:
    parent_fd = os.open(parent_name, directory_flags, dir_fd=private_fd)
    try:
        parent_stat = os.fstat(parent_fd)
        if (parent_stat.st_dev, parent_stat.st_ino) != (expected_parent_dev, expected_parent_ino):
            raise SystemExit("hook parent identity changed")
        hook_fd = os.open(hook_name, directory_flags, dir_fd=parent_fd)
        try:
            hook_stat = os.fstat(hook_fd)
            if (hook_stat.st_dev, hook_stat.st_ino) != (expected_hook_dev, expected_hook_ino):
                raise SystemExit("hook directory identity changed")
            entry_flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
            entry_fd = os.open(entry_name, entry_flags, 0o600, dir_fd=hook_fd)
            try:
                entry_stat = os.fstat(entry_fd)
                if entry_stat.st_uid != os.getuid() or not stat.S_ISREG(entry_stat.st_mode):
                    raise SystemExit("hook entry owner/type mismatch")
                print(f"{entry_stat.st_dev}:{entry_stat.st_ino}")
            finally:
                os.close(entry_fd)
        finally:
            os.close(hook_fd)
    finally:
        os.close(parent_fd)
finally:
    os.close(private_fd)
PY
}

test_hook_entry_identity() {
  local entry_name="$1"
  local expected_identity="${2:-}"
  python3 - "$PRIVATE_TMP" "$TEST_HOOK_PARENT_NAME" "$TEST_HOOK_NAME" "$TEST_HOOK_PARENT_ID" "$TEST_HOOK_DIR_ID" "$entry_name" "$expected_identity" <<'PY'
import os
import stat
import sys

private_tmp, parent_name, hook_name, expected_parent_identity, expected_hook_identity, entry_name, expected_entry_identity = sys.argv[1:]
expected_parent_dev, expected_parent_ino = (int(part) for part in expected_parent_identity.split(":", 1))
expected_hook_dev, expected_hook_ino = (int(part) for part in expected_hook_identity.split(":", 1))
if "/" in entry_name or entry_name in ("", ".", ".."):
    raise SystemExit("invalid hook entry name")
directory_flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
private_fd = os.open(private_tmp, directory_flags)
try:
    parent_fd = os.open(parent_name, directory_flags, dir_fd=private_fd)
    try:
        parent_stat = os.fstat(parent_fd)
        if (parent_stat.st_dev, parent_stat.st_ino) != (expected_parent_dev, expected_parent_ino):
            raise SystemExit("hook parent identity changed")
        directory_fd = os.open(hook_name, directory_flags, dir_fd=parent_fd)
        try:
            directory_stat = os.fstat(directory_fd)
            if (directory_stat.st_dev, directory_stat.st_ino) != (expected_hook_dev, expected_hook_ino):
                raise SystemExit("hook directory identity changed")
            try:
                entry_stat = os.stat(entry_name, dir_fd=directory_fd, follow_symlinks=False)
            except (FileNotFoundError, NotADirectoryError, OSError):
                raise SystemExit(1)
            if not stat.S_ISREG(entry_stat.st_mode) or entry_stat.st_uid != os.getuid():
                raise SystemExit("hook entry owner/type mismatch")
            entry_identity = f"{entry_stat.st_dev}:{entry_stat.st_ino}"
            if expected_entry_identity and entry_identity != expected_entry_identity:
                raise SystemExit("hook entry identity changed")
            print(entry_identity)
        finally:
            os.close(directory_fd)
    finally:
        os.close(parent_fd)
finally:
    os.close(private_fd)
PY
}

test_barrier_wait() {
  local actual_kind="$1"
  if [[ "$TEST_MODE" == "" || "$TEST_BARRIER_KIND" == "none" || "$TEST_BARRIER_KIND" != "$actual_kind" ]]; then
    return 0
  fi
  if [[ "$actual_kind" == "identity" && "$TEST_IDENTITY_BARRIER_DONE" == "1" ]]; then
    return 0
  fi
  local ready_name="${actual_kind}.ready"
  local release_name="${actual_kind}.release"
  local wait_attempt=0
  if ! TEST_BARRIER_READY_ID="$(test_hook_create_entry "$ready_name")"; then
    return 125
  fi
  while ! TEST_BARRIER_RELEASE_ID="$(test_hook_entry_identity "$release_name")"; do
    if ! test_hook_entry_identity "$ready_name" "$TEST_BARRIER_READY_ID" >/dev/null; then
      return 125
    fi
    ((wait_attempt += 1))
    if (( wait_attempt >= TEST_BARRIER_WAIT_ATTEMPTS )); then
      echo "${actual_kind}境界のrelease marker待ちが期限切れになりました。" >&2
      return 125
    fi
    sleep 0.02
  done
  if ! test_hook_entry_identity "$ready_name" "$TEST_BARRIER_READY_ID" >/dev/null; then
    return 125
  fi
  if [[ "$actual_kind" == "identity" ]]; then
    TEST_IDENTITY_BARRIER_DONE=1
  fi
}

record_active_runner() {
  local attempt=0
  local start_identity command parent_pid process_group
  local settled_start settled_command settled_parent settled_group
  while (( attempt < 50 )); do
    if ! kill -0 "$ACTIVE_RUNNER_PID" 2>/dev/null || [[ "$(process_state "$ACTIVE_RUNNER_PID" 2>/dev/null || true)" == Z* ]]; then
      return 2
    fi
    start_identity="$(process_start_identity "$ACTIVE_RUNNER_PID" 2>/dev/null || true)"
    command="$(process_command "$ACTIVE_RUNNER_PID" 2>/dev/null || true)"
    parent_pid="$(process_parent_pid "$ACTIVE_RUNNER_PID" 2>/dev/null || true)"
    process_group="$(process_group_id "$ACTIVE_RUNNER_PID" 2>/dev/null || true)"
    if [[ -n "$start_identity" && -n "$command" && "$parent_pid" == "$$" && -n "$process_group" ]]; then
      sleep 0.02
      settled_start="$(process_start_identity "$ACTIVE_RUNNER_PID" 2>/dev/null || true)"
      settled_command="$(process_command "$ACTIVE_RUNNER_PID" 2>/dev/null || true)"
      settled_parent="$(process_parent_pid "$ACTIVE_RUNNER_PID" 2>/dev/null || true)"
      settled_group="$(process_group_id "$ACTIVE_RUNNER_PID" 2>/dev/null || true)"
      if [[ -z "$settled_start" || -z "$settled_command" || "$settled_parent" != "$$" || -z "$settled_group" || "$settled_start" != "$start_identity" || "$settled_group" != "$process_group" ]]; then
        if ! kill -0 "$ACTIVE_RUNNER_PID" 2>/dev/null || [[ "$(process_state "$ACTIVE_RUNNER_PID" 2>/dev/null || true)" == Z* ]]; then
          return 2
        fi
        sleep 0.02
        ((attempt += 1))
        continue
      fi
      ACTIVE_RUNNER_START_IDENTITY="$settled_start"
      ACTIVE_RUNNER_COMMAND="$settled_command"
      ACTIVE_RUNNER_PARENT_PID="$settled_parent"
      ACTIVE_RUNNER_PROCESS_GROUP="$settled_group"
      if [[ "$TEST_MODE" == "contract" && -n "$TEST_IDENTITY_NEGATIVE_FIELD" && "$TEST_IDENTITY_NEGATIVE_DONE" == "0" ]]; then
        if ! test_active_runner_identity_negative "$TEST_IDENTITY_NEGATIVE_FIELD"; then
          echo "active runner identity negative self-testが失敗しました: $TEST_IDENTITY_NEGATIVE_FIELD" >&2
          return 1
        fi
        TEST_IDENTITY_NEGATIVE_DONE=1
      fi
      return 0
    fi
    sleep 0.02
    ((attempt += 1))
  done
  if ! kill -0 "$ACTIVE_RUNNER_PID" 2>/dev/null || [[ "$(process_state "$ACTIVE_RUNNER_PID" 2>/dev/null || true)" == Z* ]]; then
    return 2
  fi
  echo "active runnerの起動identity取得が期限内に完了しませんでした: pid=$ACTIVE_RUNNER_PID start=$(process_start_identity "$ACTIVE_RUNNER_PID" 2>/dev/null || true) command=$(process_command "$ACTIVE_RUNNER_PID" 2>/dev/null || true) ppid=$(process_parent_pid "$ACTIVE_RUNNER_PID" 2>/dev/null || true) self=$$ pgid=$(process_group_id "$ACTIVE_RUNNER_PID" 2>/dev/null || true)" >&2
  return 1
}

active_runner_matches() {
  local process_id="$1"
  local current_state
  if [[ -z "$process_id" || "$process_id" != "$ACTIVE_RUNNER_PID" ]]; then
    return 1
  fi
  if [[ "$TEST_MODE" == "contract" && -n "$TEST_LIVENESS_NEGATIVE" && "$process_id" == "$ACTIVE_RUNNER_PID" ]]; then
    return 1
  fi
  current_state="$(process_state "$process_id" 2>/dev/null || true)"
  if [[ -z "$current_state" || "$current_state" == Z* ]]; then
    return 1
  fi
  if [[ "$(process_start_identity "$process_id")" != "$ACTIVE_RUNNER_START_IDENTITY" ]]; then
    return 1
  fi
  if [[ "$(process_command "$process_id")" != "$ACTIVE_RUNNER_COMMAND" ]]; then
    return 1
  fi
  if [[ "$(process_parent_pid "$process_id")" != "$ACTIVE_RUNNER_PARENT_PID" ]]; then
    return 1
  fi
  if [[ "$(process_group_id "$process_id")" != "$ACTIVE_RUNNER_PROCESS_GROUP" ]]; then
    return 1
  fi
  return 0
}

active_runner_zombie_matches() {
  local process_id="$1"
  if [[ -z "$process_id" || "$process_id" != "$ACTIVE_RUNNER_PID" ]]; then
    return 1
  fi
  if [[ "$(process_state "$process_id" 2>/dev/null || true)" != Z* ]]; then
    return 1
  fi
  if [[ "$(process_start_identity "$process_id" 2>/dev/null || true)" != "$ACTIVE_RUNNER_START_IDENTITY" ]]; then
    return 1
  fi
  if [[ "$(process_parent_pid "$process_id" 2>/dev/null || true)" != "$ACTIVE_RUNNER_PARENT_PID" ]]; then
    return 1
  fi
  if [[ "$(process_group_id "$process_id" 2>/dev/null || true)" != "$ACTIVE_RUNNER_PROCESS_GROUP" ]]; then
    return 1
  fi
  return 0
}

test_active_runner_identity_negative() {
  local field="$1"
  local saved_start="$ACTIVE_RUNNER_START_IDENTITY"
  local saved_command="$ACTIVE_RUNNER_COMMAND"
  local saved_parent="$ACTIVE_RUNNER_PARENT_PID"
  local saved_group="$ACTIVE_RUNNER_PROCESS_GROUP"
  local mismatch_status=0
  case "$field" in
    pid)
      terminate_active_runner "$$" || mismatch_status=$?
      ;;
    start)
      ACTIVE_RUNNER_START_IDENTITY="identity-negative-start"
      terminate_active_runner "$ACTIVE_RUNNER_PID" || mismatch_status=$?
      ;;
    command)
      ACTIVE_RUNNER_COMMAND="identity-negative-command"
      terminate_active_runner "$ACTIVE_RUNNER_PID" || mismatch_status=$?
      ;;
    parent)
      ACTIVE_RUNNER_PARENT_PID="identity-negative-parent"
      terminate_active_runner "$ACTIVE_RUNNER_PID" || mismatch_status=$?
      ;;
    group)
      ACTIVE_RUNNER_PROCESS_GROUP="identity-negative-group"
      terminate_active_runner "$ACTIVE_RUNNER_PID" || mismatch_status=$?
      ;;
    *)
      return 1
      ;;
  esac
  if [[ "$mismatch_status" -ne 125 ]]; then
    ACTIVE_RUNNER_START_IDENTITY="$saved_start"
    ACTIVE_RUNNER_COMMAND="$saved_command"
    ACTIVE_RUNNER_PARENT_PID="$saved_parent"
    ACTIVE_RUNNER_PROCESS_GROUP="$saved_group"
    return 1
  fi
  ACTIVE_RUNNER_START_IDENTITY="$saved_start"
  ACTIVE_RUNNER_COMMAND="$saved_command"
  ACTIVE_RUNNER_PARENT_PID="$saved_parent"
  ACTIVE_RUNNER_PROCESS_GROUP="$saved_group"
  if ! kill -0 "$ACTIVE_RUNNER_PID" 2>/dev/null || ! active_runner_matches "$ACTIVE_RUNNER_PID"; then
    RUNNER_CLEANUP_FAILED=0
    return 1
  fi
  RUNNER_CLEANUP_FAILED=0
  if ! TEST_IDENTITY_NEGATIVE_MARKER_ID="$(test_hook_create_entry "identity-${field}.marker")"; then
    return 1
  fi
  return 0
}

cleanup_guard() {
  local status=$?
  local runner_cleanup_ok=1
  local path_cleanup_ok=1
  trap - EXIT
  trap '' HUP INT TERM
  if [[ -n "$ACTIVE_RUNNER_PID" ]]; then
    local runner_status=0
    terminate_active_runner "$ACTIVE_RUNNER_PID" || runner_status=$?
    if [[ "$runner_status" -ne 0 ]]; then
      status=125
      runner_cleanup_ok=0
      echo "active runnerを確認できないためrun root cleanupを保留します。" >&2
    fi
  elif (( ${#ACTIVE_RUNNER_DESCENDANT_PIDS[@]} > 0 )); then
    local descendant_status=0
    terminate_active_runner "" || descendant_status=$?
    if [[ "$descendant_status" -ne 0 ]]; then
      status=125
      runner_cleanup_ok=0
      echo "active runner descendantを確認できないためrun root cleanupを保留します。" >&2
    fi
  fi
  if [[ -n "$SYMLINK_PATH" ]]; then
    local symlink_status=0
    remove_owned_symlink "$SYMLINK_PATH" "$SYMLINK_PATH_TARGET" || symlink_status=$?
    if [[ "$symlink_status" -ne 0 ]]; then
      status=125
      path_cleanup_ok=0
    fi
  fi
  if [[ "$RUNNER_CLEANUP_FAILED" == "1" ]]; then
    status=125
    echo "active runnerのprocess group cleanup失敗を検知したためrun root cleanupを保留します。" >&2
  elif [[ "$runner_cleanup_ok" == "1" && "$path_cleanup_ok" == "1" && -n "$RUN_ROOT" && -n "$RUN_ROOT_ID" ]]; then
    local root_status=0
    remove_owned_root "$RUN_ROOT" "$RUN_ROOT_ID" || root_status=$?
    if [[ "$root_status" -ne 0 ]]; then
      if [[ "$root_status" -eq 125 ]]; then
        status=125
      elif [[ "$status" -eq 0 ]]; then
        status=1
      fi
    fi
  fi
  exit "$status"
}

handle_guard_signal() {
  local signal_name="$1"
  local exit_code="$2"
  trap '' HUP INT TERM
  if [[ "$TEST_MODE" == "contract" ]]; then
    if [[ -z "$TEST_SIGNAL_MARKER_ID" ]]; then
      if ! TEST_SIGNAL_MARKER_ID="$(test_hook_create_entry signal.marker)"; then
        RUNNER_CLEANUP_FAILED=1
        exit 125
      fi
    else
      if ! test_hook_entry_identity signal.marker "$TEST_SIGNAL_MARKER_ID" >/dev/null; then
        RUNNER_CLEANUP_FAILED=1
        exit 125
      fi
    fi
  fi
  if [[ "$RUNNER_SPAWN_IN_PROGRESS" == "1" ]]; then
    if [[ -z "$PENDING_GUARD_SIGNAL" ]]; then
      PENDING_GUARD_SIGNAL="$signal_name"
      PENDING_GUARD_EXIT_CODE="$exit_code"
    fi
    return 0
  fi
  if [[ "$GUARD_INITIALIZATION_IN_PROGRESS" == "1" ]]; then
    if [[ -z "$PENDING_GUARD_SIGNAL" ]]; then
      PENDING_GUARD_SIGNAL="$signal_name"
      PENDING_GUARD_EXIT_CODE="$exit_code"
    fi
    return 0
  fi
  if [[ "$RUNNER_WAIT_IN_PROGRESS" == "1" ]]; then
    if [[ -z "$PENDING_GUARD_SIGNAL" ]]; then
      PENDING_GUARD_SIGNAL="$signal_name"
      PENDING_GUARD_EXIT_CODE="$exit_code"
    fi
    return 0
  fi
  if [[ -n "$ACTIVE_RUNNER_PID" ]]; then
    local pending_runner_liveness
    pending_runner_liveness="$(process_liveness_state "$ACTIVE_RUNNER_PID")"
    if [[ "$pending_runner_liveness" == "unknown" ]]; then
      echo "active runnerのlivenessがunknownのためsignalを拒否しました: $ACTIVE_RUNNER_PID" >&2
      RUNNER_CLEANUP_FAILED=1
      exit 125
    fi
  fi
  if [[ "$RUNNER_WAIT_COMPLETED" == "1" ]]; then
    local completed_status="$RUNNER_WAIT_COMPLETED_STATUS"
    if [[ "$RUNNER_CLEANUP_FAILED" == "1" || "$completed_status" -eq 125 || "$completed_status" -eq 137 || "$completed_status" -eq 127 ]]; then
      exit 125
    fi
    if [[ -n "$ACTIVE_RUNNER_PID" ]] && kill -0 "$ACTIVE_RUNNER_PID" 2>/dev/null; then
      if active_runner_zombie_matches "$ACTIVE_RUNNER_PID"; then
        local completed_zombie_status=0
        set +e
        wait "$ACTIVE_RUNNER_PID"
        completed_zombie_status=$?
        set -e
        if [[ "$completed_zombie_status" -eq 127 ]]; then
          RUNNER_CLEANUP_FAILED=1
          exit 125
        fi
        if ! terminate_active_runner_descendants; then
          RUNNER_CLEANUP_FAILED=1
          exit 125
        fi
        clear_active_runner
      elif ! active_runner_matches "$ACTIVE_RUNNER_PID"; then
        RUNNER_CLEANUP_FAILED=1
        exit 125
      fi
      RUNNER_WAIT_COMPLETED=0
      local completed_runner_status=0
      terminate_active_runner "$ACTIVE_RUNNER_PID" || completed_runner_status=$?
      if [[ "$completed_runner_status" -ne 0 ]]; then
        RUNNER_CLEANUP_FAILED=1
        exit 125
      fi
    elif ! terminate_active_runner ""; then
      RUNNER_CLEANUP_FAILED=1
      exit 125
    fi
    exit "$exit_code"
  fi
  local runner_status=0
  terminate_active_runner "$ACTIVE_RUNNER_PID" || runner_status=$?
  if [[ "$runner_status" -ne 0 ]]; then
    echo "${signal_name}受信時のactive runner cleanupが未完了またはidentity不一致でした(status=$runner_status)。" >&2
    RUNNER_CLEANUP_FAILED=1
    exit 125
  fi
  exit "$exit_code"
}

process_pending_wait_signal() {
  local pending_signal pending_exit_code
  if [[ "$RUNNER_WAIT_IN_PROGRESS" != "1" || -z "$PENDING_GUARD_SIGNAL" ]]; then
    return 0
  fi
  pending_signal="$PENDING_GUARD_SIGNAL"
  pending_exit_code="$PENDING_GUARD_EXIT_CODE"
  if [[ -z "$pending_exit_code" ]]; then
    return 125
  fi
  PENDING_GUARD_SIGNAL=""
  PENDING_GUARD_EXIT_CODE=""
  RUNNER_WAIT_IN_PROGRESS=0
  handle_guard_signal "$pending_signal" "$pending_exit_code"
}

trap cleanup_guard EXIT
trap 'handle_guard_signal HUP 129' HUP
trap 'handle_guard_signal INT 130' INT
trap 'handle_guard_signal TERM 143' TERM

RUN_ROOT="$(mktemp -d "$PRIVATE_TMP/${RUN_PREFIX}.XXXXXX")"
if [[ "$TEST_MODE" == "contract" && "$TEST_BARRIER_KIND" == "root_created_before_id" ]]; then
  if ! test_hook_validate; then
    echo "root-created-before-ID contract test hookのscope/owner/事前状態が不正です。" >&2
    exit 2
  fi
  TEST_HOOK_VALIDATED=1
  if ! test_barrier_wait root_created_before_id; then
    echo "root-created-before-ID境界のtest barrier cleanupが不成立です。" >&2
    RUNNER_CLEANUP_FAILED=1
    exit 125
  fi
fi
RUN_ROOT_ID="$(path_identity "$RUN_ROOT")"
OWNER_LEASE_PATH="$RUN_ROOT/owner.lease"
OWNER_CONTROL_LEASE_PATH="$RUN_ROOT/control.lease"
if ! IFS='|' read -r OWNER_LEASE_ID OWNER_CONTROL_LEASE_ID < <(python3 - "$OWNER_LEASE_PATH" "$OWNER_CONTROL_LEASE_PATH" <<'PY'
import os, stat, sys
values = []
for path in sys.argv[1:]:
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
    try:
        value = os.fstat(fd)
        if value.st_uid != os.getuid() or not stat.S_ISREG(value.st_mode):
            raise SystemExit(125)
        values.append(f"{value.st_dev}:{value.st_ino}")
    finally:
        os.close(fd)
print("|".join(values))
PY
); then
  echo "run固有owned/control leaseの作成に失敗しました。" >&2
  exit 125
fi
if [[ -z "$OWNER_LEASE_ID" || -z "$OWNER_CONTROL_LEASE_ID" ]]; then
  echo "run固有leaseのidentityを取得できませんでした。" >&2
  exit 125
fi
mkdir -p "$RUN_ROOT/logs" "$RUN_ROOT/outputs" "$RUN_ROOT/tmp"
export TSURI_TITLE_GUARD_RUN_ROOT="$RUN_ROOT"

# safe_title_qa_homeは/private/tmp直下のrun専用basenameを要求するため、
# symlink fixtureもmktempで一度所有してから、同じ所有パスをリンクへ置き換える。
SYMLINK_PATH="$(mktemp -d "$PRIVATE_TMP/${RUN_PREFIX}_link.XXXXXX")"
SYMLINK_BOOTSTRAP_ID="$(path_identity "$SYMLINK_PATH")"
rmdir -- "$SYMLINK_PATH"
ln -s -- "$RUN_ROOT" "$SYMLINK_PATH"
SYMLINK_PATH_ID="$(path_lstat_identity "$SYMLINK_PATH")"
SYMLINK_PATH_TARGET="$RUN_ROOT"

if [[ "$TEST_HOOK_VALIDATED" != "1" ]]; then
  if ! test_hook_validate; then
    echo "contract test hookのscope/owner/事前状態が不正です。" >&2
    exit 2
  fi
  TEST_HOOK_VALIDATED=1
fi
if ! test_barrier_wait init; then
  echo "初期化境界のtest barrier cleanupが不成立です。" >&2
  RUNNER_CLEANUP_FAILED=1
  exit 125
fi
GUARD_INITIALIZATION_IN_PROGRESS=0
if [[ -n "$PENDING_GUARD_SIGNAL" ]]; then
  pending_signal="$PENDING_GUARD_SIGNAL"
  pending_exit_code="$PENDING_GUARD_EXIT_CODE"
  PENDING_GUARD_SIGNAL=""
  PENDING_GUARD_EXIT_CODE=""
  handle_guard_signal "$pending_signal" "$pending_exit_code"
fi

expect_rejected() {
  local candidate="$1"
  if TSURI_TITLE_VISUAL_QA_GUARD_ONLY=1 TSURI_GODOT_HOME="$candidate" "$RUNNER" >/dev/null 2>&1; then
    echo "危険なHOMEが拒否されませんでした: ${candidate:-<empty>}" >&2
    exit 1
  fi
  if [[ ! -f "$RUN_ROOT/sentinel" ]]; then
    echo "guard check中にsentinelが削除されました。" >&2
    exit 1
  fi
}

touch "$RUN_ROOT/sentinel"
expect_rejected ""
expect_rejected "/"
expect_rejected "$HOME"
expect_rejected "$PRIVATE_TMP/not_tsuri_title"
expect_rejected "$SYMLINK_PATH"
expect_rejected "$RUN_ROOT/nested"

TSURI_TITLE_VISUAL_QA_GUARD_ONLY=1 TSURI_GODOT_HOME="$RUN_ROOT" "$RUNNER" >/dev/null
if [[ ! -f "$RUN_ROOT/sentinel" ]]; then
  echo "guard-only成功経路がsafe HOMEを削除しました。" >&2
  exit 1
fi

if [[ -n "${GODOT_BIN:-}" ]]; then
  GODOT="$GODOT_BIN"
elif command -v godot >/dev/null 2>&1; then
  GODOT=godot
elif command -v godot4 >/dev/null 2>&1; then
  GODOT=godot4
elif [[ -x "/Applications/Godot.app/Contents/MacOS/Godot" ]]; then
  GODOT="/Applications/Godot.app/Contents/MacOS/Godot"
else
  echo "Godot 4.xが見つかりません。" >&2
  exit 1
fi

run_bounded() {
  local label="$1"
  local log_path="$2"
  shift 2
  RUNNER_WAIT_IN_PROGRESS=0
  RUNNER_WAIT_COMPLETED=0
  RUNNER_WAIT_COMPLETED_STATUS=0
  clear_active_runner_descendants
  RUNNER_SPAWN_IN_PROGRESS=1
  TSURI_TITLE_GUARD_OWNER_LEASE_PATH="$OWNER_LEASE_PATH" \
  TSURI_TITLE_GUARD_OWNER_LEASE_ID="$OWNER_LEASE_ID" \
    python3 "$COMMAND_RUNNER" run \
    --timeout-seconds "$COMMAND_TIMEOUT_SECONDS" \
    --term-grace-seconds "$TERM_GRACE_SECONDS" \
    --survivor-exit-policy preserve-original-on-verified-cleanup \
    --log "$log_path" -- "$@" &
  ACTIVE_RUNNER_PID=$!
  if ! test_barrier_wait spawn; then
    RUNNER_SPAWN_IN_PROGRESS=0
    RUNNER_CLEANUP_FAILED=1
    echo "runner spawn境界のtest barrier cleanupが不成立です。" >&2
    return 125
  fi
  if ! test_barrier_wait identity; then
    RUNNER_SPAWN_IN_PROGRESS=0
    RUNNER_CLEANUP_FAILED=1
    echo "runner identity handshake境界のtest barrier cleanupが不成立です。" >&2
    return 125
  fi
  local record_status=0
  record_active_runner || record_status=$?
  if [[ "$record_status" -ne 0 ]]; then
    RUNNER_SPAWN_IN_PROGRESS=0
    if [[ "$record_status" -eq 2 ]]; then
      local short_lived_status=0
      set +e
      wait "$ACTIVE_RUNNER_PID"
      short_lived_status=$?
      set -e
      clear_active_runner
      if [[ "$short_lived_status" -eq 125 || "$short_lived_status" -eq 137 || "$short_lived_status" -eq 127 ]]; then
        RUNNER_CLEANUP_FAILED=1
        return 125
      fi
      if [[ -n "$PENDING_GUARD_SIGNAL" ]]; then
        local short_lived_pending_code="$PENDING_GUARD_EXIT_CODE"
        PENDING_GUARD_SIGNAL=""
        PENDING_GUARD_EXIT_CODE=""
        exit "$short_lived_pending_code"
      fi
      return "$short_lived_status"
    fi
    echo "active runnerの起動identityを取得できませんでした。" >&2
    RUNNER_CLEANUP_FAILED=1
    return 125
  fi
  if ! discover_all_active_runner_descendants; then
    RUNNER_SPAWN_IN_PROGRESS=0
    RUNNER_CLEANUP_FAILED=1
    echo "runner identity handshake後のdescendant registry登録に失敗しました。" >&2
    return 125
  fi
  RUNNER_SPAWN_IN_PROGRESS=0
  if [[ -n "$PENDING_GUARD_SIGNAL" ]]; then
    local pending_signal="$PENDING_GUARD_SIGNAL"
    local pending_exit_code="$PENDING_GUARD_EXIT_CODE"
    PENDING_GUARD_SIGNAL=""
    PENDING_GUARD_EXIT_CODE=""
    handle_guard_signal "$pending_signal" "$pending_exit_code"
  fi
  local status=0
  RUNNER_WAIT_IN_PROGRESS=1
  RUNNER_WAIT_COMPLETED=0
  local wait_refresh_attempt=0
  local runner_liveness
  if [[ "$TEST_MODE" == "contract" && "$TEST_BARRIER_KIND" == "wait" ]]; then
    TEST_WAIT_BARRIER_DONE=0
  fi
  while :; do
    if ! process_pending_wait_signal; then
      RUNNER_CLEANUP_FAILED=1
      RUNNER_WAIT_IN_PROGRESS=0
      return 125
    fi
    runner_liveness="$(process_liveness_state "$ACTIVE_RUNNER_PID")"
    case "$runner_liveness" in
      gone|zombie)
        break
        ;;
      unknown)
        RUNNER_CLEANUP_FAILED=1
        RUNNER_WAIT_IN_PROGRESS=0
        echo "runner wait中のlivenessがunknownのためcleanupを保留します。" >&2
        return 125
        ;;
      live)
        if ! refresh_active_runner_descendants_once; then
          RUNNER_CLEANUP_FAILED=1
          RUNNER_WAIT_IN_PROGRESS=0
          echo "runner wait中のbounded descendant refreshに失敗しました。" >&2
          return 125
        fi
        ;;
    esac
    if [[ "$TEST_MODE" == "contract" && "$TEST_BARRIER_KIND" == "wait" && "$TEST_WAIT_BARRIER_DONE" == "0" ]]; then
      if ! test_barrier_wait wait; then
        RUNNER_CLEANUP_FAILED=1
        RUNNER_WAIT_IN_PROGRESS=0
        return 125
      fi
      TEST_WAIT_BARRIER_DONE=1
    fi
    if ! process_pending_wait_signal; then
      RUNNER_CLEANUP_FAILED=1
      RUNNER_WAIT_IN_PROGRESS=0
      return 125
    fi
    ((wait_refresh_attempt += 1))
    if (( wait_refresh_attempt >= WAIT_REFRESH_ATTEMPTS )); then
      RUNNER_CLEANUP_FAILED=1
      RUNNER_WAIT_IN_PROGRESS=0
      echo "runner wait中のbounded descendant refreshが期限内に完了しませんでした。" >&2
      return 125
    fi
    sleep 0.02
  done
  set +e
  wait "$ACTIVE_RUNNER_PID"
  status=$?
  set -e
  if kill -0 "$ACTIVE_RUNNER_PID" 2>/dev/null; then
    if active_runner_zombie_matches "$ACTIVE_RUNNER_PID"; then
      local zombie_wait_status=0
      set +e
      wait "$ACTIVE_RUNNER_PID"
      zombie_wait_status=$?
      set -e
      if [[ "$zombie_wait_status" -eq 127 ]]; then
        RUNNER_CLEANUP_FAILED=1
        RUNNER_WAIT_IN_PROGRESS=0
        echo "zombie化したactive runnerを一度だけreapできませんでした。" >&2
        return 125
      fi
      status="$zombie_wait_status"
      if ! terminate_active_runner_descendants; then
        RUNNER_CLEANUP_FAILED=1
        RUNNER_WAIT_IN_PROGRESS=0
        echo "zombie化runner後のdescendant cleanupに失敗しました。" >&2
        return 125
      fi
      clear_active_runner
    elif ! active_runner_matches "$ACTIVE_RUNNER_PID"; then
      RUNNER_CLEANUP_FAILED=1
      RUNNER_WAIT_IN_PROGRESS=0
      echo "runner wait後もactive runnerが生存しておりidentityが一致しません(status=$status)。" >&2
      return 125
    fi
    RUNNER_WAIT_COMPLETED=0
    local interrupted_runner_status=0
    terminate_active_runner "$ACTIVE_RUNNER_PID" || interrupted_runner_status=$?
    RUNNER_WAIT_IN_PROGRESS=0
    if [[ "$interrupted_runner_status" -ne 0 ]]; then
      RUNNER_CLEANUP_FAILED=1
      echo "signalで中断されたrunner waitの再回収に失敗しました(status=$interrupted_runner_status)。" >&2
      return 125
    fi
    if [[ -n "$PENDING_GUARD_SIGNAL" ]]; then
      local interrupted_pending_code="$PENDING_GUARD_EXIT_CODE"
      PENDING_GUARD_SIGNAL=""
      PENDING_GUARD_EXIT_CODE=""
      exit "$interrupted_pending_code"
    fi
    status=143
  fi
  RUNNER_WAIT_COMPLETED_STATUS="$status"
  RUNNER_WAIT_COMPLETED=1
  if [[ "$status" -eq 125 || "$status" -eq 137 || "$status" -eq 127 ]]; then
    RUNNER_CLEANUP_FAILED=1
    status=125
    echo "title visual QA guardの${label}がrunner cleanup不成立(status=125)を返しました。run root cleanupを保留します。" >&2
  fi
  if ! terminate_active_runner_descendants; then
    RUNNER_CLEANUP_FAILED=1
    echo "runner wait完了後のregistered descendant cleanupが不成立です。" >&2
    return 125
  fi
  if ! test_barrier_wait after_wait; then
    RUNNER_CLEANUP_FAILED=1
    echo "runner wait後境界のtest barrier cleanupが不成立です。" >&2
    return 125
  fi
  RUNNER_WAIT_IN_PROGRESS=0
  if [[ -n "$PENDING_GUARD_SIGNAL" ]]; then
    local pending_signal_after_wait="$PENDING_GUARD_SIGNAL"
    local pending_exit_code_after_wait="$PENDING_GUARD_EXIT_CODE"
    PENDING_GUARD_SIGNAL=""
    PENDING_GUARD_EXIT_CODE=""
    if [[ "$RUNNER_CLEANUP_FAILED" == "1" ]]; then
      RUNNER_CLEANUP_FAILED=1
      echo "runner wait後のpending signal処理前にrunner cleanup不成立を検知しました(status=$status)。" >&2
      exit 125
    fi
    handle_guard_signal "$pending_signal_after_wait" "$pending_exit_code_after_wait"
  fi
  clear_active_runner
  if [[ "$status" -ne 0 ]]; then
    echo "title visual QA guardの${label}が失敗しました: status=$status" >&2
    if [[ -f "$log_path" && ! -L "$log_path" ]]; then
      cat "$log_path" >&2
    fi
    return "$status"
  fi
}

PROJECT_ROOT="$RUN_ROOT/project"
IMPORT_HOME="$RUN_ROOT/import_home"
SMOKE_HOME="$RUN_ROOT/smoke_home"
DIRECT_HOME="$RUN_ROOT/direct_home"
NESTED_HOME="$RUN_ROOT/nested_home"
NESTED_TARGET="$RUN_ROOT/nested_target"
DIRECT_SYMLINK_HOME="$RUN_ROOT/direct_symlink_home"
mkdir -p "$IMPORT_HOME" "$SMOKE_HOME" "$DIRECT_HOME" "$NESTED_HOME" "$NESTED_TARGET" "$RUN_ROOT/Library/Application Support"

if ! command -v rsync >/dev/null 2>&1; then
  echo "run固有project rootの作成にrsyncが必要です。" >&2
  exit 1
fi
mkdir -p "$PROJECT_ROOT/src" "$PROJECT_ROOT/tools" \
  "$PROJECT_ROOT/assets/showcase/title" "$PROJECT_ROOT/assets/showcase/common" \
  "$PROJECT_ROOT/assets/fonts" "$PROJECT_ROOT/assets/product"
cp "$ROOT/project.godot" "$PROJECT_ROOT/project.godot"
rsync -a "$ROOT/src/" "$PROJECT_ROOT/src/"
cp "$ROOT/tools/title_preview.gd" "$ROOT/tools/title_preview.tscn" \
  "$ROOT/tools/title_preview_guard_smoke.gd" "$ROOT/tools/title_preview_guard_smoke.tscn" \
  "$PROJECT_ROOT/tools/"
rsync -a "$ROOT/assets/showcase/title/" "$PROJECT_ROOT/assets/showcase/title/"
rsync -a "$ROOT/assets/showcase/common/" "$PROJECT_ROOT/assets/showcase/common/"
rsync -a "$ROOT/assets/fonts/line_seed/" "$PROJECT_ROOT/assets/fonts/line_seed/"
rsync -a "$ROOT/assets/product/" "$PROJECT_ROOT/assets/product/"

run_bounded "import" "$RUN_ROOT/logs/import.log" \
  env HOME="$IMPORT_HOME" TMPDIR="$RUN_ROOT/tmp" TSURI_GODOT_HOME="$IMPORT_HOME" \
  "$GODOT" --headless --editor --path "$PROJECT_ROOT" --import --quit

run_bounded "guard smoke" "$RUN_ROOT/logs/guard-smoke.log" \
  env HOME="$SMOKE_HOME" TMPDIR="$RUN_ROOT/tmp" TSURI_GODOT_HOME="$SMOKE_HOME" \
  "$GODOT" --headless --path "$PROJECT_ROOT" "res://tools/title_preview_guard_smoke.tscn"

ARTIFACT_DIR="$DIRECT_HOME/Library/Application Support/tsuri_quest_umi/slots/1"
mkdir -p "$ARTIFACT_DIR" "$DIRECT_HOME/Library/Application Support/tsuri_quest_umi/shader_cache"
printf '%s' '{"version":1,"money":111}' >"$ARTIFACT_DIR/tsuri_quest_save.json"
printf '%s' '{"version":1,"money":222}' >"$ARTIFACT_DIR/tsuri_quest_save.json.bak"
printf '%s' '{"version":1,"money":333}' >"$ARTIFACT_DIR/tsuri_quest_save.json.tmp"
hash_artifacts() {
  shasum -a 256 \
    "$ARTIFACT_DIR/tsuri_quest_save.json" \
    "$ARTIFACT_DIR/tsuri_quest_save.json.bak" \
    "$ARTIFACT_DIR/tsuri_quest_save.json.tmp"
}
HASHES_BEFORE="$(hash_artifacts)"

run_bounded "direct normal preview" "$RUN_ROOT/logs/direct-normal.log" \
  env TSURI_QA_SANDBOX=1 TSURI_QA_DETERMINISTIC=1 \
  TSURI_TITLE_PREVIEW_OUT="$RUN_ROOT/outputs/direct_normal.png" \
  HOME="$DIRECT_HOME" TMPDIR="$RUN_ROOT/tmp" \
  "$GODOT" --path "$PROJECT_ROOT" "res://tools/title_preview.tscn"
if [[ "$(hash_artifacts)" != "$HASHES_BEFORE" ]]; then
  echo "direct normal previewがsave artifactを変更しました。" >&2
  exit 1
fi

mkdir -p "$NESTED_HOME/Library/Application Support" "$NESTED_TARGET/slots/1"
printf '%s' '{"version":1,"money":444}' >"$NESTED_TARGET/slots/1/tsuri_quest_save.json"
NESTED_HASH_BEFORE="$(shasum -a 256 "$NESTED_TARGET/slots/1/tsuri_quest_save.json")"
ln -s -- "$NESTED_TARGET" "$NESTED_HOME/Library/Application Support/tsuri_quest_umi"
if run_bounded "nested symlink preview" "$RUN_ROOT/logs/nested-symlink.log" \
  env TSURI_QA_SANDBOX=1 TSURI_QA_DETERMINISTIC=1 TSURI_TITLE_PREVIEW_MODE=invalid_artifact \
  TSURI_TITLE_PREVIEW_ALLOW_MUTATION=1 TSURI_TITLE_PREVIEW_OUT="$RUN_ROOT/outputs/nested_invalid.png" \
  HOME="$NESTED_HOME" TMPDIR="$RUN_ROOT/tmp" \
  "$GODOT" --path "$PROJECT_ROOT" "res://tools/title_preview.tscn"; then
  echo "nested symlinkを含むinvalid previewが成功しました。" >&2
  exit 1
fi
if [[ "$(shasum -a 256 "$NESTED_TARGET/slots/1/tsuri_quest_save.json")" != "$NESTED_HASH_BEFORE" ]]; then
  echo "nested symlink拒否時に外部artifactが変更されました。" >&2
  exit 1
fi

if run_bounded "direct invalid preview" "$RUN_ROOT/logs/direct-invalid.log" \
  env TSURI_QA_SANDBOX=1 TSURI_QA_DETERMINISTIC=1 TSURI_TITLE_PREVIEW_MODE=invalid_artifact \
  TSURI_TITLE_PREVIEW_OUT="$RUN_ROOT/outputs/direct_invalid.png" \
  HOME="$DIRECT_HOME" TMPDIR="$RUN_ROOT/tmp" \
  "$GODOT" --path "$PROJECT_ROOT" "res://tools/title_preview.tscn"; then
  echo "mutation sentinelなしのinvalid previewが成功しました。" >&2
  exit 1
fi
if [[ "$(hash_artifacts)" != "$HASHES_BEFORE" ]]; then
  echo "拒否されたinvalid previewがsave artifactを変更しました。" >&2
  exit 1
fi

ln -s -- "$DIRECT_HOME" "$DIRECT_SYMLINK_HOME"
if run_bounded "HOME symlink preview" "$RUN_ROOT/logs/home-symlink.log" \
  env TSURI_QA_SANDBOX=1 TSURI_QA_DETERMINISTIC=1 TSURI_TITLE_PREVIEW_MODE=invalid_artifact \
  TSURI_TITLE_PREVIEW_ALLOW_MUTATION=1 TSURI_TITLE_PREVIEW_OUT="$RUN_ROOT/outputs/home_symlink_invalid.png" \
  HOME="$DIRECT_SYMLINK_HOME" TMPDIR="$RUN_ROOT/tmp" \
  "$GODOT" --path "$PROJECT_ROOT" "res://tools/title_preview.tscn"; then
  echo "symlink HOMEのinvalid previewが成功しました。" >&2
  exit 1
fi
if [[ "$(hash_artifacts)" != "$HASHES_BEFORE" ]]; then
  echo "symlink HOME拒否時にsave artifactが変更されました。" >&2
  exit 1
fi

echo "title visual QA HOME guard check passed."
