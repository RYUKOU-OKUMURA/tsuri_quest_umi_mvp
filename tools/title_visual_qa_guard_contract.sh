#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GUARD="$ROOT/tools/title_visual_qa_guard_check.sh"
PRIVATE_TMP="/private/tmp"
CONTRACT_ROOT=""
FAKE_GODOT=""
EVENT_LOG=""
CONTRACT_ROOT_ID=""
CONTRACT_INITIALIZATION_IN_PROGRESS=1
PENDING_CONTRACT_SIGNAL=""
REGISTRY_COMMIT_IN_PROGRESS=0
REGISTRY_BARRIER_DIR="${TSURI_TITLE_GUARD_CONTRACT_REGISTRY_BARRIER_DIR:-}"
REGISTRY_BARRIER_PARENT_ID=""
REGISTRY_BARRIER_ID=""
UNTRACKED_TEST_PID=""
TEST_PID_IDENTITY_DIAGNOSTIC_EMITTED=0
HANG_PID_PATH=""
HANG_SWAP_TARGET=""
HANG_SWAP_TARGET_ID=""
ACTIVE_TEST_PIDS=()
ACTIVE_TEST_START_IDENTITIES=()
ACTIVE_TEST_COMMANDS=()
ACTIVE_TEST_PARENT_PIDS=()
ACTIVE_TEST_PROCESS_GROUPS=()
ACTIVE_TEST_LABELS=()
CONTRACT_REAP_WAIT_ATTEMPTS=800
REGISTRY_BARRIER_WAIT_ATTEMPTS=1500
PENDING_WAIT_BARRIER_ATTEMPTS=1500
PENDING_WAIT_EXEC_REFRESH_ATTEMPTS=150

assert_runner_exit_policy_contract() {
  local runner_source="$ROOT/tools/export_command_runner.py"
  local export_source="$ROOT/tools/export_launch_verify.sh"
  if ! grep -Fq 'DEFAULT_SURVIVOR_EXIT_POLICY = "strict"' "$runner_source" \
    || ! grep -Fq 'PRESERVE_SURVIVOR_EXIT_POLICY = "preserve-original-on-verified-cleanup"' "$runner_source" \
    || ! grep -Fq 'unknown survivor exit policy' "$runner_source"; then
    echo "runnerのstrict default/verified policy/unknown拒否契約がありません。" >&2
    exit 125
  fi
  if ! grep -Fq -- '--survivor-exit-policy preserve-original-on-verified-cleanup' "$GUARD"; then
    echo "title guardのverified cleanup opt-inがありません。" >&2
    exit 125
  fi
  if grep -Fq -- '--survivor-exit-policy' "$export_source"; then
    echo "通常export consumerがsurvivor exit policyをopt-inしています。" >&2
    exit 125
  fi
}

assert_runner_exit_policy_contract

path_identity() {
  local target="$1"
  if [[ "$(uname -s)" == "Darwin" ]]; then
    stat -f '%d:%i' "$target"
  else
    stat -c '%d:%i' "$target"
  fi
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
  ps -ww -p "$1" -o state= | tr -d '[:space:]'
}

create_hook_dir() {
  mktemp -d "$CONTRACT_ROOT/tsuri_title_guard_hook.XXXXXX"
}

create_hook_entry() {
  local hook_dir="$1"
  local entry_name="$2"
  python3 - "$hook_dir" "$entry_name" <<'PY'
import os
import stat
import sys

hook_dir, entry_name = sys.argv[1:]
if "/" in entry_name or entry_name in ("", ".", ".."):
    raise SystemExit("invalid hook entry name")
directory_flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
directory_fd = os.open(hook_dir, directory_flags)
try:
    entry_flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
    entry_fd = os.open(entry_name, entry_flags, 0o600, dir_fd=directory_fd)
    try:
        entry_stat = os.fstat(entry_fd)
        if entry_stat.st_uid != os.getuid() or not stat.S_ISREG(entry_stat.st_mode):
            raise SystemExit("hook entry owner/type mismatch")
    finally:
        os.close(entry_fd)
finally:
    os.close(directory_fd)
PY
}

registry_barrier_validate() {
  if [[ -z "$REGISTRY_BARRIER_DIR" ]]; then
    return 1
  fi
  if ! IFS='|' read -r REGISTRY_BARRIER_PARENT_ID REGISTRY_BARRIER_ID < <(python3 - "$PRIVATE_TMP" "$REGISTRY_BARRIER_DIR" <<'PY'
import os
import sys

private_tmp, barrier_path = sys.argv[1:]
if not os.path.isabs(barrier_path):
    raise SystemExit("registry barrier must be absolute")
parent_path, barrier_name = os.path.split(barrier_path.rstrip("/"))
parent_name = os.path.basename(parent_path)
if not parent_name.startswith("tsuri_title_guard_contract.") or not barrier_name.startswith("registry_commit_barrier."):
    raise SystemExit("registry barrier scope mismatch")
flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
private_fd = os.open(private_tmp, flags)
try:
    parent_fd = os.open(parent_name, flags, dir_fd=private_fd)
    try:
        parent_stat = os.fstat(parent_fd)
        if parent_stat.st_uid != os.getuid():
            raise SystemExit("registry barrier parent owner mismatch")
        barrier_fd = os.open(barrier_name, flags, dir_fd=parent_fd)
        try:
            barrier_stat = os.fstat(barrier_fd)
            if barrier_stat.st_uid != os.getuid():
                raise SystemExit("registry barrier owner mismatch")
            print(f"{parent_stat.st_dev}:{parent_stat.st_ino}|{barrier_stat.st_dev}:{barrier_stat.st_ino}")
        finally:
            os.close(barrier_fd)
    finally:
        os.close(parent_fd)
finally:
    os.close(private_fd)
PY
  ); then
    return 125
  fi
  if [[ -z "$REGISTRY_BARRIER_PARENT_ID" || -z "$REGISTRY_BARRIER_ID" ]]; then
    return 125
  fi
}

registry_barrier_create_entry() {
  local entry_name="$1"
  if ! registry_barrier_validate; then
    return 125
  fi
  python3 - "$PRIVATE_TMP" "$REGISTRY_BARRIER_DIR" "$REGISTRY_BARRIER_PARENT_ID" "$REGISTRY_BARRIER_ID" "$entry_name" <<'PY'
import os
import stat
import sys

private_tmp, barrier_path, parent_identity, barrier_identity, entry_name = sys.argv[1:]
if "/" in entry_name or entry_name in ("", ".", ".."):
    raise SystemExit("invalid registry barrier entry")
parent_path, barrier_name = os.path.split(barrier_path.rstrip("/"))
parent_name = os.path.basename(parent_path)
expected_parent = tuple(int(part) for part in parent_identity.split(":", 1))
expected_barrier = tuple(int(part) for part in barrier_identity.split(":", 1))
flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
private_fd = os.open(private_tmp, flags)
try:
    parent_fd = os.open(parent_name, flags, dir_fd=private_fd)
    try:
        parent_stat = os.fstat(parent_fd)
        if (parent_stat.st_dev, parent_stat.st_ino) != expected_parent:
            raise SystemExit("registry barrier parent identity changed")
        barrier_fd = os.open(barrier_name, flags, dir_fd=parent_fd)
        try:
            barrier_stat = os.fstat(barrier_fd)
            if (barrier_stat.st_dev, barrier_stat.st_ino) != expected_barrier:
                raise SystemExit("registry barrier identity changed")
            entry_fd = os.open(entry_name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600, dir_fd=barrier_fd)
            try:
                entry_stat = os.fstat(entry_fd)
                if entry_stat.st_uid != os.getuid() or not stat.S_ISREG(entry_stat.st_mode):
                    raise SystemExit("registry barrier entry owner/type mismatch")
                print(f"{entry_stat.st_dev}:{entry_stat.st_ino}")
            finally:
                os.close(entry_fd)
        finally:
            os.close(barrier_fd)
    finally:
        os.close(parent_fd)
finally:
    os.close(private_fd)
PY
}

registry_barrier_entry_exists() {
  local entry_name="$1"
  if ! registry_barrier_validate; then
    return 125
  fi
  python3 - "$PRIVATE_TMP" "$REGISTRY_BARRIER_DIR" "$REGISTRY_BARRIER_PARENT_ID" "$REGISTRY_BARRIER_ID" "$entry_name" <<'PY'
import os
import stat
import sys

private_tmp, barrier_path, parent_identity, barrier_identity, entry_name = sys.argv[1:]
if "/" in entry_name or entry_name in ("", ".", ".."):
    raise SystemExit("invalid registry barrier entry")
parent_path, barrier_name = os.path.split(barrier_path.rstrip("/"))
parent_name = os.path.basename(parent_path)
expected_parent = tuple(int(part) for part in parent_identity.split(":", 1))
expected_barrier = tuple(int(part) for part in barrier_identity.split(":", 1))
flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
private_fd = os.open(private_tmp, flags)
try:
    parent_fd = os.open(parent_name, flags, dir_fd=private_fd)
    try:
        parent_stat = os.fstat(parent_fd)
        if (parent_stat.st_dev, parent_stat.st_ino) != expected_parent:
            raise SystemExit("registry barrier parent identity changed")
        barrier_fd = os.open(barrier_name, flags, dir_fd=parent_fd)
        try:
            barrier_stat = os.fstat(barrier_fd)
            if (barrier_stat.st_dev, barrier_stat.st_ino) != expected_barrier:
                raise SystemExit("registry barrier identity changed")
            entry_stat = os.stat(entry_name, dir_fd=barrier_fd, follow_symlinks=False)
            if entry_stat.st_uid != os.getuid() or not stat.S_ISREG(entry_stat.st_mode):
                raise SystemExit("registry barrier entry owner/type mismatch")
        finally:
            os.close(barrier_fd)
    finally:
        os.close(parent_fd)
finally:
    os.close(private_fd)
PY
}

registry_commit_barrier_wait() {
  if [[ -z "$REGISTRY_BARRIER_DIR" ]]; then
    return 0
  fi
  if ! registry_barrier_create_entry registry.ready >/dev/null; then
    return 125
  fi
  local wait_attempt=0
  local barrier_status=0
  while :; do
    if registry_barrier_entry_exists registry.release >/dev/null 2>&1; then
      break
    fi
    barrier_status=$?
    if [[ "$barrier_status" -eq 125 ]]; then
      echo "registry commit barrierのrelease identity検証に失敗しました。" >&2
      return 125
    fi
    ((wait_attempt += 1))
    if (( wait_attempt >= REGISTRY_BARRIER_WAIT_ATTEMPTS )); then
      echo "registry commit barrierのrelease待ちが期限切れになりました。" >&2
      return 125
    fi
    sleep 0.02
  done
  return 0
}

register_test_pid() {
  local process_id="$1"
  local label="${2:-contract-child}"
  local start_identity command parent_pid process_group pending_code existing_index identity_attempt
  local settled_start settled_command settled_parent settled_group
  for existing_index in "${!ACTIVE_TEST_PIDS[@]}"; do
    if [[ "${ACTIVE_TEST_PIDS[$existing_index]}" == "$process_id" ]]; then
      if ! test_pid_matches "$existing_index"; then
        return 125
      fi
      return 0
    fi
  done
  REGISTRY_COMMIT_IN_PROGRESS=1
  start_identity=""
  command=""
  parent_pid=""
  process_group=""
  for (( identity_attempt = 0; identity_attempt < 100; identity_attempt += 1 )); do
    local first_start first_command first_parent first_group
    first_start="$(process_start_identity "$process_id" 2>/dev/null || true)"
    first_command="$(process_command "$process_id" 2>/dev/null || true)"
    first_parent="$(process_parent_pid "$process_id" 2>/dev/null || true)"
    first_group="$(process_group_id "$process_id" 2>/dev/null || true)"
    if [[ -n "$first_start" && -n "$first_command" && -n "$first_parent" && -n "$first_group" ]]; then
      sleep 0.02
      settled_start="$(process_start_identity "$process_id" 2>/dev/null || true)"
      settled_command="$(process_command "$process_id" 2>/dev/null || true)"
      settled_parent="$(process_parent_pid "$process_id" 2>/dev/null || true)"
      settled_group="$(process_group_id "$process_id" 2>/dev/null || true)"
      if [[ -n "$settled_start" && -n "$settled_command" && "$settled_parent" == "$first_parent" && "$settled_group" == "$first_group" && "$settled_start" == "$first_start" ]]; then
        start_identity="$settled_start"
        command="$settled_command"
        parent_pid="$settled_parent"
        process_group="$settled_group"
        break
      fi
    fi
    sleep 0.02
  done
  if [[ -z "$start_identity" || -z "$command" || -z "$parent_pid" || -z "$process_group" ]]; then
    UNTRACKED_TEST_PID="$process_id"
    REGISTRY_COMMIT_IN_PROGRESS=0
    if [[ -n "$PENDING_CONTRACT_SIGNAL" ]]; then
      pending_code="$PENDING_CONTRACT_SIGNAL"
      PENDING_CONTRACT_SIGNAL=""
      handle_contract_signal "$pending_code"
    fi
    return 1
  fi
  if ! registry_commit_barrier_wait; then
    UNTRACKED_TEST_PID="$process_id"
    REGISTRY_COMMIT_IN_PROGRESS=0
    return 125
  fi
  ACTIVE_TEST_PIDS+=("$process_id")
  ACTIVE_TEST_START_IDENTITIES+=("$start_identity")
  ACTIVE_TEST_COMMANDS+=("$command")
  ACTIVE_TEST_PARENT_PIDS+=("$parent_pid")
  ACTIVE_TEST_PROCESS_GROUPS+=("$process_group")
  ACTIVE_TEST_LABELS+=("$label")
  REGISTRY_COMMIT_IN_PROGRESS=0
  if [[ -n "$PENDING_CONTRACT_SIGNAL" ]]; then
    pending_code="$PENDING_CONTRACT_SIGNAL"
    PENDING_CONTRACT_SIGNAL=""
    handle_contract_signal "$pending_code"
  fi
  return 0
}

test_pid_matches() {
  local index="$1"
  local count="${#ACTIVE_TEST_PIDS[@]}"
  if [[ ! "$index" =~ ^[0-9]+$ || "$index" -ge "$count" ]]; then
    return 1
  fi
  local process_id="${ACTIVE_TEST_PIDS[$index]}"
  local current_parent current_state
  if [[ -z "$process_id" ]]; then
    return 1
  fi
  if [[ "$(process_start_identity "$process_id")" != "${ACTIVE_TEST_START_IDENTITIES[$index]}" ]]; then
    return 1
  fi
  current_state="$(process_state "$process_id" 2>/dev/null || true)"
  if [[ "$current_state" == Z* ]]; then
    current_parent="$(process_parent_pid "$process_id")"
    if [[ "$current_parent" != "${ACTIVE_TEST_PARENT_PIDS[$index]}" ]]; then
      if [[ "$current_parent" != "1" ]] || kill -0 "${ACTIVE_TEST_PARENT_PIDS[$index]}" 2>/dev/null; then
        return 1
      fi
    fi
    if [[ "$(process_group_id "$process_id")" != "${ACTIVE_TEST_PROCESS_GROUPS[$index]}" ]]; then
      return 1
    fi
    return 0
  fi
  if [[ "$(process_command "$process_id")" != "${ACTIVE_TEST_COMMANDS[$index]}" ]]; then
    return 1
  fi
  current_parent="$(process_parent_pid "$process_id")"
  if [[ "$current_parent" != "${ACTIVE_TEST_PARENT_PIDS[$index]}" ]]; then
    if [[ "$current_parent" != "1" ]] || kill -0 "${ACTIVE_TEST_PARENT_PIDS[$index]}" 2>/dev/null; then
      return 1
    fi
  fi
  if [[ "$(process_group_id "$process_id")" != "${ACTIVE_TEST_PROCESS_GROUPS[$index]}" ]]; then
    return 1
  fi
  return 0
}

