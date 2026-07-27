#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GUARD="$ROOT/tools/title_visual_qa_guard_check.sh"
PRIVATE_TMP="/private/tmp"
CONTRACT_ROOT="$(mktemp -d "$PRIVATE_TMP/tsuri_title_guard_contract.XXXXXX")"
FAKE_GODOT="$CONTRACT_ROOT/fake_godot"
EVENT_LOG="$CONTRACT_ROOT/fake-events.log"
CONTRACT_ROOT_ID=""
HANG_PID_PATH=""
HANG_SWAP_TARGET=""
HANG_SWAP_TARGET_ID=""
ACTIVE_TEST_PIDS=()
ACTIVE_TEST_START_IDENTITIES=()
ACTIVE_TEST_COMMANDS=()
ACTIVE_TEST_PARENT_PIDS=()
ACTIVE_TEST_PROCESS_GROUPS=()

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

register_test_pid() {
  local process_id="$1"
  local index="${#ACTIVE_TEST_PIDS[@]}"
  ACTIVE_TEST_PIDS+=("$process_id")
  ACTIVE_TEST_START_IDENTITIES+=("$(process_start_identity "$process_id")")
  ACTIVE_TEST_COMMANDS+=("$(process_command "$process_id")")
  ACTIVE_TEST_PARENT_PIDS+=("$(process_parent_pid "$process_id")")
  ACTIVE_TEST_PROCESS_GROUPS+=("$(process_group_id "$process_id")")
  [[ -n "${ACTIVE_TEST_START_IDENTITIES[$index]}" ]]
  [[ -n "${ACTIVE_TEST_COMMANDS[$index]}" ]]
  [[ -n "${ACTIVE_TEST_PARENT_PIDS[$index]}" ]]
  [[ -n "${ACTIVE_TEST_PROCESS_GROUPS[$index]}" ]]
}

test_pid_matches() {
  local index="$1"
  local process_id="${ACTIVE_TEST_PIDS[$index]}"
  [[ "$(process_start_identity "$process_id")" == "${ACTIVE_TEST_START_IDENTITIES[$index]}" ]]
  [[ "$(process_command "$process_id")" == "${ACTIVE_TEST_COMMANDS[$index]}" ]]
  [[ "$(process_parent_pid "$process_id")" == "${ACTIVE_TEST_PARENT_PIDS[$index]}" ]]
  [[ "$(process_group_id "$process_id")" == "${ACTIVE_TEST_PROCESS_GROUPS[$index]}" ]]
}

clear_test_pids() {
  ACTIVE_TEST_PIDS=()
  ACTIVE_TEST_START_IDENTITIES=()
  ACTIVE_TEST_COMMANDS=()
  ACTIVE_TEST_PARENT_PIDS=()
  ACTIVE_TEST_PROCESS_GROUPS=()
}

