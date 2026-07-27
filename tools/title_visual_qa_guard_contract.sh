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
        status=1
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
          status=1
          break
        fi
        sleep 0.02
      done
      if [[ "$identity_changed" == "0" && "$process_gone" == "0" ]] && kill -0 "$process_id" 2>/dev/null; then
        if test_pid_matches "$index"; then
          kill -KILL "$process_id" 2>/dev/null || true
        else
          status=1
        fi
      fi
    fi
    wait "$process_id" 2>/dev/null || true
  done
  clear_test_pids
  return "$status"
}

remove_contract_root() {
  if [[ ! -e "$CONTRACT_ROOT" && ! -L "$CONTRACT_ROOT" ]]; then
    return 0
  fi
  if [[ -L "$CONTRACT_ROOT" ]]; then
    echo "contract root差し替えを検出したためcleanupを拒否しました。" >&2
    rm -f -- "$CONTRACT_ROOT"
    return 1
  fi
  if [[ "$(path_identity "$CONTRACT_ROOT")" != "$CONTRACT_ROOT_ID" ]]; then
    echo "contract rootのinode差し替えを検出したためcleanupを拒否しました。" >&2
    return 1
  fi
  rm -rf -- "$CONTRACT_ROOT"
}

handle_contract_signal() {
  local exit_code="$1"
  trap '' HUP INT TERM
  if ! terminate_test_pids; then
    echo "contract外部signal時のchild cleanupがidentity不一致で失敗しました。" >&2
    exit 1
  fi
  exit "$exit_code"
}

cleanup_contract() {
  local status=$?
  trap - EXIT
  trap '' HUP INT TERM
  terminate_test_pids || status=1
  remove_contract_root || status=1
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
  if find "$PRIVATE_TMP" -maxdepth 1 \( \
    -name "${prefix}.*" -o -name "${prefix}_link.*" \
  \) -print -quit | grep -q .; then
    echo "run固有一時rootが残っています: $prefix" >&2
    find "$PRIVATE_TMP" -maxdepth 1 \( -name "${prefix}.*" -o -name "${prefix}_link.*" \) -print >&2
    exit 1
  fi
}

assert_no_pngs() {
  if find "$CONTRACT_ROOT" -type f -name '*.png' -print -quit | grep -q .; then
    echo "contract終了後にPNGが残っています。" >&2
    find "$CONTRACT_ROOT" -type f -name '*.png' -print >&2
    exit 1
  fi
}

assert_no_generated_pngs_in() {
  local target="$1"
  if find "$target" -type f -path '*/outputs/*.png' -print -quit | grep -q .; then
    echo "contract終了後に生成PNGが残っています。" >&2
    find "$target" -type f -path '*/outputs/*.png' -print >&2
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
  rm -rf -- "$target"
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
  fi
  [[ ! -e "$marker" ]]
  assert_no_run_paths "$prefix"
  assert_no_generated_pngs
}

SIGNAL_HUP_PREFIX="tsuri_title_guard_contract_hup_${TOKEN}"
SIGNAL_INT_PREFIX="tsuri_title_guard_contract_int_${TOKEN}"
run_signal_case "$SIGNAL_HUP_PREFIX" HUP 129
run_signal_case "$SIGNAL_INT_PREFIX" INT 130

# 外部TERM: import中のTERM無視fakeとそのdescendantをrunner経由で回収する。
HANG_READY="$CONTRACT_ROOT/hang-ready"
HANG_PID_PATH="$CONTRACT_ROOT/hang-child.pid"
HANG_MARKER="$CONTRACT_ROOT/hang-orphan-marker"
HANG_SWAP_MARKER="$CONTRACT_ROOT/hang-swap.marker"
HANG_SWAP_TARGET="$CONTRACT_ROOT/hang-swapped-run"
hang_log="$CONTRACT_ROOT/hang.log"
env -u TSURI_GODOT_HOME \
  GODOT_BIN="$FAKE_GODOT" TSURI_TITLE_GUARD_RUN_PREFIX="$HANG_PREFIX" \
  TSURI_TITLE_GUARD_COMMAND_TIMEOUT_SECONDS=5 TSURI_TITLE_GUARD_TERM_GRACE_SECONDS=0.1 \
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
assert_no_run_paths "$HANG_PREFIX"
assert_no_generated_pngs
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
assert_no_pngs

echo "title_visual_qa_guard_contract: passed"