diagnose_test_pid_identity() {
  local index="$1"
  local process_id="${ACTIVE_TEST_PIDS[$index]:-}"
  local current_start current_command current_parent current_group current_state
  current_start="$(process_start_identity "$process_id" 2>/dev/null || true)"
  current_command="$(process_command "$process_id" 2>/dev/null || true)"
  current_parent="$(process_parent_pid "$process_id" 2>/dev/null || true)"
  current_group="$(process_group_id "$process_id" 2>/dev/null || true)"
  current_state="$(process_state "$process_id" 2>/dev/null || true)"
  echo "contract child identity診断: label=${ACTIVE_TEST_LABELS[$index]:-contract-child} pid=$process_id saved_start=${ACTIVE_TEST_START_IDENTITIES[$index]:-} current_start=$current_start saved_command=${ACTIVE_TEST_COMMANDS[$index]:-} current_command=$current_command saved_ppid=${ACTIVE_TEST_PARENT_PIDS[$index]:-} current_ppid=$current_parent saved_pgid=${ACTIVE_TEST_PROCESS_GROUPS[$index]:-} current_pgid=$current_group current_state=$current_state" >&2
}

refresh_test_pid_command() {
  local index="$1"
  local count="${#ACTIVE_TEST_PIDS[@]}"
  if [[ ! "$index" =~ ^[0-9]+$ || "$index" -ge "$count" ]]; then
    return 1
  fi
  local process_id="${ACTIVE_TEST_PIDS[$index]}"
  local start_identity parent_pid process_group command
  if [[ -z "$process_id" ]]; then
    return 1
  fi
  start_identity="$(process_start_identity "$process_id" 2>/dev/null || true)"
  parent_pid="$(process_parent_pid "$process_id" 2>/dev/null || true)"
  process_group="$(process_group_id "$process_id" 2>/dev/null || true)"
  command="$(process_command "$process_id" 2>/dev/null || true)"
  if [[ "$start_identity" != "${ACTIVE_TEST_START_IDENTITIES[$index]}" || \
    "$parent_pid" != "${ACTIVE_TEST_PARENT_PIDS[$index]}" || \
    "$process_group" != "${ACTIVE_TEST_PROCESS_GROUPS[$index]}" || \
    -z "$command" ]]; then
    return 125
  fi
  ACTIVE_TEST_COMMANDS[$index]="$command"
  return 0
}

refresh_guard_exec_command() {
  local index="$1"
  local count="${#ACTIVE_TEST_PIDS[@]}"
  if [[ ! "$index" =~ ^[0-9]+$ || "$index" -ge "$count" ]]; then
    return 1
  fi
  local process_id="${ACTIVE_TEST_PIDS[$index]}"
  local saved_start="${ACTIVE_TEST_START_IDENTITIES[$index]}"
  local saved_parent="${ACTIVE_TEST_PARENT_PIDS[$index]}"
  local saved_group="${ACTIVE_TEST_PROCESS_GROUPS[$index]}"
  local attempt
  local first_start first_parent first_group first_command
  local second_start second_parent second_group second_command
  for (( attempt = 0; attempt < PENDING_WAIT_EXEC_REFRESH_ATTEMPTS; attempt += 1 )); do
    first_start="$(process_start_identity "$process_id" 2>/dev/null || true)"
    first_parent="$(process_parent_pid "$process_id" 2>/dev/null || true)"
    first_group="$(process_group_id "$process_id" 2>/dev/null || true)"
    if [[ ( -n "$first_start" && "$first_start" != "$saved_start" ) ||
      ( -n "$first_parent" && "$first_parent" != "$saved_parent" ) ||
      ( -n "$first_group" && "$first_group" != "$saved_group" ) ]]; then
      return 125
    fi
    if [[ -z "$first_start" || -z "$first_parent" || -z "$first_group" ]]; then
      sleep 0.02
      continue
    fi
    first_command="$(process_command "$process_id" 2>/dev/null || true)"
    if [[ -z "$first_command" || "$first_command" == *"$SIGNAL_LAUNCHER"* || "$first_command" != *"$GUARD"* ]]; then
      sleep 0.02
      continue
    fi
    sleep 0.02
    second_start="$(process_start_identity "$process_id" 2>/dev/null || true)"
    second_parent="$(process_parent_pid "$process_id" 2>/dev/null || true)"
    second_group="$(process_group_id "$process_id" 2>/dev/null || true)"
    if [[ ( -n "$second_start" && "$second_start" != "$saved_start" ) ||
      ( -n "$second_parent" && "$second_parent" != "$saved_parent" ) ||
      ( -n "$second_group" && "$second_group" != "$saved_group" ) ]]; then
      return 125
    fi
    if [[ -z "$second_start" || -z "$second_parent" || -z "$second_group" ]]; then
      sleep 0.02
      continue
    fi
    second_command="$(process_command "$process_id" 2>/dev/null || true)"
    if [[ -n "$second_command" && "$second_command" == "$first_command" &&
      "$second_command" != *"$SIGNAL_LAUNCHER"* && "$second_command" == *"$GUARD"* ]]; then
      ACTIVE_TEST_COMMANDS[$index]="$second_command"
      return 0
    fi
  done
  echo "guardのlauncher exec後commandが期限内に安定しませんでした: pid=$process_id" >&2
  return 125
}

find_child_pid() {
  local parent_pid="$1"
  local command_fragment="$2"
  ps -ww -Ao pid=,ppid=,command= | awk -v parent="$parent_pid" -v fragment="$command_fragment" '$2 == parent && index($0, fragment) > 0 && first == "" {first=$1} END {if (first != "") print first}'
}

register_tree_pid() {
  local process_id="$1"
  local expected_parent="$2"
  local label="$3"
  local actual_parent
  if [[ -z "$process_id" || -z "$expected_parent" ]]; then
    echo "${label}のPID/expected parentが空です。" >&2
    return 1
  fi
  actual_parent="$(process_parent_pid "$process_id" 2>/dev/null || true)"
  if [[ "$actual_parent" != "$expected_parent" ]]; then
    echo "${label}のPPIDが変化しました: pid=$process_id expected=$expected_parent actual=$actual_parent" >&2
    return 125
  fi
  if ! register_test_pid "$process_id" "$label"; then
    echo "${label}のidentityをregistryへ登録できませんでした: $process_id" >&2
    return 125
  fi
}

register_guard_tree() {
  local guard_pid="$1"
  local pid_path="$2"
  local runner_pid fake_pid leaf_pid
  runner_pid="$(find_child_pid "$guard_pid" 'export_command_runner.py run')"
  if [[ -z "$runner_pid" ]]; then
    echo "guard直下のrunnerをregistryへ登録できませんでした。" >&2
    return 1
  fi
  if ! register_tree_pid "$runner_pid" "$guard_pid" runner; then
    return 125
  fi
  fake_pid="$(find_child_pid "$runner_pid" "$FAKE_GODOT")"
  if [[ -z "$fake_pid" ]]; then
    echo "runner直下のfake Godotをregistryへ登録できませんでした。" >&2
    return 1
  fi
  if ! register_tree_pid "$fake_pid" "$runner_pid" fake; then
    return 125
  fi
  leaf_pid="$(cat "$pid_path" 2>/dev/null || true)"
  if [[ -z "$leaf_pid" ]]; then
    echo "fake leaf PIDが空です。" >&2
    return 1
  fi
  if ! register_tree_pid "$leaf_pid" "$fake_pid" leaf; then
    return 125
  fi
  return 0
}

registry_has_live_processes() {
  local index process_id
  if ! registry_is_consistent; then
    return 125
  fi
  for index in "${!ACTIVE_TEST_PIDS[@]}"; do
    process_id="${ACTIVE_TEST_PIDS[$index]}"
    if kill -0 "$process_id" 2>/dev/null; then
      if [[ "$(process_state "$process_id" 2>/dev/null || true)" == Z* ]]; then
        if ! test_pid_matches "$index"; then
          return 125
        fi
        continue
      fi
      if ! test_pid_matches "$index"; then
        return 125
      fi
      return 0
    fi
  done
  return 1
}

clear_test_pids() {
  ACTIVE_TEST_PIDS=()
  ACTIVE_TEST_START_IDENTITIES=()
  ACTIVE_TEST_COMMANDS=()
  ACTIVE_TEST_PARENT_PIDS=()
  ACTIVE_TEST_PROCESS_GROUPS=()
  ACTIVE_TEST_LABELS=()
  UNTRACKED_TEST_PID=""
}

registry_is_consistent() {
  local count="${#ACTIVE_TEST_PIDS[@]}"
  if [[ "${#ACTIVE_TEST_START_IDENTITIES[@]}" -ne "$count" || \
    "${#ACTIVE_TEST_COMMANDS[@]}" -ne "$count" || \
    "${#ACTIVE_TEST_PARENT_PIDS[@]}" -ne "$count" || \
    "${#ACTIVE_TEST_PROCESS_GROUPS[@]}" -ne "$count" || \
    "${#ACTIVE_TEST_LABELS[@]}" -ne "$count" ]]; then
    return 1
  fi
  return 0
}

terminate_test_pids() {
  local status=0
  local index process_id attempt
  if [[ -n "$UNTRACKED_TEST_PID" ]]; then
    echo "contract PID registryにidentity未確認processがあるためsignal/cleanupを拒否しました: $UNTRACKED_TEST_PID" >&2
    return 125
  fi
  if ! registry_is_consistent; then
    echo "contract PID registryのidentity配列が不整合なためcleanupを拒否しました。" >&2
    return 125
  fi
  for index in "${!ACTIVE_TEST_PIDS[@]}"; do
    process_id="${ACTIVE_TEST_PIDS[$index]}"
    if kill -0 "$process_id" 2>/dev/null; then
      if [[ "$(process_state "$process_id" 2>/dev/null || true)" == Z* ]]; then
        continue
      fi
      if ! test_pid_matches "$index"; then
        echo "contract childのidentity照合に失敗したためsignalを拒否しました: $process_id" >&2
        if [[ "$TEST_PID_IDENTITY_DIAGNOSTIC_EMITTED" == "0" ]]; then
          diagnose_test_pid_identity "$index"
          TEST_PID_IDENTITY_DIAGNOSTIC_EMITTED=1
        fi
        status=125
        continue
      fi
      local process_group="${ACTIVE_TEST_PROCESS_GROUPS[$index]}"
      if [[ "$process_group" == "$process_id" ]]; then
        kill -TERM -- -"$process_group" 2>/dev/null || true
      else
        kill -TERM "$process_id" 2>/dev/null || true
      fi
      local identity_changed=0
      local process_gone=0
      for (( attempt = 0; attempt < CONTRACT_REAP_WAIT_ATTEMPTS; attempt += 1 )); do
        if ! kill -0 "$process_id" 2>/dev/null; then
          process_gone=1
          break
        fi
        if [[ -z "$(process_start_identity "$process_id" 2>/dev/null || true)" ]]; then
          process_gone=1
          break
        fi
        if ! test_pid_matches "$index"; then
          if [[ -z "$(process_start_identity "$process_id" 2>/dev/null || true)" ]]; then
            process_gone=1
            break
          fi
          if [[ "$(process_state "$process_id" 2>/dev/null || true)" == Z* ]]; then
            echo "contract childはTERM後にzombie化したため追加signalを拒否しました: $process_id" >&2
            identity_changed=1
            break
          fi
          echo "contract childのcleanup中にidentityが変化したため追加signalを拒否しました: $process_id" >&2
          if [[ "$TEST_PID_IDENTITY_DIAGNOSTIC_EMITTED" == "0" ]]; then
            diagnose_test_pid_identity "$index"
            TEST_PID_IDENTITY_DIAGNOSTIC_EMITTED=1
          fi
          status=125
          break
        fi
        sleep 0.02
      done
      if [[ "$identity_changed" == "0" && "$process_gone" == "0" ]] && kill -0 "$process_id" 2>/dev/null; then
        if test_pid_matches "$index"; then
          if [[ "$process_group" == "$process_id" ]]; then
            kill -KILL -- -"$process_group" 2>/dev/null || true
          else
            kill -KILL "$process_id" 2>/dev/null || true
          fi
        else
          if [[ "$TEST_PID_IDENTITY_DIAGNOSTIC_EMITTED" == "0" ]]; then
            diagnose_test_pid_identity "$index"
            TEST_PID_IDENTITY_DIAGNOSTIC_EMITTED=1
          fi
          status=125
        fi
      fi
    fi
    wait "$process_id" 2>/dev/null || true
  done
  if [[ "$status" -ne 0 ]]; then
    return 125
  fi
  clear_test_pids
  return 0
}

remove_contract_root() {
  if [[ ! -e "$CONTRACT_ROOT" && ! -L "$CONTRACT_ROOT" ]]; then
    return 0
  fi
  if [[ -L "$CONTRACT_ROOT" ]]; then
    echo "contract root差し替えを検出したためcleanupを拒否しました。" >&2
    return 125
  fi
  if [[ ! -d "$CONTRACT_ROOT" || "$(path_identity "$CONTRACT_ROOT")" != "$CONTRACT_ROOT_ID" ]]; then
    echo "contract rootのinode差し替えを検出したためcleanupを拒否しました。" >&2
    return 125
  fi
  python3 - "$PRIVATE_TMP" "$(basename "$CONTRACT_ROOT")" "$CONTRACT_ROOT_ID" <<'PY'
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
        if identity_from_stat(target_stat) != (expected_dev, expected_ino):
            raise RuntimeError("contract root identity changed before fd cleanup")
        remove_contents(target_fd)
    finally:
        os.close(target_fd)
    latest_target_stat = os.stat(entry_name, dir_fd=parent_fd, follow_symlinks=False)
    if identity_from_stat(latest_target_stat) != (expected_dev, expected_ino):
        raise RuntimeError("contract root path changed before rmdir")
    os.rmdir(entry_name, dir_fd=parent_fd)
except (FileNotFoundError, NotADirectoryError, OSError, RuntimeError) as error:
    print(f"contract root fd cleanupを安全側で中止しました: {error}", file=sys.stderr)
    raise SystemExit(125)
finally:
    os.close(parent_fd)
PY
}

handle_contract_signal() {
  local exit_code="$1"
  if [[ "$CONTRACT_INITIALIZATION_IN_PROGRESS" == "1" ]]; then
    if [[ -z "$PENDING_CONTRACT_SIGNAL" ]]; then
      PENDING_CONTRACT_SIGNAL="$exit_code"
    fi
    return 0
  fi
  if [[ "$REGISTRY_COMMIT_IN_PROGRESS" == "1" ]]; then
    if [[ -z "$PENDING_CONTRACT_SIGNAL" ]]; then
      PENDING_CONTRACT_SIGNAL="$exit_code"
    fi
    return 0
  fi
  trap '' HUP INT TERM
  local cleanup_status=0
  terminate_test_pids || cleanup_status=$?
  if [[ "$cleanup_status" -ne 0 ]]; then
    echo "contract外部signal時のchild cleanupが未完了またはidentity不一致でした(status=$cleanup_status)。" >&2
    exit 125
  fi
  exit "$exit_code"
}

cleanup_contract() {
  local status=$?
  local children_cleanup_ok=1
  trap - EXIT
  trap '' HUP INT TERM
  terminate_test_pids || {
    status=125
    children_cleanup_ok=0
    echo "contract child cleanupが未完了のためcontract root cleanupを保留します。" >&2
  }
  if [[ "$children_cleanup_ok" == "1" ]]; then
    local root_status=0
    remove_contract_root || root_status=$?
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
trap cleanup_contract EXIT
trap 'handle_contract_signal 129' HUP
trap 'handle_contract_signal 130' INT
trap 'handle_contract_signal 143' TERM
CONTRACT_ROOT="$(mktemp -d "$PRIVATE_TMP/tsuri_title_guard_contract.XXXXXX")"
CONTRACT_ROOT_ID="$(path_identity "$CONTRACT_ROOT")"
FAKE_GODOT="$CONTRACT_ROOT/fake_godot"
EVENT_LOG="$CONTRACT_ROOT/fake-events.log"
CONTRACT_INITIALIZATION_IN_PROGRESS=0
if [[ -n "$PENDING_CONTRACT_SIGNAL" ]]; then
  pending_contract_signal="$PENDING_CONTRACT_SIGNAL"
  PENDING_CONTRACT_SIGNAL=""
  handle_contract_signal "$pending_contract_signal"
fi

SIGNAL_LAUNCHER="$CONTRACT_ROOT/signal_launcher"
cat >"$SIGNAL_LAUNCHER" <<'SIGNAL_LAUNCHER'
#!/usr/bin/env python3
import os
import signal
import sys

for signal_number in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM):
    signal.signal(signal_number, signal.SIG_DFL)