terminate_test_pids() {
  local status=0
  local index process_id attempt
  for index in "${!ACTIVE_TEST_PIDS[@]}"; do
    process_id="${ACTIVE_TEST_PIDS[$index]}"
    if kill -0 "$process_id" 2>/dev/null; then
      if ! test_pid_matches "$index"; then
        echo "contract childのidentity照合に失敗したためsignalを拒否しました: $process_id" >&2
        status=125
        continue
      fi
      kill -TERM "$process_id" 2>/dev/null || true
      local identity_changed=0
      local process_gone=0
      for attempt in {1..50}; do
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
          status=125
          break
        fi
        sleep 0.02
      done
      if [[ "$identity_changed" == "0" && "$process_gone" == "0" ]] && kill -0 "$process_id" 2>/dev/null; then
        if test_pid_matches "$index"; then
          kill -KILL "$process_id" 2>/dev/null || true
        else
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
CONTRACT_ROOT_ID="$(path_identity "$CONTRACT_ROOT")"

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
[[ ! -L "$project_root" && -f "$project_root/project.godot" ]]
[[ "$*" == *"--path $project_root"* ]]
printf '%s|%s|%s\n' "${HOME:-}" "${TSURI_TITLE_PREVIEW_OUT:-}" "$*" >>"$TSURI_TITLE_GUARD_FAKE_EVENT_LOG"

if [[ "${TSURI_TITLE_GUARD_FAKE_HANG:-0}" == "1" ]]; then
  if [[ "${TSURI_TITLE_GUARD_FAKE_SWAP_ROOT:-0}" == "1" && ! -e "${TSURI_TITLE_GUARD_FAKE_SWAP_MARKER}" ]]; then
    mv -- "$TSURI_TITLE_GUARD_RUN_ROOT" "$TSURI_TITLE_GUARD_FAKE_SWAP_TARGET"
    ln -s -- "$TSURI_TITLE_GUARD_FAKE_SWAP_TARGET" "$TSURI_TITLE_GUARD_RUN_ROOT"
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
  trap '' HUP INT TERM
  while :; do
    sleep 1
  done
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

remove_owned_swap_target() {
  local target="$1"
  local expected_identity="$2"
  if [[ ! -e "$target" && ! -L "$target" ]]; then
    return 0
  fi
  if [[ -L "$target" ]]; then
    echo "退避run rootのsymlink差し替えを検出したため削除を拒否しました: $target" >&2
    return 1
  fi
  if [[ ! -d "$target" || "$(path_identity "$target")" != "$expected_identity" ]]; then
    echo "退避run rootのidentity差し替えを検出したため削除を拒否しました: $target" >&2
    return 1
  fi
  local parent canonical_parent
  parent="$(dirname "$target")"
  canonical_parent="$(cd "$parent" && pwd -P)"
  [[ "$canonical_parent" == "$CONTRACT_ROOT" ]]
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

run_identity_mismatch_case() {
  sleep 30 &
  local child_pid=$!
  register_test_pid "$child_pid"
  local saved_command="${ACTIVE_TEST_COMMANDS[0]}"
  ACTIVE_TEST_COMMANDS[0]="intentional-identity-mismatch"
  local mismatch_status=0
  terminate_test_pids || mismatch_status=$?
  [[ "$mismatch_status" -eq 125 ]]
  [[ -d "$CONTRACT_ROOT" ]]
  ACTIVE_TEST_COMMANDS[0]="$saved_command"
  terminate_test_pids
  if kill -0 "$child_pid" 2>/dev/null; then
    echo "identity mismatch fixtureのchildが残っています: $child_pid" >&2
    exit 1
  fi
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
      [[ -f "$target" && "$(<"$target")" == 'preserve-regular' ]]
      rm -f -- "$target"
      ;;
    symlink)
      [[ -L "$target" && "$(<"$outside")" == 'preserve-target' ]]
      rm -f -- "$target" "$outside"
      ;;
    traversal)
      [[ -d "$hook_dir" ]]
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
  grep -q 'title visual QA HOME guard check passed.' "$log_path"
  assert_no_run_paths "$prefix"
  assert_no_generated_pngs
}

TOKEN="$(basename "$CONTRACT_ROOT" | tr -cd '[:alnum:]')"
NORMAL_PREFIX="tsuri_title_guard_contract_normal_${TOKEN}"
PARALLEL_ONE_PREFIX="tsuri_title_guard_contract_parallel_one_${TOKEN}"
PARALLEL_TWO_PREFIX="tsuri_title_guard_contract_parallel_two_${TOKEN}"
HANG_PREFIX="tsuri_title_guard_contract_hang_${TOKEN}"

# 通常成功: run固有root内のPNG/logが成功後に全て回収される。
run_identity_mismatch_case
run_hook_negative_case regular
run_hook_negative_case symlink
run_hook_negative_case traversal
run_success_case "$NORMAL_PREFIX"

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
grep -q "$PARALLEL_ONE_PREFIX" "$EVENT_LOG"
grep -q "$PARALLEL_TWO_PREFIX" "$EVENT_LOG"
if grep -Fq -- "--path $ROOT" "$EVENT_LOG"; then
  echo "parallel Godot fixtureが共有project rootを使用しました。" >&2
  exit 1
