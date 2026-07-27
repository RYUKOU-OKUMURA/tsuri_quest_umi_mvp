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
[[ -d "$PRIVATE_TMP" && ! -L "$PRIVATE_TMP" ]]

RUN_ROOT=""
RUN_ROOT_ID=""
SYMLINK_PATH=""
SYMLINK_PATH_ID=""
SYMLINK_BOOTSTRAP_ID=""
SYMLINK_PATH_TARGET=""
ACTIVE_RUNNER_PID=""
ACTIVE_RUNNER_START_IDENTITY=""
ACTIVE_RUNNER_COMMAND=""
ACTIVE_RUNNER_PARENT_PID=""
ACTIVE_RUNNER_PROCESS_GROUP=""
RUNNER_SPAWN_IN_PROGRESS=0
PENDING_GUARD_SIGNAL=""
PENDING_GUARD_EXIT_CODE=""
GUARD_INITIALIZATION_IN_PROGRESS=1
RUNNER_CLEANUP_FAILED=0
TEST_HOOK_DIR_ID=""
TEST_HOOK_PARENT_ID=""
TEST_HOOK_PARENT_NAME=""
TEST_HOOK_NAME=""
TEST_BARRIER_READY_ID=""
TEST_BARRIER_RELEASE_ID=""
TEST_SIGNAL_MARKER_ID=""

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
    return 1
  fi
  local parent actual_identity
  parent="$(dirname "$target")"
  if [[ "$parent" != "$PRIVATE_TMP" ]]; then
    echo "run rootの実parentが/private/tmpではありません: $target" >&2
    return 1
  fi
  actual_identity="$(path_identity "$target")"
  if [[ "$actual_identity" != "$expected_identity" ]]; then
    echo "run rootのinode差し替えを検出したためcleanupを拒否しました: $target" >&2
    return 1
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
  [[ -n "$process_id" ]] || return 0
  if [[ "$process_id" != "$ACTIVE_RUNNER_PID" ]]; then
    echo "active runnerのPID照合に失敗したためsignalを拒否しました: $process_id" >&2
    RUNNER_CLEANUP_FAILED=1
    return 125
  fi
  if kill -0 "$process_id" 2>/dev/null; then
    if ! active_runner_matches "$process_id"; then
      echo "active runnerのstart identity/command/PPID/PGID照合に失敗したためsignalを拒否しました: $process_id" >&2
      RUNNER_CLEANUP_FAILED=1
      return 125
    fi
    kill -TERM "$process_id" 2>/dev/null || true
    local attempt=0
    local identity_changed=0
    local forced_kill=0
    local process_gone=0
    while (( attempt < REAP_WAIT_ATTEMPTS )); do
      if ! kill -0 "$process_id" 2>/dev/null; then
        process_gone=1
        break
      fi
      if [[ -z "$(process_start_identity "$process_id" 2>/dev/null || true)" ]]; then
        process_gone=1
        break
      fi
      if ! active_runner_matches "$process_id"; then
        if [[ -z "$(process_start_identity "$process_id" 2>/dev/null || true)" ]]; then
          process_gone=1
          break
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
  local wait_status=0
  if wait "$process_id" 2>/dev/null; then
    wait_status=0
  else
    wait_status=$?
  fi
  clear_active_runner
  case "$wait_status" in
    0|129|130|143)
      if [[ "$forced_kill" == "1" ]]; then
        RUNNER_CLEANUP_FAILED=1
        return 125
      fi
      ;;
    *)
      RUNNER_CLEANUP_FAILED=1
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

process_start_identity() {
  ps -ww -p "$1" -o lstart= | sed 's/^[[:space:]]*//'
}

process_command() {
  ps -ww -p "$1" -o command= | sed 's/^[[:space:]]*//'
}

process_parent_pid() {
  ps -ww -p "$1" -o ppid= | tr -d '[:space:]'
}

process_group_id() {
  ps -ww -p "$1" -o pgid= | tr -d '[:space:]'
}

process_state() {
  ps -ww -p "$1" -o state= | tr -d '[:space:]'
}

test_hook_validate() {
  if [[ -z "$TEST_MODE" ]]; then
    if [[ "$TEST_HOOK_DIR" != "" || "$TEST_BARRIER_KIND" != "none" ]]; then
      return 1
    fi
    return 0
  fi
  if [[ "$TEST_MODE" != "contract" || ( "$TEST_BARRIER_KIND" != "init" && "$TEST_BARRIER_KIND" != "spawn" && "$TEST_BARRIER_KIND" != "none" ) ]]; then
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
            entry_stat = os.stat(entry_name, dir_fd=directory_fd, follow_symlinks=False)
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
  local ready_name="${actual_kind}.ready"
  local release_name="${actual_kind}.release"
  if ! TEST_BARRIER_READY_ID="$(test_hook_create_entry "$ready_name")"; then
    return 125
  fi
  while ! TEST_BARRIER_RELEASE_ID="$(test_hook_entry_identity "$release_name")"; do
    if ! test_hook_entry_identity "$ready_name" "$TEST_BARRIER_READY_ID" >/dev/null; then
      return 125
    fi
    sleep 0.02
  done
  if ! test_hook_entry_identity "$ready_name" "$TEST_BARRIER_READY_ID" >/dev/null; then
    return 125
  fi
}