os.execv(sys.argv[1], sys.argv[1:])
SIGNAL_LAUNCHER
chmod +x "$SIGNAL_LAUNCHER"

cat >"$FAKE_GODOT" <<'FAKE_GODOT'
#!/usr/bin/env bash
set -euo pipefail

project_root="${TSURI_TITLE_GUARD_RUN_ROOT}/project"
if [[ -L "$project_root" || ! -f "$project_root/project.godot" ]]; then
  echo "fake Godotのproject rootが不正です。" >&2
  exit 2
fi
if [[ "$*" != *"--path $project_root"* ]]; then
  echo "fake Godotの--pathがrun projectを指していません。" >&2
  exit 2
fi
printf '%s|%s|%s\n' "${HOME:-}" "${TSURI_TITLE_PREVIEW_OUT:-}" "$*" >>"$TSURI_TITLE_GUARD_FAKE_EVENT_LOG"

if [[ -n "${TSURI_TITLE_GUARD_FAKE_DELAY:-}" ]]; then
  sleep "$TSURI_TITLE_GUARD_FAKE_DELAY"
fi

start_detached_sleep() {
  local pid_path="$1"
  python3 - "$pid_path" <<'PY' &
import os
import signal
import sys

pid_path = sys.argv[1]
child_pid = os.fork()
if child_pid:
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    while True:
        try:
            os.waitpid(child_pid, 0)
            break
        except InterruptedError:
            continue
    raise SystemExit(0)

os.setsid()
with open(pid_path, "w", encoding="utf-8") as pid_file:
    pid_file.write(str(os.getpid()))
    pid_file.flush()
signal.signal(signal.SIGTERM, signal.SIG_IGN)
os.execl("/bin/sleep", "sleep", "30")
PY
}

if [[ -n "${TSURI_TITLE_GUARD_FAKE_LATE_DAEMON_PID_PATH:-}" ]]; then
  late_started_path="${TSURI_TITLE_GUARD_FAKE_LATE_DAEMON_PID_PATH}.started"
  if [[ ! -e "$late_started_path" ]]; then
    touch "$late_started_path"
    python3 - "${TSURI_TITLE_GUARD_FAKE_LATE_DAEMON_PID_PATH}" <<'PY' &
import os
import signal
import sys
import time

pid_path = sys.argv[1]
time.sleep(0.15)
child_pid = os.fork()
if child_pid:
    os._exit(0)
os.setsid()
with open(pid_path, "w", encoding="utf-8") as pid_file:
    pid_file.write(str(os.getpid()))
    pid_file.flush()
signal.signal(signal.SIGTERM, signal.SIG_IGN)
owner_token = os.environ.get("TSURI_TITLE_GUARD_OWNER_TOKEN", "")
os.execl("/bin/sleep", f"/bin/sleep {owner_token}", "30")
PY
  fi
  sleep 1
fi

if [[ -n "${TSURI_TITLE_GUARD_FAKE_DAEMON_PID_PATH:-}" ]]; then
  start_detached_sleep "$TSURI_TITLE_GUARD_FAKE_DAEMON_PID_PATH"
  sleep 0.5
fi
if [[ -n "${TSURI_TITLE_GUARD_FAKE_SLEEP_PID_PATH:-}" ]]; then
  start_detached_sleep "$TSURI_TITLE_GUARD_FAKE_SLEEP_PID_PATH"
fi

if [[ "${TSURI_TITLE_GUARD_FAKE_HANG:-0}" == "1" ]]; then
  if [[ "${TSURI_TITLE_GUARD_FAKE_SWAP_ROOT:-0}" == "1" && ! -e "${TSURI_TITLE_GUARD_FAKE_SWAP_MARKER}" ]]; then
    mv -- "$TSURI_TITLE_GUARD_RUN_ROOT" "$TSURI_TITLE_GUARD_FAKE_SWAP_TARGET"
    case "${TSURI_TITLE_GUARD_FAKE_SWAP_KIND:-symlink}" in
      symlink)
        ln -s -- "$TSURI_TITLE_GUARD_FAKE_SWAP_TARGET" "$TSURI_TITLE_GUARD_RUN_ROOT"
        ;;
      regular)
        printf '%s\n' 'owned-regular-root-replacement' >"$TSURI_TITLE_GUARD_RUN_ROOT"
        ;;
      directory)
        mkdir -- "$TSURI_TITLE_GUARD_RUN_ROOT"
        ;;
      *)
        echo "fake root swap kindが不正です。" >&2
        exit 2
        ;;
    esac
    : >"$TSURI_TITLE_GUARD_FAKE_SWAP_MARKER"
  fi
  python3 - "${TSURI_TITLE_GUARD_FAKE_PID_PATH}" "${TSURI_TITLE_GUARD_FAKE_MARKER}" <<'PY' &
import os
from pathlib import Path
import signal
import sys
import time

pid_path = Path(sys.argv[1])
marker = Path(sys.argv[2])
signal.signal(signal.SIGTERM, signal.SIG_IGN)
pid_path.write_text(str(os.getpid()), encoding="utf-8")
time.sleep(30)
marker.write_text("orphan", encoding="utf-8")
PY
  : >"$TSURI_TITLE_GUARD_FAKE_READY"
  spawn_term_late_daemon() {
    python3 - "${TSURI_TITLE_GUARD_FAKE_TERM_LATE_DAEMON_PID_PATH}" <<'PY' &
import os, signal, sys
path = sys.argv[1]
child = os.fork()
if child:
    os._exit(0)
os.setsid()
with open(path, "w", encoding="utf-8") as handle:
    handle.write(str(os.getpid()))
    handle.flush()
signal.signal(signal.SIGTERM, signal.SIG_IGN)
os.execl("/bin/sleep", "sleep", "30")
PY
  }
  if [[ -n "${TSURI_TITLE_GUARD_FAKE_TERM_LATE_DAEMON_PID_PATH:-}" ]]; then
    trap 'spawn_term_late_daemon; exit 0' HUP INT TERM
  else
    trap '' HUP INT TERM
  fi
  if [[ -n "${TSURI_TITLE_GUARD_FAKE_TERM_LATE_ARMED_PATH:-}" ]]; then
    if [[ -e "$TSURI_TITLE_GUARD_FAKE_TERM_LATE_ARMED_PATH" || -L "$TSURI_TITLE_GUARD_FAKE_TERM_LATE_ARMED_PATH" ]]; then
      echo "TERM late armed markerが事前存在します。" >&2
      exit 2
    fi
    if ! (set -C; : >"$TSURI_TITLE_GUARD_FAKE_TERM_LATE_ARMED_PATH") 2>/dev/null; then
      echo "TERM late armed markerを安全に作成できませんでした。" >&2
      exit 2
    fi
    if [[ ! -f "$TSURI_TITLE_GUARD_FAKE_TERM_LATE_ARMED_PATH" || -L "$TSURI_TITLE_GUARD_FAKE_TERM_LATE_ARMED_PATH" ]]; then
      echo "TERM late armed markerの型が不正です。" >&2
      exit 2
    fi
  fi
  if [[ "${TSURI_TITLE_GUARD_FAKE_STATIC_HANG:-0}" == "1" ]]; then
    static_pid=0
    python3 - <<'PY' &
import signal
import time

signal.signal(signal.SIGTERM, signal.SIG_IGN)
time.sleep(30)
PY
    static_pid=$!
    wait "$static_pid"
  else
    while :; do
      sleep 1
    done
  fi
fi

if [[ "${TSURI_TITLE_PREVIEW_MODE:-normal}" == "invalid_artifact" ]]; then
  if [[ "${TSURI_TITLE_PREVIEW_ALLOW_MUTATION:-0}" != "1" ]]; then
    exit 2
  fi
  storage_path="$HOME/Library/Application Support/tsuri_quest_umi"
  if [[ -L "$HOME" || -L "$storage_path" ]]; then
    exit 2
  fi
fi

if [[ -n "${TSURI_TITLE_PREVIEW_OUT:-}" ]]; then
  mkdir -p "$(dirname "$TSURI_TITLE_PREVIEW_OUT")"
  printf 'fake-png' >"$TSURI_TITLE_PREVIEW_OUT"
fi
FAKE_GODOT
chmod +x "$FAKE_GODOT"

assert_no_run_paths() {
  local prefix="$1"
  local matches
  matches="$(find "$PRIVATE_TMP" -maxdepth 1 \( \
    -name "${prefix}.*" -o -name "${prefix}_link.*" \
  \) -print)"
  if [[ -n "$matches" ]]; then
    echo "run固有一時rootが残っています: $prefix" >&2
    printf '%s\n' "$matches" >&2
    exit 1
  fi
}

assert_no_pngs() {
  local matches
  matches="$(find "$CONTRACT_ROOT" -type f -name '*.png' -print)"
  if [[ -n "$matches" ]]; then
    echo "contract終了後にPNGが残っています。" >&2
    printf '%s\n' "$matches" >&2
    exit 1
  fi
}

assert_no_generated_pngs_in() {
  local target="$1"
  local matches
  matches="$(find "$target" -type f -path '*/outputs/*.png' -print)"
  if [[ -n "$matches" ]]; then
    echo "contract終了後に生成PNGが残っています。" >&2
    printf '%s\n' "$matches" >&2
    exit 1
  fi
}

assert_no_generated_pngs() {
  assert_no_generated_pngs_in "$CONTRACT_ROOT"
}

assert_no_current_run_roots() {
  local matches
  matches="$(find "$PRIVATE_TMP" -maxdepth 1 \( \
    -name "tsuri_title_guard_contract_*${TOKEN}.*" -o \
    -name "tsuri_title_guard_contract_*${TOKEN}_link.*" \
  \) -print)"
  if [[ -n "$matches" ]]; then
    echo "current contract tokenのrun root/linkが残っています。" >&2
    printf '%s\n' "$matches" >&2
    return 1
  fi
  return 0
}

assert_no_current_run_processes() {
  local pid ppid pgid state command
  while read -r pid ppid pgid state command; do
    if [[ -z "$pid" || "$pid" == "$$" ]]; then
      continue
    fi
    if [[ "$command" == *"/private/tmp/tsuri_title_guard_contract_"* && "$command" == *"$TOKEN"* ]]; then
      echo "current contract tokenのowned processが残っています: $pid $command" >&2
      return 1
    fi
  done < <(ps -ww -Ao pid=,ppid=,pgid=,state=,command=)
  return 0
}

remove_owned_swap_target() {
  local target="$1"
  local expected_identity="$2"
  if [[ ! -e "$target" && ! -L "$target" ]]; then
    return 0
  fi
  if [[ -L "$target" ]]; then
    echo "退避run rootのsymlink差し替えを検出したため削除を拒否しました: $target" >&2
    return 125
  fi
  if [[ ! -d "$target" || "$(path_identity "$target")" != "$expected_identity" ]]; then
    echo "退避run rootのidentity差し替えを検出したため削除を拒否しました: $target" >&2
    return 125
  fi
  local parent canonical_parent
  parent="$(dirname "$target")"
  canonical_parent="$(cd "$parent" && pwd -P)"
  if [[ "$canonical_parent" != "$CONTRACT_ROOT" ]]; then
    echo "退避run rootの実parentがcontract rootではありません: $target" >&2
    return 125
  fi
  python3 - "$canonical_parent" "$(basename "$target")" "$expected_identity" <<'PY'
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
            raise RuntimeError("target identity changed before fd cleanup")
        remove_contents(target_fd)
    finally:
        os.close(target_fd)
    latest_target_stat = os.stat(entry_name, dir_fd=parent_fd, follow_symlinks=False)
    if (latest_target_stat.st_dev, latest_target_stat.st_ino) != (expected_dev, expected_ino):
        raise RuntimeError("target path changed before rmdir")
    os.rmdir(entry_name, dir_fd=parent_fd)
except (FileNotFoundError, NotADirectoryError, OSError, RuntimeError) as error:
    print(f"contract target fd cleanupを安全側で中止しました: {error}", file=sys.stderr)
    raise SystemExit(125)
finally:
    os.close(parent_fd)
PY
}

remove_owned_fixture_root() {
  local target="$1"
  local expected_identity="$2"
  if [[ ! -e "$target" && ! -L "$target" ]]; then
    return 0
  fi
  if [[ -L "$target" || ! -d "$target" || "$(dirname "$target")" != "$PRIVATE_TMP" || "$(path_identity "$target")" != "$expected_identity" ]]; then
    echo "fixture run rootのscope/type/identityが変化したためcleanupを拒否しました: $target" >&2
    return 125
  fi
  python3 - "$PRIVATE_TMP" "$(basename "$target")" "$expected_identity" <<'PY'
import os
import stat
import sys

parent_path, entry_name, expected_identity = sys.argv[1:]
expected = tuple(int(part) for part in expected_identity.split(":", 1))
flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)

def identity(value):
    return value.st_dev, value.st_ino

def remove_contents(directory_fd):
    for child_name in os.listdir(directory_fd):
        child_stat = os.stat(child_name, dir_fd=directory_fd, follow_symlinks=False)
        if stat.S_ISDIR(child_stat.st_mode):
            child_fd = os.open(child_name, flags, dir_fd=directory_fd)
            try:
                if identity(os.fstat(child_fd)) != identity(child_stat):
                    raise RuntimeError(f"directory identity changed: {child_name}")
                remove_contents(child_fd)
            finally:
                os.close(child_fd)
            if identity(os.stat(child_name, dir_fd=directory_fd, follow_symlinks=False)) != identity(child_stat):
                raise RuntimeError(f"directory path changed: {child_name}")
            os.rmdir(child_name, dir_fd=directory_fd)
        else:
            os.unlink(child_name, dir_fd=directory_fd)

parent_fd = os.open(parent_path, flags)
try:
    target_fd = os.open(entry_name, flags, dir_fd=parent_fd)
    try:
        if identity(os.fstat(target_fd)) != expected:
            raise RuntimeError("fixture root identity changed before cleanup")
        remove_contents(target_fd)
    finally:
        os.close(target_fd)
    if identity(os.stat(entry_name, dir_fd=parent_fd, follow_symlinks=False)) != expected:
        raise RuntimeError("fixture root path changed before rmdir")
    os.rmdir(entry_name, dir_fd=parent_fd)
except (FileNotFoundError, NotADirectoryError, OSError, RuntimeError) as error:
    print(f"fixture root fd cleanupを安全側で中止しました: {error}", file=sys.stderr)
    raise SystemExit(125)
finally:
    os.close(parent_fd)
PY
}