fi

assert_parallel_events() {
  local prefix="$1"
  local other_prefix="$2"
  local line home output command run_root seen=0 output_seen=0
  while IFS= read -r line; do
    [[ "$line" == *"$prefix."* ]] || continue
    IFS='|' read -r home output command <<<"$line"
    [[ "$home" != *"$other_prefix"* && "$output" != *"$other_prefix"* && "$command" != *"$other_prefix"* ]]
    run_root=""
    for home_suffix in /import_home /smoke_home /direct_home /nested_home; do
      if [[ "$home" == *"$home_suffix" ]]; then
        run_root="${home%$home_suffix}"
        break
      fi
    done
    [[ "$run_root" == /private/tmp/${prefix}.* ]]
    [[ "$home" == "$run_root/"* ]]
    [[ "$command" == *"--path $run_root/project"* ]]
    if [[ -n "$output" ]]; then
      [[ "$output" == "$run_root/"* ]]
      output_seen=1
    fi
    seen=1
  done <"$EVENT_LOG"
  [[ "$seen" -eq 1 && "$output_seen" -eq 1 ]]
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
  local marker="$CONTRACT_ROOT/${prefix}.marker"
  local log_path="$CONTRACT_ROOT/${prefix}.log"
  env -u TSURI_GODOT_HOME \
    GODOT_BIN="$FAKE_GODOT" TSURI_TITLE_GUARD_RUN_PREFIX="$prefix" \
    TSURI_TITLE_GUARD_COMMAND_TIMEOUT_SECONDS=5 TSURI_TITLE_GUARD_TERM_GRACE_SECONDS=0.1 \
    TSURI_TITLE_GUARD_FAKE_HANG=1 TSURI_TITLE_GUARD_FAKE_READY="$ready" \
    TSURI_TITLE_GUARD_FAKE_PID_PATH="$pid_path" TSURI_TITLE_GUARD_FAKE_MARKER="$marker" \
    TSURI_TITLE_GUARD_FAKE_EVENT_LOG="$EVENT_LOG" \
    "$SIGNAL_LAUNCHER" "$GUARD" >"$log_path" 2>&1 &
  local guard_pid=$!
  if ! register_test_pid "$guard_pid"; then
    echo "${signal_name} guardの起動identityを記録できません。" >&2
    exit 1
  fi
  for _attempt in {1..100}; do
    if [[ -f "$ready" && -s "$pid_path" ]]; then
      break
    fi
    sleep 0.02
  done
  if [[ ! -f "$ready" || ! -s "$pid_path" ]]; then
    cat "$log_path" >&2 || true
    terminate_test_pids || true
    echo "${signal_name} hang fixtureの準備に失敗しました。" >&2
    exit 1
  fi
  if ! test_pid_matches 0; then
    echo "${signal_name} guardのsignal前identity再照合に失敗しました。" >&2
    exit 1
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
  clear_test_pids
  if [[ "$signal_status" -ne "$expected_status" ]]; then
    cat "$log_path" >&2
    echo "${signal_name}の終了コードが不正です: $signal_status" >&2
    exit 1
  fi
  local child_pid="$(cat "$pid_path")"
  if kill -0 "$child_pid" 2>/dev/null; then
    if ! register_test_pid "$child_pid"; then
      echo "${signal_name}残存descendantのidentityを記録できません。" >&2
      exit 1
    fi
    if ! terminate_test_pids; then
      echo "${signal_name}残存descendantのcleanupに失敗しました。" >&2
      exit 1
    fi
    echo "${signal_name}終了後もfake descendantが残ったため、回収後もfixtureを失敗扱いにします: $child_pid" >&2
    exit 1
  fi
  [[ ! -e "$marker" ]]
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
    TSURI_TITLE_GUARD_TERM_GRACE_SECONDS=0.1
  )
  if [[ "$boundary" == "spawn" ]]; then
    launch_env+=(
      TSURI_TITLE_GUARD_FAKE_HANG=1
      TSURI_TITLE_GUARD_FAKE_READY="$ready"
      TSURI_TITLE_GUARD_FAKE_PID_PATH="$pid_path"
      TSURI_TITLE_GUARD_FAKE_MARKER="$orphan_marker"
    )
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
  [[ -f "$barrier_ready" ]]
  if [[ "$boundary" == "spawn" ]]; then
    for _attempt in {1..200}; do
      runner_pid="$(ps -ww -Ao pid=,ppid=,command= | awk -v parent="$guard_pid" '$2 == parent && $0 ~ /export_command_runner.py run/ && first == "" {first=$1} END {if (first != "") print first}')"
      if [[ -n "$runner_pid" ]]; then
        break
      fi
      sleep 0.02
    done
    [[ -n "$runner_pid" ]]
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
  local signal_status=0
  if wait "$guard_pid"; then
    signal_status=0
  else
    signal_status=$?
  fi
  if [[ "$signal_status" -ne "$expected_status" ]]; then
    cat "$log_path" >&2 || true
    local residual_cleanup_status=0
    if [[ "$runner_registered" == "1" && -n "$runner_pid" ]] && kill -0 "$runner_pid" 2>/dev/null; then
      terminate_test_pids || residual_cleanup_status=$?
    fi
    if [[ "$residual_cleanup_status" -ne 0 ]]; then
      echo "${boundary}境界${signal_name}のrunner identity cleanupに失敗したためregistry/rootを保持します。" >&2
      exit 125
    fi
    clear_test_pids
    echo "${boundary}境界${signal_name}の終了コードが不正です: $signal_status" >&2
    exit 1
  fi
  if [[ "$runner_registered" == "1" && -n "$runner_pid" ]] && kill -0 "$runner_pid" 2>/dev/null; then
    if ! test_pid_matches 1; then
      echo "spawn境界後のrunner identityが変化したため回収を拒否しました。" >&2
      terminate_test_pids || true
      exit 1
    fi
    if ! terminate_test_pids; then
      echo "spawn境界後もrunnerが残りcleanupに失敗しました。" >&2
      exit 1
    fi
    residual_process=1
  fi
  clear_test_pids
  if [[ -s "$pid_path" ]]; then
    local child_pid
    child_pid="$(cat "$pid_path")"
    if kill -0 "$child_pid" 2>/dev/null; then
      register_test_pid "$child_pid"
      terminate_test_pids || exit 1
      residual_process=1
    fi
  fi
  [[ ! -e "$orphan_marker" ]]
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
done