record_active_runner() {
  local attempt=0
  local start_identity command parent_pid process_group
  while (( attempt < 50 )); do
    start_identity="$(process_start_identity "$ACTIVE_RUNNER_PID" 2>/dev/null || true)"
    command="$(process_command "$ACTIVE_RUNNER_PID" 2>/dev/null || true)"
    parent_pid="$(process_parent_pid "$ACTIVE_RUNNER_PID" 2>/dev/null || true)"
    process_group="$(process_group_id "$ACTIVE_RUNNER_PID" 2>/dev/null || true)"
    if [[ -n "$start_identity" && -n "$command" && "$parent_pid" == "$$" && -n "$process_group" ]]; then
      ACTIVE_RUNNER_START_IDENTITY="$start_identity"
      ACTIVE_RUNNER_COMMAND="$command"
      ACTIVE_RUNNER_PARENT_PID="$parent_pid"
      ACTIVE_RUNNER_PROCESS_GROUP="$process_group"
      return 0
    fi
    sleep 0.02
    ((attempt += 1))
  done
  echo "active runnerの起動identity取得が期限内に完了しませんでした: pid=$ACTIVE_RUNNER_PID start=$(process_start_identity "$ACTIVE_RUNNER_PID" 2>/dev/null || true) command=$(process_command "$ACTIVE_RUNNER_PID" 2>/dev/null || true) ppid=$(process_parent_pid "$ACTIVE_RUNNER_PID" 2>/dev/null || true) self=$$ pgid=$(process_group_id "$ACTIVE_RUNNER_PID" 2>/dev/null || true)" >&2
  return 1
}

active_runner_matches() {
  local process_id="$1"
  [[ -n "$process_id" && "$process_id" == "$ACTIVE_RUNNER_PID" ]]
  [[ "$(process_start_identity "$process_id")" == "$ACTIVE_RUNNER_START_IDENTITY" ]]
  [[ "$(process_command "$process_id")" == "$ACTIVE_RUNNER_COMMAND" ]]
  [[ "$(process_parent_pid "$process_id")" == "$ACTIVE_RUNNER_PARENT_PID" ]]
  [[ "$(process_group_id "$process_id")" == "$ACTIVE_RUNNER_PROCESS_GROUP" ]]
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
  local runner_status=0
  terminate_active_runner "$ACTIVE_RUNNER_PID" || runner_status=$?
  if [[ "$runner_status" -ne 0 ]]; then
    echo "${signal_name}受信時のactive runner cleanupが未完了またはidentity不一致でした(status=$runner_status)。" >&2
    RUNNER_CLEANUP_FAILED=1
    exit 125
  fi
  exit "$exit_code"
}

trap cleanup_guard EXIT
trap 'handle_guard_signal HUP 129' HUP
trap 'handle_guard_signal INT 130' INT
trap 'handle_guard_signal TERM 143' TERM

RUN_ROOT="$(mktemp -d "$PRIVATE_TMP/${RUN_PREFIX}.XXXXXX")"
RUN_ROOT_ID="$(path_identity "$RUN_ROOT")"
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

if ! test_hook_validate; then
  echo "contract test hookのscope/owner/事前状態が不正です。" >&2
  exit 2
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
  RUNNER_SPAWN_IN_PROGRESS=1
  python3 "$COMMAND_RUNNER" run \
    --timeout-seconds "$COMMAND_TIMEOUT_SECONDS" \
    --term-grace-seconds "$TERM_GRACE_SECONDS" \
    --log "$log_path" -- "$@" &
  ACTIVE_RUNNER_PID=$!
  if ! test_barrier_wait spawn; then
    RUNNER_SPAWN_IN_PROGRESS=0
    RUNNER_CLEANUP_FAILED=1
    echo "runner spawn境界のtest barrier cleanupが不成立です。" >&2
    return 125
  fi
  if ! record_active_runner; then
    RUNNER_SPAWN_IN_PROGRESS=0
    echo "active runnerの起動identityを取得できませんでした。" >&2
    local identity_status=125
    if wait "$ACTIVE_RUNNER_PID"; then
      identity_status=125
    else
      identity_status=$?
    fi
    clear_active_runner
    if [[ -n "$PENDING_GUARD_SIGNAL" ]]; then
      local pending_exit_code="$PENDING_GUARD_EXIT_CODE"
      PENDING_GUARD_SIGNAL=""
      PENDING_GUARD_EXIT_CODE=""
      if [[ "$identity_status" -eq "$pending_exit_code" ]]; then
        exit "$pending_exit_code"
      fi
      RUNNER_CLEANUP_FAILED=1
      echo "pending signalを処理できるactive runner identityがないためrc=125でcleanupを保留します。" >&2
      exit 125
    fi
    RUNNER_CLEANUP_FAILED=1
    return "$identity_status"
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
  if wait "$ACTIVE_RUNNER_PID"; then
    status=0
  else
    status=$?
  fi
  clear_active_runner
  if [[ "$status" -eq 125 || "$status" -eq 137 || "$status" -eq 127 ]]; then
    RUNNER_CLEANUP_FAILED=1
    status=125
    echo "title visual QA guardの${label}がrunner cleanup不成立(status=125)を返しました。run root cleanupを保留します。" >&2
  fi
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