remove_owned_fixture_link() {
  local target="$1"
  local expected_identity="$2"
  local expected_target="$3"
  if [[ ! -L "$target" || "$(dirname "$target")" != "$PRIVATE_TMP" || "$(readlink "$target")" != "$expected_target" ]]; then
    echo "fixture run linkのscope/type/targetが変化したためcleanupを拒否しました: $target" >&2
    return 125
  fi
  python3 - "$PRIVATE_TMP" "$(basename "$target")" "$expected_identity" "$expected_target" <<'PY'
import os
import stat
import sys

parent_path, entry_name, expected_identity, expected_target = sys.argv[1:]
expected = tuple(int(part) for part in expected_identity.split(":", 1))
flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
parent_fd = os.open(parent_path, flags)
try:
    entry_stat = os.stat(entry_name, dir_fd=parent_fd, follow_symlinks=False)
    if entry_stat.st_uid != os.getuid() or not stat.S_ISLNK(entry_stat.st_mode) or (entry_stat.st_dev, entry_stat.st_ino) != expected:
        raise RuntimeError("fixture link owner/type/identity mismatch")
    if os.readlink(entry_name, dir_fd=parent_fd) != expected_target:
        raise RuntimeError("fixture link target changed")
    latest_stat = os.stat(entry_name, dir_fd=parent_fd, follow_symlinks=False)
    if (latest_stat.st_dev, latest_stat.st_ino) != expected:
        raise RuntimeError("fixture link path changed before unlink")
    os.unlink(entry_name, dir_fd=parent_fd)
except (FileNotFoundError, NotADirectoryError, OSError, RuntimeError) as error:
    print(f"fixture link cleanupを安全側で中止しました: {error}", file=sys.stderr)
    raise SystemExit(125)
finally:
    os.close(parent_fd)
PY
}

run_identity_mismatch_case() {
  sleep 30 &
  local child_pid=$!
  register_test_pid "$child_pid"
  local saved_pid="${ACTIVE_TEST_PIDS[0]}"
  local saved_start="${ACTIVE_TEST_START_IDENTITIES[0]}"
  local saved_command="${ACTIVE_TEST_COMMANDS[0]}"
  local saved_parent="${ACTIVE_TEST_PARENT_PIDS[0]}"
  local saved_group="${ACTIVE_TEST_PROCESS_GROUPS[0]}"
  local field mismatch_status marker
  for field in pid start command parent group; do
    case "$field" in
      pid) ACTIVE_TEST_PIDS[0]="$$" ;;
      start) ACTIVE_TEST_START_IDENTITIES[0]="identity-negative-start" ;;
      command) ACTIVE_TEST_COMMANDS[0]="identity-negative-command" ;;
      parent)
        ACTIVE_TEST_PARENT_PIDS[0]="identity-negative-parent"
        ;;
      group)
        ACTIVE_TEST_PROCESS_GROUPS[0]="identity-negative-group"
        ;;
    esac
    mismatch_status=0
    if terminate_test_pids; then
      mismatch_status=0
    else
      mismatch_status=$?
    fi
    ACTIVE_TEST_PIDS[0]="$saved_pid"
    ACTIVE_TEST_START_IDENTITIES[0]="$saved_start"
    ACTIVE_TEST_COMMANDS[0]="$saved_command"
    ACTIVE_TEST_PARENT_PIDS[0]="$saved_parent"
    ACTIVE_TEST_PROCESS_GROUPS[0]="$saved_group"
    if [[ "$mismatch_status" -ne 125 ]]; then
      terminate_test_pids || true
      echo "identity mismatch self-testがrc125を返しませんでした: $field status=$mismatch_status" >&2
      exit 1
    fi
    if ! kill -0 "$child_pid" 2>/dev/null; then
      terminate_test_pids || true
      echo "identity mismatch self-testが対象processへsignalを送信しました: $field" >&2
      exit 1
    fi
    marker="$CONTRACT_ROOT/identity-negative-${field}.marker"
    printf '%s\n' "$field" >"$marker"
  done
  if ! terminate_test_pids; then
    echo "identity mismatch self-testの対象process cleanupに失敗しました。" >&2
    exit 1
  fi
  if kill -0 "$child_pid" 2>/dev/null; then
    echo "identity mismatch fixtureのchildが残っています: $child_pid" >&2
    exit 1
  fi
  for field in pid start command parent group; do
    marker="$CONTRACT_ROOT/identity-negative-${field}.marker"
    if [[ ! -f "$marker" || -L "$marker" || "$(<"$marker")" != "$field" ]]; then
      echo "identity mismatch self-test markerが不足しています: $field" >&2
      exit 1
    fi
  done
}

run_active_runner_identity_negative_case() {
  local field="$1"
  local prefix="tsuri_title_guard_contract_active_identity_${field}_${TOKEN}"
  local hook_dir
  hook_dir="$(create_hook_dir)"
  local barrier_ready="$hook_dir/identity.ready"
  local barrier_release="$hook_dir/identity.release"
  local marker="$hook_dir/identity-${field}.marker"
  local log_path="$CONTRACT_ROOT/${prefix}.log"
  local status=0
  local guard_pid runner_pid
  env -u TSURI_GODOT_HOME \
    GODOT_BIN="$FAKE_GODOT" TSURI_TITLE_GUARD_RUN_PREFIX="$prefix" \
    TSURI_TITLE_GUARD_FAKE_EVENT_LOG="$EVENT_LOG" \
    TSURI_TITLE_GUARD_FAKE_DELAY=2 \
    TSURI_TITLE_GUARD_TEST_MODE=contract TSURI_TITLE_GUARD_TEST_HOOK_DIR="$hook_dir" \
    TSURI_TITLE_GUARD_TEST_BARRIER_KIND=identity \
    TSURI_TITLE_GUARD_TEST_IDENTITY_NEGATIVE_FIELD="$field" \
    "$GUARD" >"$log_path" 2>&1 &
  guard_pid=$!
  if ! register_test_pid "$guard_pid"; then
    cat "$log_path" >&2 || true
    echo "active runner identity negativeのguard登録に失敗しました: $field" >&2
    exit 125
  fi
  for _attempt in {1..200}; do
    if [[ -f "$barrier_ready" ]]; then
      break
    fi
    sleep 0.02
  done
  if [[ ! -f "$barrier_ready" || -L "$barrier_ready" ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "active runner identity handshake barrierがありません: $field" >&2
    exit 1
  fi
  runner_pid="$(find_child_pid "$guard_pid" 'export_command_runner.py run')"
  if [[ -z "$runner_pid" || "$(process_parent_pid "$runner_pid" 2>/dev/null || true)" != "$guard_pid" ]] || ! kill -0 "$runner_pid" 2>/dev/null; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "active runner identity handshakeでlive runnerを観測できませんでした: $field" >&2
    exit 1
  fi
  if ! register_test_pid "$runner_pid" || ! test_pid_matches 1; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "active runner identity handshakeのrunner identity登録に失敗しました: $field" >&2
    exit 125
  fi
  if ! create_hook_entry "$hook_dir" identity.release; then
    terminate_test_pids || true
    echo "active runner identity handshakeのrelease作成に失敗しました: $field" >&2
    exit 125
  fi
  if wait "$guard_pid"; then
    status=0
  else
    status=$?
  fi
  if [[ "$status" -ne 0 ]]; then
    cat "$log_path" >&2 || true
    if [[ "$status" -eq 125 ]]; then
      echo "active runner identity negative self-testがcleanup failureになりました: $field" >&2
      exit 125
    fi
    echo "active runner identity negative self-testが失敗しました: $field status=$status" >&2
    exit 1
  fi
  if [[ ! -f "$marker" || -L "$marker" ]]; then
    echo "active runner identity negative self-test markerが不正です: $field" >&2
    exit 1
  fi
  if ! terminate_test_pids; then
    echo "active runner identity negativeの対象process cleanupに失敗しました: $field" >&2
    exit 125
  fi
  assert_no_run_paths "$prefix"
  /bin/rm -f -- "$marker"
  /bin/rm -f -- "$barrier_ready" "$barrier_release"
  rmdir -- "$hook_dir"
}

run_hook_negative_case() {
  local kind="$1"
  local prefix="tsuri_title_guard_contract_hook_negative_${kind}_${TOKEN}"
  local hook_dir="$(create_hook_dir)"
  local target="$hook_dir/init.ready"
  local outside="$CONTRACT_ROOT/hook-negative-outside"
  local log_path="$CONTRACT_ROOT/${prefix}.log"
  local status=0
  case "$kind" in
    regular)
      printf 'preserve-regular' >"$target"
      ;;
    symlink)
      printf 'preserve-target' >"$outside"
      ln -s -- "$outside" "$target"
      ;;
    traversal)
      rmdir -- "$hook_dir"
      hook_dir="$CONTRACT_ROOT/../tsuri_title_guard_contract_outside_hook_${TOKEN}"
      mkdir -- "$hook_dir"
      target="$hook_dir/init.ready"
      ;;
    *)
      echo "unknown hook negative case: $kind" >&2
      exit 1
      ;;
  esac
  env -u TSURI_GODOT_HOME \
    GODOT_BIN="$FAKE_GODOT" TSURI_TITLE_GUARD_RUN_PREFIX="$prefix" \
    TSURI_TITLE_GUARD_TEST_MODE=contract TSURI_TITLE_GUARD_TEST_HOOK_DIR="$hook_dir" \
    TSURI_TITLE_GUARD_TEST_BARRIER_KIND=init \
    "$GUARD" >"$log_path" 2>&1 || status=$?
  if [[ "$status" -eq 0 ]]; then
    cat "$log_path" >&2
    echo "hook $kind negative caseが拒否されませんでした。" >&2
    exit 1
  fi
  assert_no_run_paths "$prefix"
  case "$kind" in
    regular)
      if [[ ! -f "$target" || "$(<"$target")" != 'preserve-regular' ]]; then
        echo "regular hook targetが変更されました。" >&2
        exit 1
      fi
      rm -f -- "$target"
      ;;
    symlink)
      if [[ ! -L "$target" || "$(<"$outside")" != 'preserve-target' ]]; then
        echo "symlink hook targetまたは参照先が変更されました。" >&2
        exit 1
      fi
      rm -f -- "$target" "$outside"
      ;;
    traversal)
      if [[ ! -d "$hook_dir" || -L "$hook_dir" ]]; then
        echo "traversal hook directoryが変更されました。" >&2
        exit 1
      fi
      rmdir -- "$hook_dir"
      ;;
  esac
  rmdir -- "$(dirname "$hook_dir")" 2>/dev/null || true
}

run_success_case() {
  local prefix="$1"
  local log_path="$CONTRACT_ROOT/${prefix}.log"
  if ! env -u TSURI_GODOT_HOME \
    GODOT_BIN="$FAKE_GODOT" \
    TSURI_TITLE_GUARD_RUN_PREFIX="$prefix" \
    TSURI_TITLE_GUARD_FAKE_EVENT_LOG="$EVENT_LOG" \
    "$GUARD" >"$log_path" 2>&1; then
    cat "$log_path" >&2
    echo "通常成功contractが失敗しました: $prefix" >&2
    exit 1
  fi
  if ! grep -q 'title visual QA HOME guard check passed.' "$log_path"; then
    cat "$log_path" >&2
    echo "通常成功contractのpass markerがありません: $prefix" >&2
    exit 1
  fi
  assert_no_run_paths "$prefix"
  assert_no_generated_pngs
}