run_clean_term_case() {
  local prefix="tsuri_title_guard_contract_clean_term_${TOKEN}"
  local ready="$CONTRACT_ROOT/${prefix}.ready"
  local pid_path="$CONTRACT_ROOT/${prefix}.pid"
  local marker="$CONTRACT_ROOT/${prefix}.marker"
  local log_path="$CONTRACT_ROOT/${prefix}.log"
  env -u TSURI_GODOT_HOME \
    GODOT_BIN="$FAKE_GODOT" TSURI_TITLE_GUARD_RUN_PREFIX="$prefix" \
    TSURI_TITLE_GUARD_COMMAND_TIMEOUT_SECONDS=5 TSURI_TITLE_GUARD_TERM_GRACE_SECONDS=2 \
    TSURI_TITLE_GUARD_REAP_MARGIN_SECONDS=1 \
    TSURI_TITLE_GUARD_FAKE_HANG=1 TSURI_TITLE_GUARD_FAKE_READY="$ready" \
    TSURI_TITLE_GUARD_FAKE_PID_PATH="$pid_path" TSURI_TITLE_GUARD_FAKE_MARKER="$marker" \
    TSURI_TITLE_GUARD_FAKE_EVENT_LOG="$EVENT_LOG" \
    "$SIGNAL_LAUNCHER" "$GUARD" >"$log_path" 2>&1 &
  local guard_pid=$!
  register_test_pid "$guard_pid"
  for _attempt in {1..200}; do
    if [[ -f "$ready" && -s "$pid_path" ]]; then
      break
    fi
    sleep 0.02
  done
  [[ -f "$ready" && -s "$pid_path" ]]
  if ! test_pid_matches 0; then
    echo "clean TERM guardのidentity照合に失敗しました。" >&2
    exit 1
  fi
  kill -TERM "$guard_pid"
  local signal_status=0
  if wait "$guard_pid"; then
    signal_status=0
  else
    signal_status=$?
  fi
  clear_test_pids
  if [[ "$signal_status" -ne 143 ]]; then
    cat "$log_path" >&2 || true
    echo "clean TERMの終了コードが不正です: $signal_status" >&2
    exit 1
  fi
  if grep -q 'process group cleanup失敗' "$log_path"; then
    cat "$log_path" >&2
    echo "clean TERMがprocess group cleanup失敗になりました。" >&2
    exit 1
  fi
  local child_pid
  child_pid="$(cat "$pid_path")"
  for _attempt in {1..200}; do
    if ! kill -0 "$child_pid" 2>/dev/null; then
      break
    fi
    sleep 0.02
  done
  if kill -0 "$child_pid" 2>/dev/null; then
    register_test_pid "$child_pid"
    terminate_test_pids || true
    echo "clean TERM後もfake descendant processが残っています: $child_pid" >&2
    exit 1
  fi
  [[ ! -e "$marker" ]]
  assert_no_run_paths "$prefix"
  assert_no_generated_pngs
}