run_normal_daemon_case() {
  local prefix="tsuri_title_guard_contract_normal_daemon_${TOKEN}"
  local daemon_pid_path="$CONTRACT_ROOT/${prefix}.daemon.pid"
  local log_path="$CONTRACT_ROOT/${prefix}.log"
  env -u TSURI_GODOT_HOME \
    GODOT_BIN="$FAKE_GODOT" TSURI_TITLE_GUARD_RUN_PREFIX="$prefix" \
    TSURI_TITLE_GUARD_FAKE_DAEMON_PID_PATH="$daemon_pid_path" \
    TSURI_TITLE_GUARD_FAKE_EVENT_LOG="$EVENT_LOG" \
    "$GUARD" >"$log_path" 2>&1 &
  local guard_pid=$!
  if ! register_test_pid "$guard_pid"; then
    cat "$log_path" >&2 || true
    echo "normal daemon fixtureのguard登録に失敗しました。" >&2
    exit 125
  fi
  for _attempt in {1..200}; do
    if [[ -s "$daemon_pid_path" ]]; then
      break
    fi
    sleep 0.02
  done
  if [[ ! -s "$daemon_pid_path" || -L "$daemon_pid_path" ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "normal daemon fixtureのdetached leaf準備に失敗しました。" >&2
    exit 1
  fi
  local daemon_pid
  daemon_pid="$(<"$daemon_pid_path")"
  if ! register_test_pid "$daemon_pid"; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "normal daemon fixtureのdetached leaf登録に失敗しました。" >&2
    exit 125
  fi
  local status=0
  if wait "$guard_pid"; then
    status=0
  else
    status=$?
  fi
  if [[ "$status" -ne 0 ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "normal daemon fixtureが失敗しました: $status" >&2
    exit 1
  fi
  local daemon_live_status=0
  if registry_has_live_processes; then
    daemon_live_status=1
  else
    local daemon_registry_status=$?
    if [[ "$daemon_registry_status" -eq 125 ]]; then
      terminate_test_pids || true
      echo "正常wait後のdetached leaf identity照合に失敗しました: $daemon_pid" >&2
      exit 125
    fi
  fi
  if [[ "$daemon_live_status" == "1" ]]; then
    terminate_test_pids || true
    echo "正常wait後もdetached leafが残っています: $daemon_pid" >&2
    exit 1
  fi
  clear_test_pids
  assert_no_run_paths "$prefix"
  assert_no_generated_pngs
}

run_late_wait_refresh_case() {
  local prefix="tsuri_title_guard_contract_late_wait_refresh_${TOKEN}"
  local late_pid_path="$CONTRACT_ROOT/${prefix}.late.pid"
  local log_path="$CONTRACT_ROOT/${prefix}.log"
  local guard_pid late_pid status=0
  env -u TSURI_GODOT_HOME \
    GODOT_BIN="$FAKE_GODOT" TSURI_TITLE_GUARD_RUN_PREFIX="$prefix" \
    TSURI_TITLE_GUARD_FAKE_LATE_DAEMON_PID_PATH="$late_pid_path" \
    TSURI_TITLE_GUARD_FAKE_EVENT_LOG="$EVENT_LOG" \
    "$GUARD" >"$log_path" 2>&1 &
  guard_pid=$!
  if ! register_test_pid "$guard_pid"; then
    cat "$log_path" >&2 || true
    echo "late wait refresh fixtureのguard登録に失敗しました。" >&2
    exit 125
  fi
  for _attempt in {1..200}; do
    if [[ -s "$late_pid_path" ]]; then
      break
    fi
    sleep 0.02
  done
  if [[ ! -s "$late_pid_path" || -L "$late_pid_path" ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "late wait refresh fixtureのleaf準備に失敗しました。" >&2
    exit 1
  fi
  late_pid="$(<"$late_pid_path")"
  if ! kill -0 "$late_pid" 2>/dev/null; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "late wait refresh fixtureのleafがguard wait前に終了しました。" >&2
    exit 1
  fi
  if ! register_test_pid "$late_pid"; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "late wait refresh fixtureのleaf登録に失敗しました。" >&2
    exit 125
  fi
  if wait "$guard_pid"; then
    status=0
  else
    status=$?
  fi
  if [[ "$status" -ne 0 ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "late wait refresh fixtureの終了コードが不正です: $status" >&2
    exit 1
  fi
  local late_registry_status=0
  if registry_has_live_processes; then
    echo "late wait refresh後もdetached leafが残ったためfixtureを失敗扱いにします: $late_pid" >&2
    terminate_test_pids || true
    exit 1
  else
    late_registry_status=$?
    if [[ "$late_registry_status" -eq 125 ]]; then
      terminate_test_pids || true
      echo "late wait refresh後のregistry identity照合に失敗しました。" >&2
      exit 125
    fi
  fi
  clear_test_pids
  assert_no_run_paths "$prefix"
  assert_no_generated_pngs
}

cleanup_held_run_paths() {
  local prefix="$1"
  local root="" link="" candidate root_id link_id
  for candidate in "$PRIVATE_TMP"/"${prefix}".*; do
    if [[ -d "$candidate" && ! -L "$candidate" ]]; then
      if [[ -n "$root" ]]; then
        echo "保持されたrun rootが複数あります: $prefix" >&2
        return 1
      fi
      root="$candidate"
    fi
  done
  for candidate in "$PRIVATE_TMP"/"${prefix}_link".*; do
    if [[ -L "$candidate" ]]; then
      if [[ -n "$link" ]]; then
        echo "保持されたrun linkが複数あります: $prefix" >&2
        return 1
      fi
      link="$candidate"
    fi
  done
  if [[ -z "$root" ]]; then
    echo "保持されたrun rootがありません: $prefix" >&2
    return 1
  fi
  root_id="$(path_identity "$root")"
  if [[ -n "$link" ]]; then
    if [[ "$(readlink "$link")" != "$root" ]]; then
      echo "保持されたrun linkのtargetが不正です: $link" >&2
      return 125
    fi
    link_id="$(python3 - "$link" <<'PY'
import os
import sys
entry = os.lstat(sys.argv[1])
print(f"{entry.st_dev}:{entry.st_ino}")
PY
)"
    if ! remove_owned_fixture_link "$link" "$link_id" "$root"; then
      return 125
    fi
  fi
  if ! assert_no_generated_pngs_in "$root"; then
    return 1
  fi
  if ! remove_owned_fixture_root "$root" "$root_id"; then
    return 125
  fi
  assert_no_run_paths "$prefix"
}

run_descendant_nonconvergence_case() {
  local prefix="tsuri_title_guard_contract_nonconvergence_${TOKEN}"
  local hook_dir
  hook_dir="$(create_hook_dir)"
  local ready="$CONTRACT_ROOT/${prefix}.ready"
  local pid_path="$CONTRACT_ROOT/${prefix}.pid"
  local marker="$CONTRACT_ROOT/${prefix}.marker"
  local log_path="$CONTRACT_ROOT/${prefix}.log"
  local guard_pid status=0
  env -u TSURI_GODOT_HOME \
    GODOT_BIN="$FAKE_GODOT" TSURI_TITLE_GUARD_RUN_PREFIX="$prefix" \
    TSURI_TITLE_GUARD_TEST_MODE=contract TSURI_TITLE_GUARD_TEST_HOOK_DIR="$hook_dir" \
    TSURI_TITLE_GUARD_TEST_FORCE_DESCENDANT_NONCONVERGENCE=1 \
    TSURI_TITLE_GUARD_COMMAND_TIMEOUT_SECONDS=5 TSURI_TITLE_GUARD_TERM_GRACE_SECONDS=2 \
    TSURI_TITLE_GUARD_REAP_MARGIN_SECONDS=1 TSURI_TITLE_GUARD_FAKE_HANG=1 \
    TSURI_TITLE_GUARD_FAKE_STATIC_HANG=1 \
    TSURI_TITLE_GUARD_FAKE_READY="$ready" TSURI_TITLE_GUARD_FAKE_PID_PATH="$pid_path" \
    TSURI_TITLE_GUARD_FAKE_MARKER="$marker" TSURI_TITLE_GUARD_FAKE_EVENT_LOG="$EVENT_LOG" \
    "$GUARD" >"$log_path" 2>&1 &
  guard_pid=$!
  if ! register_test_pid "$guard_pid"; then
    cat "$log_path" >&2 || true
    echo "descendant非収束fixtureのguard登録に失敗しました。" >&2
    exit 125
  fi
  for _attempt in {1..300}; do
    if [[ -f "$ready" && -s "$pid_path" ]]; then
      break
    fi
    sleep 0.02
  done
  if [[ ! -f "$ready" || ! -s "$pid_path" || -L "$ready" || -L "$pid_path" ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "descendant非収束fixtureのfake準備に失敗しました。" >&2
    exit 1
  fi
  if ! refresh_test_pid_command 0 || ! test_pid_matches 0 || ! register_guard_tree "$guard_pid" "$pid_path"; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "descendant非収束fixtureの全tree登録に失敗しました。" >&2
    exit 125
  fi
  if wait "$guard_pid"; then
    status=0
  else
    status=$?
  fi
  if [[ "$status" -ne 125 ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "descendant非収束fixtureの終了コードがrc125ではありません: $status" >&2
    exit 1
  fi
  if ! grep -q '設定された試行回数内に安定しませんでした' "$log_path"; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "descendant非収束fixtureの専用診断がありません。" >&2
    exit 1
  fi
  if ! terminate_test_pids; then
    echo "descendant非収束fixtureの全tree回収に失敗しました。" >&2
    exit 125
  fi
  cleanup_held_run_paths "$prefix"
  /bin/rm -f -- "$ready" "$pid_path" "$marker"
  rmdir -- "$hook_dir"
}

run_liveness_unknown_case() {
  local negative_kind="$1"
  local prefix="tsuri_title_guard_contract_liveness_${negative_kind}_${TOKEN}"
  local hook_dir
  hook_dir="$(create_hook_dir)"
  local barrier_ready="$hook_dir/spawn.ready"
  local barrier_release="$hook_dir/spawn.release"
  local signal_marker="$hook_dir/signal.marker"
  local ready="$CONTRACT_ROOT/${prefix}.ready"
  local pid_path="$CONTRACT_ROOT/${prefix}.pid"
  local marker="$CONTRACT_ROOT/${prefix}.marker"
  local log_path="$CONTRACT_ROOT/${prefix}.log"
  local guard_pid runner_pid status=0
  env -u TSURI_GODOT_HOME \
    GODOT_BIN="$FAKE_GODOT" TSURI_TITLE_GUARD_RUN_PREFIX="$prefix" \
    TSURI_TITLE_GUARD_TEST_MODE=contract TSURI_TITLE_GUARD_TEST_HOOK_DIR="$hook_dir" \
    TSURI_TITLE_GUARD_TEST_BARRIER_KIND=spawn TSURI_TITLE_GUARD_TEST_LIVENESS_NEGATIVE="$negative_kind" \
    TSURI_TITLE_GUARD_COMMAND_TIMEOUT_SECONDS=5 TSURI_TITLE_GUARD_TERM_GRACE_SECONDS=2 \
    TSURI_TITLE_GUARD_REAP_MARGIN_SECONDS=1 TSURI_TITLE_GUARD_FAKE_HANG=1 \
    TSURI_TITLE_GUARD_FAKE_STATIC_HANG=1 \
    TSURI_TITLE_GUARD_FAKE_READY="$ready" TSURI_TITLE_GUARD_FAKE_PID_PATH="$pid_path" \
    TSURI_TITLE_GUARD_FAKE_MARKER="$marker" TSURI_TITLE_GUARD_FAKE_EVENT_LOG="$EVENT_LOG" \
    "$SIGNAL_LAUNCHER" "$GUARD" >"$log_path" 2>&1 &
  guard_pid=$!
  if ! register_test_pid "$guard_pid"; then
    cat "$log_path" >&2 || true
    echo "liveness ${negative_kind} fixtureのguard登録に失敗しました。" >&2
    exit 125
  fi
  for _attempt in {1..300}; do
    if [[ -f "$barrier_ready" && -f "$ready" && -s "$pid_path" ]]; then
      break
    fi
    sleep 0.02
  done
  if [[ ! -f "$barrier_ready" || ! -f "$ready" || ! -s "$pid_path" || -L "$barrier_ready" || -L "$ready" || -L "$pid_path" ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "liveness ${negative_kind} fixtureのspawn準備に失敗しました。" >&2
    exit 1
  fi
  runner_pid="$(find_child_pid "$guard_pid" 'export_command_runner.py run')"
  if [[ -z "$runner_pid" || "$(process_parent_pid "$runner_pid" 2>/dev/null || true)" != "$guard_pid" ]] || ! kill -0 "$runner_pid" 2>/dev/null; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "liveness ${negative_kind} fixtureのrunner観測に失敗しました。" >&2
    exit 1
  fi
  if ! register_guard_tree "$guard_pid" "$pid_path"; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "liveness ${negative_kind} fixtureの全tree登録に失敗しました。" >&2
    exit 125
  fi
  kill -TERM "$guard_pid"
  kill -TERM "$guard_pid" 2>/dev/null || true
  kill -TERM "$guard_pid" 2>/dev/null || true
  for _attempt in {1..200}; do
    if [[ -f "$signal_marker" ]]; then
      break
    fi
    sleep 0.02
  done
  if [[ ! -f "$signal_marker" || -L "$signal_marker" ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "liveness ${negative_kind} fixtureのsignal markerがありません。" >&2
    exit 1
  fi
  if ! create_hook_entry "$hook_dir" spawn.release; then
    terminate_test_pids || true
    echo "liveness ${negative_kind} fixtureのspawn release作成に失敗しました。" >&2
    exit 125
  fi
  if wait "$guard_pid"; then
    status=0
  else
    status=$?
  fi
  if [[ "$status" -ne 125 ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "liveness ${negative_kind} fixtureの終了コードがrc125ではありません: $status" >&2
    exit 1
  fi
  if ! grep -q 'livenessがunknown' "$log_path"; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "liveness ${negative_kind} fixtureの専用診断がありません。" >&2
    exit 1
  fi
  if ! kill -0 "$runner_pid" 2>/dev/null; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "liveness ${negative_kind} fixtureが拒否前にrunnerへsignalを送信しました。" >&2
    exit 1
  fi
  if ! terminate_test_pids; then
    echo "liveness ${negative_kind} fixtureの安全回収に失敗しました。" >&2
    exit 125
  fi
  cleanup_held_run_paths "$prefix"
  /bin/rm -f -- "$barrier_ready" "$barrier_release" "$signal_marker" "$ready" "$pid_path" "$marker"
  rmdir -- "$hook_dir"
}

run_root_created_before_id_case() {
  local signal_name="$1"
  local expected_status="$2"
  local prefix="tsuri_title_guard_contract_root_before_id_${signal_name}_${TOKEN}"
  local hook_dir
  hook_dir="$(create_hook_dir)"
  local barrier_ready="$hook_dir/root_created_before_id.ready"
  local barrier_release="$hook_dir/root_created_before_id.release"
  local signal_marker="$hook_dir/signal.marker"
  local log_path="$CONTRACT_ROOT/${prefix}.log"
  env -u TSURI_GODOT_HOME \
    GODOT_BIN="$FAKE_GODOT" TSURI_TITLE_GUARD_RUN_PREFIX="$prefix" \
    TSURI_TITLE_GUARD_FAKE_EVENT_LOG="$EVENT_LOG" \
    TSURI_TITLE_GUARD_TEST_MODE=contract \
    TSURI_TITLE_GUARD_TEST_HOOK_DIR="$hook_dir" \
    TSURI_TITLE_GUARD_TEST_BARRIER_KIND=root_created_before_id \
    "$SIGNAL_LAUNCHER" "$GUARD" >"$log_path" 2>&1 &
  local guard_pid=$!
  if ! register_test_pid "$guard_pid"; then
    echo "root-created-before-ID guardのidentity登録に失敗しました。" >&2
    exit 1
  fi
  for _attempt in {1..200}; do
    if [[ -f "$barrier_ready" ]]; then
      break
    fi
    sleep 0.02
  done
  if [[ ! -f "$barrier_ready" || -L "$barrier_ready" ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "root-created-before-ID barrier readyがありません。" >&2
    exit 1
  fi
  kill -s "$signal_name" "$guard_pid"
  kill -s "$signal_name" "$guard_pid" 2>/dev/null || true
  kill -s "$signal_name" "$guard_pid" 2>/dev/null || true
  for _attempt in {1..200}; do
    if [[ -f "$signal_marker" ]]; then
      break
    fi
    sleep 0.02
  done
  if [[ ! -f "$signal_marker" || -L "$signal_marker" ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "root-created-before-ID signal markerがありません。" >&2
    exit 1
  fi
  create_hook_entry "$hook_dir" root_created_before_id.release
  local signal_status=0
  if wait "$guard_pid"; then
    signal_status=0
  else
    signal_status=$?
  fi
  if [[ "$signal_status" -ne "$expected_status" ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "root-created-before-ID ${signal_name}の終了コードが不正です: $signal_status" >&2
    exit 1
  fi
  if ! terminate_test_pids; then
    echo "root-created-before-ID ${signal_name}のregistry cleanupに失敗しました。" >&2
    exit 125
  fi
  assert_no_run_paths "$prefix"
  assert_no_generated_pngs
}

run_registry_commit_signal_case() {
  local barrier_dir
  barrier_dir="$(mktemp -d "$CONTRACT_ROOT/registry_commit_barrier.XXXXXX")"
  local log_path="$CONTRACT_ROOT/registry-commit-signal.log"
  local child_pid status=0
  env TSURI_TITLE_GUARD_CONTRACT_REGISTRY_BARRIER_DIR="$barrier_dir" \
    "$ROOT/tools/title_visual_qa_guard_contract.sh" >"$log_path" 2>&1 &
  child_pid=$!
  if ! register_test_pid "$child_pid"; then
    cat "$log_path" >&2 || true
    echo "registry-mid-commit childのidentity登録に失敗しました。" >&2
    exit 125
  fi
  for _attempt in {1..200}; do
    if [[ -f "$barrier_dir/registry.ready" ]]; then
      break
    fi
    sleep 0.02
  done
  if [[ ! -f "$barrier_dir/registry.ready" || -L "$barrier_dir/registry.ready" ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "registry-mid-commit barrier readyがありません。" >&2
    exit 1
  fi
  if ! test_pid_matches 0; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "registry-mid-commit childのsignal前identityが変化しました。" >&2
    exit 125
  fi
  if wait "$child_pid"; then
    status=0
  else
    status=$?
  fi
  if [[ "$status" -ne 143 ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "registry-mid-commit TERMの終了コードが不正です: $status" >&2
    if [[ "$status" -eq 125 ]]; then
      exit 125
    fi
    exit 1
  fi
  if [[ ! -f "$barrier_dir/registry.release" || -L "$barrier_dir/registry.release" ]]; then
    cat "$log_path" >&2 || true
    echo "registry-mid-commit releaseがありません。" >&2
    exit 1
  fi
  if ! terminate_test_pids; then
    echo "registry-mid-commit child cleanupに失敗しました。" >&2
    exit 125
  fi
  if [[ -L "$barrier_dir/registry.ready" || -L "$barrier_dir/registry.release" ]]; then
    echo "registry-mid-commit markerがsymlinkへ差し替えられました。" >&2
    exit 125
  fi
  /bin/rm -f -- "$barrier_dir/registry.ready" "$barrier_dir/registry.release"
  if ! rmdir -- "$barrier_dir"; then
    echo "registry-mid-commit barrier root cleanupに失敗しました。" >&2
    exit 1
  fi
}

if [[ -n "$REGISTRY_BARRIER_DIR" ]]; then
  sleep 30 &
  registry_barrier_child_pid=$!
  (
    for _attempt in {1..400}; do
      if [[ -f "$REGISTRY_BARRIER_DIR/registry.ready" ]]; then
        break
      fi
      sleep 0.02
    done
    if [[ ! -f "$REGISTRY_BARRIER_DIR/registry.ready" || -L "$REGISTRY_BARRIER_DIR/registry.ready" ]]; then
      exit 1
    fi
    kill -TERM "$$"
    registry_barrier_create_entry registry.release >/dev/null
  ) &
  registry_barrier_signal_helper=$!
  register_test_pid "$registry_barrier_child_pid"
  wait "$registry_barrier_signal_helper" || true
  echo "registry-mid-commit signal barrierを通過しました。" >&2
  exit 1
fi

TOKEN="$(basename "$CONTRACT_ROOT" | tr -cd '[:alnum:]')"
NORMAL_PREFIX="tsuri_title_guard_contract_normal_${TOKEN}"
PARALLEL_ONE_PREFIX="tsuri_title_guard_contract_parallel_one_${TOKEN}"
PARALLEL_TWO_PREFIX="tsuri_title_guard_contract_parallel_two_${TOKEN}"
HANG_PREFIX="tsuri_title_guard_contract_hang_${TOKEN}"

run_pending_wait_focus_case() {
  local signal_name="$1" expected_status="$2"
  local prefix="tsuri_title_guard_contract_pending_wait_${signal_name}_${TOKEN}"
  local hook_dir ready barrier_ready marker release pid_path log_path guard_pid runner_pid="" status=0
  hook_dir="$(create_hook_dir)"
  barrier_ready="$hook_dir/wait.ready"
  marker="$hook_dir/signal.marker"
  release="$hook_dir/wait.release"
  ready="$CONTRACT_ROOT/${prefix}.ready"
  pid_path="$CONTRACT_ROOT/${prefix}.pid"
  log_path="$CONTRACT_ROOT/${prefix}.log"
  env -u TSURI_GODOT_HOME GODOT_BIN="$FAKE_GODOT" TSURI_TITLE_GUARD_RUN_PREFIX="$prefix" \
    TSURI_TITLE_GUARD_FAKE_EVENT_LOG="$EVENT_LOG" TSURI_TITLE_GUARD_TEST_MODE=contract \
    TSURI_TITLE_GUARD_TEST_HOOK_DIR="$hook_dir" TSURI_TITLE_GUARD_TEST_BARRIER_KIND=wait \
    TSURI_TITLE_GUARD_COMMAND_TIMEOUT_SECONDS=35 TSURI_TITLE_GUARD_TERM_GRACE_SECONDS=2 \
    TSURI_TITLE_GUARD_REAP_MARGIN_SECONDS=1 TSURI_TITLE_GUARD_FAKE_HANG=1 \
    TSURI_TITLE_GUARD_FAKE_STATIC_HANG=1 \
    TSURI_TITLE_GUARD_FAKE_READY="$ready" TSURI_TITLE_GUARD_FAKE_PID_PATH="$pid_path" \
    TSURI_TITLE_GUARD_FAKE_MARKER="$CONTRACT_ROOT/${prefix}.marker" \
    "$SIGNAL_LAUNCHER" "$GUARD" >"$log_path" 2>&1 &
  guard_pid=$!
  if ! register_test_pid "$guard_pid" guard; then exit 125; fi
  if ! refresh_guard_exec_command 0 || ! test_pid_matches 0; then
    terminate_test_pids || true
    exit 125
  fi
  for (( _attempt = 0; _attempt < PENDING_WAIT_BARRIER_ATTEMPTS; _attempt += 1 )); do
    [[ -f "$barrier_ready" ]] && break
    sleep 0.02
  done
  if [[ ! -f "$barrier_ready" || -L "$barrier_ready" ]]; then cat "$log_path" >&2 || true; exit 1; fi
  for _attempt in {1..150}; do
    runner_pid="$(ps -ww -Ao pid=,ppid=,command= | awk -v parent="$guard_pid" '$2 == parent && $0 ~ /export_command_runner.py run/ {first=$1} END {if (first != "") print first}')"
    [[ -n "$runner_pid" ]] && break
    sleep 0.02
  done
  if [[ -z "$runner_pid" ]] || ! register_test_pid "$runner_pid" runner; then
    terminate_test_pids || true
    exit 125
  fi
  if ! test_pid_matches 0 || ! test_pid_matches 1; then
    terminate_test_pids || true
    exit 125
  fi
  kill -s "$signal_name" "$guard_pid"
  for _attempt in {1..100}; do [[ -f "$marker" ]] && break; sleep 0.02; done
  if [[ ! -f "$marker" ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    exit 1
  fi
  for _attempt in {1..100}; do [[ -f "$ready" && -s "$pid_path" ]] && break; sleep 0.02; done
  if [[ ! -f "$ready" || ! -s "$pid_path" ]] || ! register_guard_tree "$guard_pid" "$pid_path"; then
    cat "$log_path" >&2 || true; terminate_test_pids || true; exit 125
  fi
  if ! create_hook_entry "$hook_dir" wait.release; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    exit 125
  fi
  if wait "$guard_pid"; then status=0; else status=$?; fi
  if [[ "$status" -ne "$expected_status" ]]; then cat "$log_path" >&2 || true; terminate_test_pids || true; exit 1; fi
  local registry_status=0
  registry_has_live_processes || registry_status=$?
  if [[ "$registry_status" -eq 0 ]]; then
    if ! terminate_test_pids; then exit 125; fi
  elif [[ "$registry_status" -eq 1 ]]; then
    clear_test_pids
  else
    terminate_test_pids || true
    exit 125
  fi
  assert_no_run_paths "$prefix"
  assert_no_generated_pngs
}

run_term_late_focus_case() {
  local prefix="tsuri_title_guard_contract_term_late_${TOKEN}" hook_dir ready barrier_ready marker armed_path pid_path late_pid_path log_path guard_pid status=0 late_pid=""
  hook_dir="$(create_hook_dir)"; barrier_ready="$hook_dir/spawn.ready"; marker="$hook_dir/signal.marker"
  ready="$CONTRACT_ROOT/${prefix}.ready"; armed_path="$CONTRACT_ROOT/${prefix}.armed"; pid_path="$CONTRACT_ROOT/${prefix}.pid"; late_pid_path="$CONTRACT_ROOT/${prefix}.late.pid"; log_path="$CONTRACT_ROOT/${prefix}.log"
  env -u TSURI_GODOT_HOME GODOT_BIN="$FAKE_GODOT" TSURI_TITLE_GUARD_RUN_PREFIX="$prefix" \
    TSURI_TITLE_GUARD_FAKE_EVENT_LOG="$EVENT_LOG" TSURI_TITLE_GUARD_TEST_MODE=contract \
    TSURI_TITLE_GUARD_TEST_HOOK_DIR="$hook_dir" TSURI_TITLE_GUARD_TEST_BARRIER_KIND=spawn \
    TSURI_TITLE_GUARD_COMMAND_TIMEOUT_SECONDS=35 TSURI_TITLE_GUARD_TERM_GRACE_SECONDS=2 TSURI_TITLE_GUARD_REAP_MARGIN_SECONDS=1 \
    TSURI_TITLE_GUARD_FAKE_HANG=1 TSURI_TITLE_GUARD_FAKE_STATIC_HANG=1 TSURI_TITLE_GUARD_FAKE_READY="$ready" TSURI_TITLE_GUARD_FAKE_TERM_LATE_ARMED_PATH="$armed_path" TSURI_TITLE_GUARD_FAKE_PID_PATH="$pid_path" \
    TSURI_TITLE_GUARD_FAKE_MARKER="$CONTRACT_ROOT/${prefix}.marker" TSURI_TITLE_GUARD_FAKE_TERM_LATE_DAEMON_PID_PATH="$late_pid_path" \
    "$SIGNAL_LAUNCHER" "$GUARD" >"$log_path" 2>&1 &
  guard_pid=$!; if ! register_test_pid "$guard_pid"; then exit 125; fi
  for (( _attempt = 0; _attempt < PENDING_WAIT_BARRIER_ATTEMPTS; _attempt += 1 )); do
    [[ -f "$barrier_ready" ]] && break
    sleep 0.02
  done
  if [[ ! -f "$barrier_ready" ]]; then cat "$log_path" >&2 || true; terminate_test_pids || true; exit 1; fi
  for _attempt in {1..200}; do
    if [[ -f "$armed_path" && ! -L "$armed_path" && -f "$ready" && ! -L "$ready" && -s "$pid_path" && ! -L "$pid_path" ]]; then
      break
    fi
    sleep 0.02
  done
  if [[ ! -f "$armed_path" || -L "$armed_path" || ! -f "$ready" || -L "$ready" || ! -s "$pid_path" || -L "$pid_path" ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "TERM late armed/fake準備が期限内に成立しませんでした。" >&2
    exit 1
  fi
  if ! refresh_test_pid_command 0 || ! test_pid_matches 0; then terminate_test_pids || true; exit 125; fi
  kill -s TERM "$guard_pid"; kill -s TERM "$guard_pid" 2>/dev/null || true; kill -s TERM "$guard_pid" 2>/dev/null || true
  for _attempt in {1..100}; do [[ -f "$marker" ]] && break; sleep 0.02; done
  if [[ ! -f "$marker" ]] || ! create_hook_entry "$hook_dir" spawn.release; then terminate_test_pids || true; exit 1; fi
  for _attempt in {1..200}; do [[ -s "$late_pid_path" ]] && break; sleep 0.02; done
  if [[ ! -s "$late_pid_path" ]]; then terminate_test_pids || true; exit 1; fi
  late_pid="$(<"$late_pid_path")"
  if wait "$guard_pid"; then status=0; else status=$?; fi
  if [[ "$status" -ne 143 ]]; then cat "$log_path" >&2 || true; terminate_test_pids || true; exit 1; fi
  for _attempt in {1..100}; do
    if ! kill -0 "$late_pid" 2>/dev/null; then
      break
    fi
    if [[ "$(process_state "$late_pid" 2>/dev/null || true)" == Z* ]]; then
      break
    fi
    sleep 0.02
  done
  if kill -0 "$late_pid" 2>/dev/null && [[ "$(process_state "$late_pid" 2>/dev/null || true)" != Z* ]]; then
    {
      echo "TERM late leafが期限後もlive non-zombieで残りました。"
      echo "late PID診断: pid=$late_pid state=$(process_state "$late_pid" 2>/dev/null || true) start=$(process_start_identity "$late_pid" 2>/dev/null || true) command=$(process_command "$late_pid" 2>/dev/null || true) ppid=$(process_parent_pid "$late_pid" 2>/dev/null || true) pgid=$(process_group_id "$late_pid" 2>/dev/null || true)"
    } >>"$log_path"
    local late_registry_status=0
    register_test_pid "$late_pid" late || late_registry_status=$?
    if [[ "$late_registry_status" -eq 0 ]]; then
      terminate_test_pids || true
    fi
    cat "$log_path" >&2 || true
    echo "TERM late leafが残りました。" >&2
    exit 1
  fi
  if ! terminate_test_pids; then exit 125; fi
  assert_no_run_paths "$prefix"; assert_no_generated_pngs
}

case "${TSURI_TITLE_GUARD_CONTRACT_FOCUSED:-}" in
  nonconvergence)
    run_descendant_nonconvergence_case
    ;;
  liveness)
    for liveness_kind in state_empty metadata_empty ps_failure; do
      run_liveness_unknown_case "$liveness_kind"
    done
    ;;
  late)
    run_late_wait_refresh_case
    ;;
  pending_wait)
    for pending_signal in HUP INT TERM; do
      case "$pending_signal" in HUP) pending_status=129 ;; INT) pending_status=130 ;; TERM) pending_status=143 ;; esac
      run_pending_wait_focus_case "$pending_signal" "$pending_status"
    done
    ;;
  pending_wait_hup)
    run_pending_wait_focus_case HUP 129
    ;;
  pending_wait_int)
    run_pending_wait_focus_case INT 130
    ;;
  pending_wait_term)
    run_pending_wait_focus_case TERM 143
    ;;
  term_late)
    run_term_late_focus_case
    ;;
  "")
    ;;
  *)
    echo "focused contract caseが不正です: ${TSURI_TITLE_GUARD_CONTRACT_FOCUSED}" >&2
    exit 2
    ;;
esac

if [[ -n "${TSURI_TITLE_GUARD_CONTRACT_FOCUSED:-}" ]]; then
  if ! assert_no_current_run_roots || ! assert_no_current_run_processes; then
    exit 1
  fi
  echo "title_visual_qa_guard_contract: focused ${TSURI_TITLE_GUARD_CONTRACT_FOCUSED} passed"
  exit 0
fi

# 通常成功: run固有root内のPNG/logが成功後に全て回収される。
run_identity_mismatch_case
for identity_field in pid start command parent group; do
  run_active_runner_identity_negative_case "$identity_field"
done
run_hook_negative_case regular
run_hook_negative_case symlink
run_hook_negative_case traversal
run_success_case "$NORMAL_PREFIX"
run_normal_daemon_case
run_late_wait_refresh_case
for root_signal in HUP INT TERM; do
  case "$root_signal" in
    HUP) root_signal_status=129 ;;
    INT) root_signal_status=130 ;;
    TERM) root_signal_status=143 ;;
  esac
  run_root_created_before_id_case "$root_signal" "$root_signal_status"
done
run_registry_commit_signal_case

# 2並列: fake GodotのHOME/output観測値が各prefixに分離される。
parallel_one_log="$CONTRACT_ROOT/parallel-one.log"
parallel_two_log="$CONTRACT_ROOT/parallel-two.log"
env -u TSURI_GODOT_HOME \
  GODOT_BIN="$FAKE_GODOT" TSURI_TITLE_GUARD_RUN_PREFIX="$PARALLEL_ONE_PREFIX" \
  TSURI_TITLE_GUARD_FAKE_EVENT_LOG="$EVENT_LOG" \
  "$GUARD" >"$parallel_one_log" 2>&1 &
parallel_one_pid=$!
env -u TSURI_GODOT_HOME \
  GODOT_BIN="$FAKE_GODOT" TSURI_TITLE_GUARD_RUN_PREFIX="$PARALLEL_TWO_PREFIX" \
  TSURI_TITLE_GUARD_FAKE_EVENT_LOG="$EVENT_LOG" \
  "$GUARD" >"$parallel_two_log" 2>&1 &
parallel_two_pid=$!
register_test_pid "$parallel_one_pid"
register_test_pid "$parallel_two_pid"
parallel_one_status=0
parallel_two_status=0
if wait "$parallel_one_pid"; then
  parallel_one_status=0
else
  parallel_one_status=$?
fi
if wait "$parallel_two_pid"; then
  parallel_two_status=0
else
  parallel_two_status=$?
fi
if [[ "$parallel_one_status" -ne 0 || "$parallel_two_status" -ne 0 ]]; then
  cat "$parallel_one_log" "$parallel_two_log" >&2
  echo "2並列contractが失敗しました: $parallel_one_status / $parallel_two_status" >&2
  exit 1
fi
clear_test_pids
if ! grep -q "$PARALLEL_ONE_PREFIX" "$EVENT_LOG"; then
  echo "parallel oneのeventがありません。" >&2
  exit 1
fi
if ! grep -q "$PARALLEL_TWO_PREFIX" "$EVENT_LOG"; then
  echo "parallel twoのeventがありません。" >&2
  exit 1
fi
if grep -Fq -- "--path $ROOT" "$EVENT_LOG"; then
  echo "parallel Godot fixtureが共有project rootを使用しました。" >&2
  exit 1
fi

assert_parallel_events() {
  local prefix="$1"
  local other_prefix="$2"
  local line home output command run_root seen=0 output_seen=0
  while IFS= read -r line; do
    if [[ "$line" != *"$prefix."* ]]; then
      continue
    fi
    IFS='|' read -r home output command <<<"$line"
    if [[ "$home" == *"$other_prefix"* || "$output" == *"$other_prefix"* || "$command" == *"$other_prefix"* ]]; then
      echo "parallel eventが他prefixを参照しました: $line" >&2
      return 1
    fi
    run_root=""
    for home_suffix in /import_home /smoke_home /direct_home /nested_home /direct_symlink_home; do
      if [[ "$home" == *"$home_suffix" ]]; then
        run_root="${home%$home_suffix}"
        break
      fi
    done
    if [[ "$run_root" != /private/tmp/${prefix}.* ]]; then
      echo "parallel HOMEからrun rootを復元できません: $line" >&2
      return 1
    fi
    if [[ "$home" != "$run_root/"* ]]; then
      echo "parallel HOMEがrun root外です: $line" >&2
      return 1
    fi
    if [[ "$command" != *"--path $run_root/project"* ]]; then
      echo "parallel --pathがrun root/projectではありません: $line" >&2
      return 1
    fi
    if [[ -n "$output" ]]; then
      if [[ "$output" != "$run_root/"* ]]; then
        echo "parallel outputがrun root外です: $line" >&2
        return 1
      fi
      output_seen=1
    fi
    seen=1
  done <"$EVENT_LOG"
  if [[ "$seen" -ne 1 || "$output_seen" -ne 1 ]]; then
    echo "parallel eventの観測値が不足しています: $prefix" >&2
    return 1
  fi
  return 0
}

assert_parallel_events "$PARALLEL_ONE_PREFIX" "$PARALLEL_TWO_PREFIX"
assert_parallel_events "$PARALLEL_TWO_PREFIX" "$PARALLEL_ONE_PREFIX"
assert_no_run_paths "$PARALLEL_ONE_PREFIX"
assert_no_run_paths "$PARALLEL_TWO_PREFIX"
assert_no_generated_pngs

run_signal_case() {
  local prefix="$1"
  local signal_name="$2"
  local expected_status="$3"
  local ready="$CONTRACT_ROOT/${prefix}.ready"
  local pid_path="$CONTRACT_ROOT/${prefix}.pid"
  local sleep_pid_path="$CONTRACT_ROOT/${prefix}.sleep.pid"
  local marker="$CONTRACT_ROOT/${prefix}.marker"
  local log_path="$CONTRACT_ROOT/${prefix}.log"
  local residual_process=0
  env -u TSURI_GODOT_HOME \
    GODOT_BIN="$FAKE_GODOT" TSURI_TITLE_GUARD_RUN_PREFIX="$prefix" \
    TSURI_TITLE_GUARD_COMMAND_TIMEOUT_SECONDS=5 TSURI_TITLE_GUARD_TERM_GRACE_SECONDS=2 \
    TSURI_TITLE_GUARD_REAP_MARGIN_SECONDS=1 \
    TSURI_TITLE_GUARD_FAKE_HANG=1 TSURI_TITLE_GUARD_FAKE_READY="$ready" \
    TSURI_TITLE_GUARD_FAKE_PID_PATH="$pid_path" TSURI_TITLE_GUARD_FAKE_MARKER="$marker" \
    TSURI_TITLE_GUARD_FAKE_SLEEP_PID_PATH="$sleep_pid_path" \
    TSURI_TITLE_GUARD_FAKE_EVENT_LOG="$EVENT_LOG" \
    "$SIGNAL_LAUNCHER" "$GUARD" >"$log_path" 2>&1 &
  local guard_pid=$!
  if ! register_test_pid "$guard_pid"; then
    echo "${signal_name} guardの起動identityを記録できません。" >&2
    exit 1
  fi
  for _attempt in {1..100}; do
    if [[ -f "$ready" && -s "$pid_path" && -s "$sleep_pid_path" ]]; then
      break
    fi
    sleep 0.02
  done
  if [[ ! -f "$ready" || ! -s "$pid_path" || ! -s "$sleep_pid_path" ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "${signal_name} hang fixtureの準備に失敗しました。" >&2
    exit 1
  fi
  if ! refresh_test_pid_command 0; then
    echo "${signal_name} guardのlauncher exec後identity再照合に失敗しました。" >&2
    exit 125
  fi
  if ! test_pid_matches 0; then
    echo "${signal_name} guardのsignal前identity再照合に失敗しました。" >&2
    exit 1
  fi
  if ! register_guard_tree "$guard_pid" "$pid_path"; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "${signal_name} guard/runner/fake/leaf全treeのsignal前registry登録に失敗しました。" >&2
    exit 1
  fi
  local sleep_pid
  sleep_pid="$(<"$sleep_pid_path")"
  if ! register_test_pid "$sleep_pid"; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "${signal_name} detached sleepのsignal前registry登録に失敗しました。" >&2
    exit 125
  fi
  kill -s "$signal_name" "$guard_pid"
  kill -s "$signal_name" "$guard_pid" 2>/dev/null || true
  kill -s "$signal_name" "$guard_pid" 2>/dev/null || true
  local signal_status=0
  if wait "$guard_pid"; then
    signal_status=0
  else
    signal_status=$?
  fi
  if [[ "$signal_status" -ne "$expected_status" ]]; then
    cat "$log_path" >&2
    local residual_cleanup_status=0
    terminate_test_pids || residual_cleanup_status=$?
    if [[ "$residual_cleanup_status" -ne 0 ]]; then
      echo "${signal_name}全tree cleanupに失敗したためregistry/rootを保持します。" >&2
      exit 125
    fi
    echo "${signal_name}の終了コードが不正です: $signal_status" >&2
    exit 1
  fi
  local registry_live_status=0
  if registry_has_live_processes; then
    residual_process=1
  else
    registry_live_status=$?
    if [[ "$registry_live_status" -eq 125 ]]; then
      echo "${signal_name}後の全tree registry identity照合に失敗しました。" >&2
      terminate_test_pids || true
      exit 125
    fi
  fi
  if ! terminate_test_pids; then
    echo "${signal_name}後のguard/runner/fake/leaf全tree cleanupに失敗しました。" >&2
    exit 125
  fi
  if [[ "$residual_process" == "1" ]]; then
    echo "${signal_name}終了後もfake/runner descendantが残ったため、回収後もfixtureを失敗扱いにします。" >&2
    exit 1
  fi
  if [[ -e "$marker" || -L "$marker" ]]; then
    echo "${signal_name}終了後にfake markerが残っています。" >&2
    exit 1
  fi
  assert_no_run_paths "$prefix"
  assert_no_generated_pngs
}

run_pending_signal_case() {
  local boundary="$1"
  local prefix="$2"
  local signal_name="$3"
  local expected_status="$4"
  local hook_dir
  hook_dir="$(create_hook_dir)"
  local barrier_ready="$hook_dir/${boundary}.ready"
  local barrier_release="$hook_dir/${boundary}.release"
  local signal_marker="$hook_dir/signal.marker"
  local ready="$CONTRACT_ROOT/${prefix}.ready"
  local pid_path="$CONTRACT_ROOT/${prefix}.pid"
  local orphan_marker="$CONTRACT_ROOT/${prefix}.orphan.marker"
  local log_path="$CONTRACT_ROOT/${prefix}.log"
  local runner_pid=""
  local runner_registered=0
  local residual_process=0
  local -a launch_env=(
    env -u TSURI_GODOT_HOME
    GODOT_BIN="$FAKE_GODOT"
    TSURI_TITLE_GUARD_RUN_PREFIX="$prefix"
    TSURI_TITLE_GUARD_FAKE_EVENT_LOG="$EVENT_LOG"
    TSURI_TITLE_GUARD_TEST_MODE=contract
    TSURI_TITLE_GUARD_TEST_HOOK_DIR="$hook_dir"
    TSURI_TITLE_GUARD_TEST_BARRIER_KIND="$boundary"
    TSURI_TITLE_GUARD_COMMAND_TIMEOUT_SECONDS=5
    TSURI_TITLE_GUARD_TERM_GRACE_SECONDS=2
    TSURI_TITLE_GUARD_REAP_MARGIN_SECONDS=1
  )
  if [[ "$boundary" == "spawn" || "$boundary" == "wait" ]]; then
    launch_env+=(
      TSURI_TITLE_GUARD_FAKE_HANG=1
      TSURI_TITLE_GUARD_FAKE_READY="$ready"
      TSURI_TITLE_GUARD_FAKE_PID_PATH="$pid_path"
      TSURI_TITLE_GUARD_FAKE_MARKER="$orphan_marker"
    )
  else
    launch_env+=(TSURI_TITLE_GUARD_FAKE_DELAY=0.5)
  fi
  "${launch_env[@]}" "$SIGNAL_LAUNCHER" "$GUARD" >"$log_path" 2>&1 &
  local guard_pid=$!
  register_test_pid "$guard_pid"
  for _attempt in {1..200}; do
    if [[ -f "$barrier_ready" ]]; then
      break
    fi
    sleep 0.02
  done
  if [[ ! -f "$barrier_ready" || -L "$barrier_ready" ]]; then
    cat "$log_path" >&2 || true
    echo "${boundary}境界のbarrier readyが作成されませんでした。" >&2
    exit 1
  fi
  if ! refresh_test_pid_command 0; then
    echo "${boundary}境界のlauncher exec後identity再照合に失敗しました。" >&2
    exit 125
  fi
  if [[ "$boundary" == "spawn" || "$boundary" == "wait" ]]; then
    for _attempt in {1..200}; do
      runner_pid="$(ps -ww -Ao pid=,ppid=,command= | awk -v parent="$guard_pid" '$2 == parent && $0 ~ /export_command_runner.py run/ && first == "" {first=$1} END {if (first != "") print first}')"
      if [[ -n "$runner_pid" ]]; then
        break
      fi
      sleep 0.02
    done
    if [[ -z "$runner_pid" ]]; then
      cat "$log_path" >&2 || true
      echo "spawn境界でrunner PIDを観測できませんでした。" >&2
      exit 1
    fi
    register_test_pid "$runner_pid"
    runner_registered=1
    if ! test_pid_matches 1; then
      cat "$log_path" >&2 || true
      terminate_test_pids || true
      echo "spawn境界でrunner identityを再確認できませんでした。" >&2
      exit 1
    fi
  fi
  if ! test_pid_matches 0; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "${boundary}境界${signal_name}のsignal前identity再照合に失敗しました。" >&2
    exit 1
  fi
  kill -s "$signal_name" "$guard_pid"
  kill -s "$signal_name" "$guard_pid" 2>/dev/null || true
  kill -s "$signal_name" "$guard_pid" 2>/dev/null || true
  for _attempt in {1..200}; do
    if [[ -f "$signal_marker" ]]; then
      break
    fi
    sleep 0.02
  done
  if [[ ! -f "$signal_marker" ]]; then
    cat "$log_path" >&2 || true
    if kill -0 "$guard_pid" 2>/dev/null; then
      if test_pid_matches 0; then
        terminate_test_pids || true
      else
        echo "${boundary}境界${signal_name}のtimeout時guard identityが変化したためsignalを拒否しました。" >&2
      fi
    fi
    echo "${boundary}境界${signal_name}のsignal markerがtimeoutしました。" >&2
    exit 1
  fi
  create_hook_entry "$hook_dir" "$boundary.release"
  if [[ "$boundary" == "spawn" || "$boundary" == "wait" ]]; then
    for _attempt in {1..300}; do
      if [[ -f "$CONTRACT_ROOT/$prefix.ready" && -s "$pid_path" ]]; then
        break
      fi
      sleep 0.02
    done
    if [[ ! -f "$CONTRACT_ROOT/$prefix.ready" || ! -s "$pid_path" ]]; then
      cat "$log_path" >&2 || true
      terminate_test_pids || true
      echo "spawn境界release後にfake/leafの準備が完了しませんでした。" >&2
      exit 1
    fi
    if ! register_guard_tree "$guard_pid" "$pid_path"; then
      cat "$log_path" >&2 || true
      terminate_test_pids || true
      echo "spawn境界release後のguard/runner/fake/leaf全tree登録に失敗しました。" >&2
      exit 1
    fi
  fi
  local signal_status=0
  if wait "$guard_pid"; then
    signal_status=0
  else
    signal_status=$?
  fi
  if [[ "$signal_status" -ne "$expected_status" ]]; then
    cat "$log_path" >&2 || true
    local residual_cleanup_status=0
    terminate_test_pids || residual_cleanup_status=$?
    if [[ "$residual_cleanup_status" -ne 0 ]]; then
      echo "${boundary}境界${signal_name}のrunner identity cleanupに失敗したためregistry/rootを保持します。" >&2
      exit 125
    fi
    echo "${boundary}境界${signal_name}の終了コードが不正です: $signal_status" >&2
    exit 1
  fi
  local registry_live_status=0
  if registry_has_live_processes; then
    residual_process=1
  else
    registry_live_status=$?
    if [[ "$registry_live_status" -eq 125 ]]; then
      echo "${boundary}境界${signal_name}後のregistry identity照合に失敗しました。" >&2
      terminate_test_pids || true
      exit 125
    fi
  fi
  if ! terminate_test_pids; then
    echo "${boundary}境界${signal_name}後のguard/runner/fake/leaf全tree cleanupに失敗しました。" >&2
    exit 125
  fi
  if [[ -e "$orphan_marker" || -L "$orphan_marker" ]]; then
    echo "${boundary}境界${signal_name}後にorphan markerが残っています。" >&2
    exit 1
  fi
  assert_no_run_paths "$prefix"
  assert_no_generated_pngs
  if [[ "$residual_process" == "1" ]]; then
    echo "${boundary}境界${signal_name}終了後もrunnerまたはfake descendantが残ったため、回収後もfixtureを失敗扱いにします。" >&2
    exit 1
  fi
}

SIGNAL_HUP_PREFIX="tsuri_title_guard_contract_hup_${TOKEN}"
SIGNAL_INT_PREFIX="tsuri_title_guard_contract_int_${TOKEN}"
run_signal_case "$SIGNAL_HUP_PREFIX" HUP 129
run_signal_case "$SIGNAL_INT_PREFIX" INT 130

for pending_signal in HUP INT TERM; do
  case "$pending_signal" in
    HUP) pending_status=129 ;;
    INT) pending_status=130 ;;
    TERM) pending_status=143 ;;
  esac
  run_pending_signal_case init "tsuri_title_guard_contract_pending_init_${pending_signal}_${TOKEN}" "$pending_signal" "$pending_status"
  run_pending_signal_case spawn "tsuri_title_guard_contract_pending_spawn_${pending_signal}_${TOKEN}" "$pending_signal" "$pending_status"
  run_pending_signal_case after_wait "tsuri_title_guard_contract_pending_after_wait_${pending_signal}_${TOKEN}" "$pending_signal" "$pending_status"
done

run_clean_term_case() {
  local prefix="tsuri_title_guard_contract_clean_term_${TOKEN}"
  local ready="$CONTRACT_ROOT/${prefix}.ready"
  local pid_path="$CONTRACT_ROOT/${prefix}.pid"
  local sleep_pid_path="$CONTRACT_ROOT/${prefix}.sleep.pid"
  local marker="$CONTRACT_ROOT/${prefix}.marker"
  local log_path="$CONTRACT_ROOT/${prefix}.log"
  env -u TSURI_GODOT_HOME \
    GODOT_BIN="$FAKE_GODOT" TSURI_TITLE_GUARD_RUN_PREFIX="$prefix" \
    TSURI_TITLE_GUARD_COMMAND_TIMEOUT_SECONDS=5 TSURI_TITLE_GUARD_TERM_GRACE_SECONDS=2 \
    TSURI_TITLE_GUARD_REAP_MARGIN_SECONDS=1 \
    TSURI_TITLE_GUARD_FAKE_HANG=1 TSURI_TITLE_GUARD_FAKE_READY="$ready" \
    TSURI_TITLE_GUARD_FAKE_PID_PATH="$pid_path" TSURI_TITLE_GUARD_FAKE_MARKER="$marker" \
    TSURI_TITLE_GUARD_FAKE_SLEEP_PID_PATH="$sleep_pid_path" \
    TSURI_TITLE_GUARD_FAKE_EVENT_LOG="$EVENT_LOG" \
    "$SIGNAL_LAUNCHER" "$GUARD" >"$log_path" 2>&1 &
  local guard_pid=$!
  register_test_pid "$guard_pid"
  for _attempt in {1..200}; do
    if [[ -f "$ready" && -s "$pid_path" && -s "$sleep_pid_path" ]]; then
      break
    fi
    sleep 0.02
  done
  if [[ ! -f "$ready" || ! -s "$pid_path" || ! -s "$sleep_pid_path" || -L "$ready" || -L "$pid_path" || -L "$sleep_pid_path" ]]; then
    cat "$log_path" >&2 || true
    echo "clean TERM fixtureの準備が完了しませんでした。" >&2
    exit 1
  fi
  if ! refresh_test_pid_command 0; then
    echo "clean TERM guardのlauncher exec後identity再照合に失敗しました。" >&2
    exit 125
  fi
  if ! test_pid_matches 0; then
    echo "clean TERM guardのidentity照合に失敗しました。" >&2
    exit 1
  fi
  if ! register_guard_tree "$guard_pid" "$pid_path"; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "clean TERM guard/runner/fake/leaf全treeのsignal前registry登録に失敗しました。" >&2
    exit 1
  fi
  local sleep_pid
  sleep_pid="$(<"$sleep_pid_path")"
  if ! register_test_pid "$sleep_pid"; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "clean TERM detached sleepのsignal前registry登録に失敗しました。" >&2
    exit 125
  fi
  kill -TERM "$guard_pid"
  local signal_status=0
  if wait "$guard_pid"; then
    signal_status=0
  else
    signal_status=$?
  fi
  if [[ "$signal_status" -ne 143 ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "clean TERMの終了コードが不正です: $signal_status" >&2
    exit 1
  fi
  if grep -q 'process group cleanup失敗' "$log_path"; then
    cat "$log_path" >&2
    echo "clean TERMがprocess group cleanup失敗になりました。" >&2
    exit 1
  fi
  local clean_residual_process=0
  local clean_registry_status=0
  if registry_has_live_processes; then
    clean_residual_process=1
  else
    clean_registry_status=$?
    if [[ "$clean_registry_status" -eq 125 ]]; then
      terminate_test_pids || true
      echo "clean TERM後の全tree registry identity照合に失敗しました。" >&2
      exit 125
    fi
  fi
  if ! terminate_test_pids; then
    echo "clean TERM後のguard/runner/fake/leaf全tree cleanupに失敗しました。" >&2
    exit 125
  fi
  if [[ "$clean_residual_process" == "1" ]]; then
    echo "clean TERM後もfake/runner descendantが残ったためfixtureを失敗扱いにします。" >&2
    exit 1
  fi
  if [[ -e "$marker" || -L "$marker" ]]; then
    echo "clean TERM後にfake markerが残っています。" >&2
    exit 1
  fi
  assert_no_run_paths "$prefix"
  assert_no_generated_pngs
}

run_clean_term_case

run_root_swap_replacement_case() {
  local kind="$1"
  local prefix="tsuri_title_guard_contract_root_swap_${kind}_${TOKEN}"
  local ready="$CONTRACT_ROOT/${prefix}.ready"
  local pid_path="$CONTRACT_ROOT/${prefix}.pid"
  local marker="$CONTRACT_ROOT/${prefix}.marker"
  local swap_marker="$CONTRACT_ROOT/${prefix}.swap.marker"
  local swap_target="$CONTRACT_ROOT/${prefix}.original"
  local log_path="$CONTRACT_ROOT/${prefix}.log"
  env -u TSURI_GODOT_HOME \
    GODOT_BIN="$FAKE_GODOT" TSURI_TITLE_GUARD_RUN_PREFIX="$prefix" \
    TSURI_TITLE_GUARD_COMMAND_TIMEOUT_SECONDS=5 TSURI_TITLE_GUARD_TERM_GRACE_SECONDS=2 \
    TSURI_TITLE_GUARD_REAP_MARGIN_SECONDS=1 \
    TSURI_TITLE_GUARD_FAKE_HANG=1 TSURI_TITLE_GUARD_FAKE_READY="$ready" \
    TSURI_TITLE_GUARD_FAKE_PID_PATH="$pid_path" TSURI_TITLE_GUARD_FAKE_MARKER="$marker" \
    TSURI_TITLE_GUARD_FAKE_SWAP_ROOT=1 TSURI_TITLE_GUARD_FAKE_SWAP_KIND="$kind" \
    TSURI_TITLE_GUARD_FAKE_SWAP_MARKER="$swap_marker" TSURI_TITLE_GUARD_FAKE_SWAP_TARGET="$swap_target" \
    TSURI_TITLE_GUARD_FAKE_EVENT_LOG="$EVENT_LOG" \
    "$GUARD" >"$log_path" 2>&1 &
  local guard_pid=$!
  if ! register_test_pid "$guard_pid"; then
    echo "root swap ${kind} guardのidentity登録に失敗しました。" >&2
    exit 125
  fi
  for _attempt in {1..200}; do
    if [[ -f "$ready" && -s "$pid_path" ]]; then
      break
    fi
    sleep 0.02
  done
  if [[ ! -f "$ready" || ! -s "$pid_path" || -L "$ready" || -L "$pid_path" ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "root swap ${kind} fixtureの準備に失敗しました。" >&2
    exit 1
  fi
  if ! refresh_test_pid_command 0 || ! test_pid_matches 0 || ! register_guard_tree "$guard_pid" "$pid_path"; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "root swap ${kind}のsignal前tree registryに失敗しました。" >&2
    exit 125
  fi
  kill -TERM "$guard_pid"
  kill -TERM "$guard_pid" 2>/dev/null || true
  kill -TERM "$guard_pid" 2>/dev/null || true
  local status=0
  if wait "$guard_pid"; then
    status=0
  else
    status=$?
  fi
  if [[ "$status" -ne 125 ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "root swap ${kind}の終了コードがrc125ではありません: $status" >&2
    exit 1
  fi
  case "$kind" in
    regular)
      if ! grep -q '所有していないrun rootのcleanup対象を拒否しました' "$log_path"; then
        cat "$log_path" >&2 || true
        echo "regular root swapの専用診断がありません。" >&2
        exit 1
      fi
      ;;
    directory)
      if ! grep -q 'run rootのinode差し替えを検出' "$log_path"; then
        cat "$log_path" >&2 || true
        echo "directory root swapの専用診断がありません。" >&2
        exit 1
      fi
      ;;
  esac
  local residual=0 registry_status=0
  if registry_has_live_processes; then
    residual=1
  else
    registry_status=$?
    if [[ "$registry_status" -eq 125 ]]; then
      terminate_test_pids || true
      echo "root swap ${kind}後のregistry identity照合に失敗しました。" >&2
      exit 125
    fi
  fi
  if ! terminate_test_pids; then
    echo "root swap ${kind}後のowned process cleanupに失敗しました。" >&2
    exit 125
  fi
  if [[ "$residual" == "1" ]]; then
    echo "root swap ${kind}後もowned processが残っています。" >&2
    exit 1
  fi
  if [[ -e "$marker" || -L "$marker" ]]; then
    echo "root swap ${kind}後にleaf markerが残っています。" >&2
    exit 1
  fi
  local replacement=""
  for candidate in "$PRIVATE_TMP"/"${prefix}".*; do
    if [[ -e "$candidate" || -L "$candidate" ]]; then
      if [[ -n "$replacement" ]]; then
        echo "root swap ${kind}で複数のreplacement pathが残っています。" >&2
        exit 1
      fi
      replacement="$candidate"
    fi
  done
  if [[ -z "$replacement" ]]; then
    echo "root swap ${kind}のreplacement pathが残っていません。" >&2
    exit 1
  fi
  case "$kind" in
    regular)
      if [[ ! -f "$replacement" || -L "$replacement" || "$(<"$replacement")" != 'owned-regular-root-replacement' ]]; then
        echo "regular root replacementが不変ではありません。" >&2
        exit 1
      fi
      local regular_identity
      regular_identity="$(path_identity "$replacement")"
      python3 - "$PRIVATE_TMP" "$(basename "$replacement")" "$regular_identity" <<'PY'
import os
import stat
import sys

parent_path, entry_name, expected_identity = sys.argv[1:]
expected = tuple(int(part) for part in expected_identity.split(":", 1))
flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
parent_fd = os.open(parent_path, flags)
try:
    entry_stat = os.stat(entry_name, dir_fd=parent_fd, follow_symlinks=False)
    if (entry_stat.st_dev, entry_stat.st_ino) != expected or entry_stat.st_uid != os.getuid() or not stat.S_ISREG(entry_stat.st_mode):
        raise SystemExit("regular replacement identity/type mismatch")
    os.unlink(entry_name, dir_fd=parent_fd)
finally:
    os.close(parent_fd)
PY
      ;;
    directory)
      if [[ ! -d "$replacement" || -L "$replacement" ]]; then
        echo "directory root replacementが不変ではありません。" >&2
        exit 1
      fi
      local directory_identity
      directory_identity="$(path_identity "$replacement")"
      python3 - "$PRIVATE_TMP" "$(basename "$replacement")" "$directory_identity" <<'PY'
import os
import sys

parent_path, entry_name, expected_identity = sys.argv[1:]
expected = tuple(int(part) for part in expected_identity.split(":", 1))
flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
parent_fd = os.open(parent_path, flags)
try:
    entry_fd = os.open(entry_name, flags, dir_fd=parent_fd)
    try:
        entry_stat = os.fstat(entry_fd)
        if (entry_stat.st_dev, entry_stat.st_ino) != expected or entry_stat.st_uid != os.getuid():
            raise SystemExit("directory replacement identity/owner mismatch")
        if os.listdir(entry_fd):
            raise SystemExit("directory replacement is not empty")
    finally:
        os.close(entry_fd)
    os.rmdir(entry_name, dir_fd=parent_fd)
finally:
    os.close(parent_fd)
PY
      ;;
  esac
  if [[ ! -d "$swap_target" || -L "$swap_target" ]]; then
    echo "root swap ${kind}のoriginal targetが不変ではありません。" >&2
    exit 1
  fi
  local swap_target_id
  swap_target_id="$(path_identity "$swap_target")"
  assert_no_generated_pngs_in "$swap_target"
  if ! remove_owned_swap_target "$swap_target" "$swap_target_id"; then
    exit 125
  fi
  assert_no_run_paths "$prefix"
  assert_no_generated_pngs
}

run_root_swap_replacement_case regular
run_root_swap_replacement_case directory

# 外部TERM: import中のTERM無視fakeとそのdescendantをrunner経由で回収する。
HANG_READY="$CONTRACT_ROOT/hang-ready"
HANG_PID_PATH="$CONTRACT_ROOT/hang-child.pid"
HANG_MARKER="$CONTRACT_ROOT/hang-orphan-marker"
HANG_SWAP_MARKER="$CONTRACT_ROOT/hang-swap.marker"
HANG_SWAP_TARGET="$CONTRACT_ROOT/hang-swapped-run"
hang_log="$CONTRACT_ROOT/hang.log"
env -u TSURI_GODOT_HOME \
  GODOT_BIN="$FAKE_GODOT" TSURI_TITLE_GUARD_RUN_PREFIX="$HANG_PREFIX" \
  TSURI_TITLE_GUARD_COMMAND_TIMEOUT_SECONDS=5 TSURI_TITLE_GUARD_TERM_GRACE_SECONDS=2 \
  TSURI_TITLE_GUARD_REAP_MARGIN_SECONDS=1 \
  TSURI_TITLE_GUARD_FAKE_HANG=1 TSURI_TITLE_GUARD_FAKE_READY="$HANG_READY" \
  TSURI_TITLE_GUARD_FAKE_PID_PATH="$HANG_PID_PATH" \
  TSURI_TITLE_GUARD_FAKE_MARKER="$HANG_MARKER" \
  TSURI_TITLE_GUARD_FAKE_SWAP_ROOT=1 TSURI_TITLE_GUARD_FAKE_SWAP_MARKER="$HANG_SWAP_MARKER" \
  TSURI_TITLE_GUARD_FAKE_SWAP_TARGET="$HANG_SWAP_TARGET" \
  TSURI_TITLE_GUARD_FAKE_EVENT_LOG="$EVENT_LOG" \
  "$GUARD" >"$hang_log" 2>&1 &
hang_guard_pid=$!
register_test_pid "$hang_guard_pid"
for _attempt in {1..100}; do
  if [[ -f "$HANG_READY" && -s "$HANG_PID_PATH" ]]; then
    break
  fi
  sleep 0.02
done
if [[ ! -f "$HANG_READY" || ! -s "$HANG_PID_PATH" ]]; then
  cat "$hang_log" >&2 || true
  terminate_test_pids || true
  echo "意図的hang fixtureの準備に失敗しました。" >&2
  exit 1
fi
if ! refresh_test_pid_command 0; then
  echo "hang guardのlauncher exec後identity再照合に失敗しました。" >&2
  exit 125
fi
hang_index=0
if ! test_pid_matches "$hang_index"; then
  echo "hang guardの起動identityを再確認できません。" >&2
  exit 1
fi
if ! register_guard_tree "$hang_guard_pid" "$HANG_PID_PATH"; then
  cat "$hang_log" >&2 || true
  terminate_test_pids || true
  echo "hang guard/runner/fake/leaf全treeのTERM前registry登録に失敗しました。" >&2
  exit 1
fi
kill -TERM "$hang_guard_pid"
sleep 0.02
kill -TERM "$hang_guard_pid" 2>/dev/null || true
sleep 0.02
kill -TERM "$hang_guard_pid" 2>/dev/null || true
hang_status=0
if wait "$hang_guard_pid"; then
  hang_status=0
else
  hang_status=$?
fi
if [[ "$hang_status" -eq 0 ]]; then
  cat "$hang_log" >&2
  echo "外部TERMの終了コードが不正です: $hang_status" >&2
  exit 1
fi
if [[ "$hang_status" -ne 125 ]]; then
  cat "$hang_log" >&2
  echo "root差し替え時の終了コードがrc125ではありません: $hang_status" >&2
  exit 1
fi
if ! grep -q 'run root差し替えを検出' "$hang_log"; then
  cat "$hang_log" >&2
  echo "root差し替え診断がありません。" >&2
  exit 1
fi
hang_residual_process=0
hang_registry_status=0
if registry_has_live_processes; then
  hang_residual_process=1
else
  hang_registry_status=$?
  if [[ "$hang_registry_status" -eq 125 ]]; then
    terminate_test_pids || true
    echo "root差し替えTERM後の全tree registry identity照合に失敗しました。" >&2
    exit 125
  fi
fi
if ! terminate_test_pids; then
  echo "root差し替えTERM後のguard/runner/fake/leaf全tree cleanupに失敗しました。" >&2
  exit 125
fi
if [[ "$hang_residual_process" == "1" ]]; then
  echo "root差し替えTERM後もfake/runner descendantが残ったためfixtureを失敗扱いにします。" >&2
  exit 1
fi
sleep 0.2
if [[ -e "$HANG_MARKER" || -L "$HANG_MARKER" ]]; then
  echo "root差し替えTERM後にorphan markerが残っています。" >&2
  exit 1
fi
assert_no_generated_pngs
HANG_RUN_ROOT=""
for candidate in "$PRIVATE_TMP"/"${HANG_PREFIX}".*; do
  if [[ -L "$candidate" ]]; then
    if [[ -n "$HANG_RUN_ROOT" ]]; then
      echo "root差し替えfixtureに複数symlinkが残っています。" >&2
      exit 1
    fi
    HANG_RUN_ROOT="$candidate"
  fi
done
if [[ -z "$HANG_RUN_ROOT" ]]; then
  echo "root差し替えsymlinkが残っていません。" >&2
  exit 1
fi
if [[ "$(readlink "$HANG_RUN_ROOT")" != "$HANG_SWAP_TARGET" ]]; then
  echo "root差し替えsymlinkのtargetが不正です。" >&2
  exit 1
fi
if [[ ! -d "$HANG_SWAP_TARGET" ]]; then
  echo "root差し替えfixtureの安全側残置が確認できません。" >&2
  exit 1
fi
HANG_SWAP_TARGET_ID="$(path_identity "$HANG_SWAP_TARGET")"
assert_no_generated_pngs_in "$HANG_SWAP_TARGET"
if ! remove_owned_swap_target "$HANG_SWAP_TARGET" "$HANG_SWAP_TARGET_ID"; then
  exit 1
fi
if [[ -e "$HANG_SWAP_TARGET" || -L "$HANG_SWAP_TARGET" ]]; then
  echo "root差し替えtargetがcleanup後も残っています。" >&2
  exit 1
fi
if [[ ! -L "$HANG_RUN_ROOT" || "$(readlink "$HANG_RUN_ROOT")" != "$HANG_SWAP_TARGET" ]]; then
  echo "root差し替えsymlinkのidentity/targetが変化したためcleanupを拒否しました。" >&2
  exit 1
fi
/bin/unlink "$HANG_RUN_ROOT"
assert_no_run_paths "$HANG_PREFIX"
assert_no_pngs
if ! assert_no_current_run_roots || ! assert_no_current_run_processes; then
  exit 1
fi
echo "title_visual_qa_guard_contract: passed"