run_clean_term_case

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
hang_index=0
if ! test_pid_matches "$hang_index"; then
  echo "hang guardの起動identityを再確認できません。" >&2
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
grep -q 'run root差し替えを検出' "$hang_log"
hang_child_pid="$(cat "$HANG_PID_PATH")"
for _attempt in {1..100}; do
  if ! kill -0 "$hang_child_pid" 2>/dev/null; then
    break
  fi
  sleep 0.02
done
if kill -0 "$hang_child_pid" 2>/dev/null; then
  echo "TERM後もfake descendant processが残っています: $hang_child_pid" >&2
  clear_test_pids
  if ! register_test_pid "$hang_child_pid"; then
    echo "残存fake descendantのidentityを記録できないためsignalを拒否しました。" >&2
    exit 1
  fi
  terminate_test_pids || true
  exit 1
fi
clear_test_pids
sleep 0.2
[[ ! -e "$HANG_MARKER" ]]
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
[[ -n "$HANG_RUN_ROOT" ]]
[[ "$(readlink "$HANG_RUN_ROOT")" == "$HANG_SWAP_TARGET" ]]
if [[ ! -d "$HANG_SWAP_TARGET" ]]; then
  echo "root差し替えfixtureの安全側残置が確認できません。" >&2
  exit 1
fi
HANG_SWAP_TARGET_ID="$(path_identity "$HANG_SWAP_TARGET")"
assert_no_generated_pngs_in "$HANG_SWAP_TARGET"
if ! remove_owned_swap_target "$HANG_SWAP_TARGET" "$HANG_SWAP_TARGET_ID"; then
  exit 1
fi
[[ ! -e "$HANG_SWAP_TARGET" ]]
if [[ ! -L "$HANG_RUN_ROOT" || "$(readlink "$HANG_RUN_ROOT")" != "$HANG_SWAP_TARGET" ]]; then
  echo "root差し替えsymlinkのidentity/targetが変化したためcleanupを拒否しました。" >&2
  exit 1
fi
/bin/unlink "$HANG_RUN_ROOT"
assert_no_run_paths "$HANG_PREFIX"
assert_no_pngs

echo "title_visual_qa_guard_contract: passed"
